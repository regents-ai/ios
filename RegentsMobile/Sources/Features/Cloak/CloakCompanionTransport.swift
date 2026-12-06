import CryptoKit
import Foundation
import LocalAuthentication
import Network
import Observation
import OSLog
import RegentsCore
import Security
import UIKit

// MARK: - Transport Errors

enum CloakCompanionTransportError: LocalizedError, Equatable {
    case notPaired
    case unreachable(String)
    case unauthorized
    case conflict(String)
    case expired(String)
    case forbidden(String)
    case notFound(String)
    case invalidSignature
    case serverError(Int, String?)

    var errorDescription: String? {
        switch self {
        case .notPaired:
            "Pair Cloak on your Mac first to access local wallets and Mac models."
        case .unreachable(let name):
            "Can’t reach \(name) over local Wi-Fi or Tailscale. Open Cloak on your Mac and try again."
        case .unauthorized:
            "Cloak on your Mac disconnected this iPhone. Scan a fresh pairing QR to reconnect."
        case .conflict(let message):
            message
        case .expired(let message):
            message
        case .forbidden(let message):
            message
        case .notFound(let message):
            message
        case .invalidSignature:
            "Rejected response from Cloak Mac because its HMAC signature could not be verified."
        case .serverError(_, let detail):
            detail ?? "Cloak on your Mac could not complete this request."
        }
    }
}

private final class CloakCompanionRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// MARK: - Keychain Storage for Paired Endpoint & `.cloakvault` Recovery Guardian

enum CloakCompanionKeychain {
    private static let pairedEndpointService = "com.regentslabs.mobile.cloak-companion-endpoint.v2"
    private static let guardianBundleService = "com.regentslabs.mobile.cloak-vault-guardian.v1"
    private static let defaultAccount = "default"

    static func loadPairedEndpoint() -> CloakPairedMacEndpoint? {
        guard let data = readRaw(service: pairedEndpointService, requireBiometryPrompt: nil) else { return nil }
        return try? JSONDecoder().decode(CloakPairedMacEndpoint.self, from: data)
    }

    @discardableResult
    static func savePairedEndpoint(_ endpoint: CloakPairedMacEndpoint) -> Bool {
        guard let data = try? JSONEncoder().encode(endpoint) else { return false }
        delete(service: pairedEndpointService)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: pairedEndpointService,
            kSecAttrAccount as String: defaultAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func deletePairedEndpoint() {
        delete(service: pairedEndpointService)
    }

    /// Stores the encrypted `.cloakvault` recovery guardian bundle strictly on this device
    /// using `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and biometric/passcode access control.
    static func saveGuardianBundle(_ bundle: CloakVaultGuardianBundle) throws {
        try bundle.verifyIntegrity()
        let data = try JSONEncoder().encode(bundle)
        delete(service: guardianBundleService)

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: guardianBundleService,
            kSecAttrAccount as String: defaultAccount,
            kSecValueData as String: data,
        ]

        var accessError: Unmanaged<CFError>?
        let flags: SecAccessControlCreateFlags = [.userPresence]
        let canUseBiometrics = LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        if canUseBiometrics,
           let accessControl = SecAccessControlCreateWithFlags(
               kCFAllocatorDefault,
               kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
               flags,
               &accessError
           )
        {
            query[kSecAttrAccessControl as String] = accessControl
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    /// Reads the encrypted `.cloakvault` recovery guardian bundle from device-only Keychain.
    static func loadGuardianBundle(prompt: String? = "Verify your .cloakvault recovery guardian") -> CloakVaultGuardianBundle? {
        guard let data = readRaw(service: guardianBundleService, requireBiometryPrompt: prompt) else { return nil }
        return try? JSONDecoder().decode(CloakVaultGuardianBundle.self, from: data)
    }

    /// Non-interactive check indicating whether a guardian shard exists in Keychain without triggering Face ID.
    static func hasStoredGuardianBundle() -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: guardianBundleService,
            kSecAttrAccount as String: defaultAccount,
            kSecReturnAttributes as String: true,
            kSecUseAuthenticationContext as String: context,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    static func deleteGuardianBundle() {
        delete(service: guardianBundleService)
    }

    private static func readRaw(service: String, requireBiometryPrompt: String?) -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: defaultAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let prompt = requireBiometryPrompt {
            let context = LAContext()
            context.localizedReason = prompt
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return data
    }

    private static func delete(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: defaultAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Zero-Config Bonjour + Tailscale Companion Transport

@MainActor
@Observable
final class CloakCompanionTransport {
    private static let logger = Logger(subsystem: "com.regentslabs.mobile", category: "CloakCompanion")

    private(set) var pairedMac: CloakPairedMacEndpoint?
    private(set) var discoveredMacs: [CloakDiscoveredMac] = []
    private(set) var activeRoute: CloakTransportRoute = .offline
    private(set) var walletsSummary: CloakLocalWalletsSummary?
    private(set) var pendingApprovals: [CloakRemoteApprovalRequest] = []
    private(set) var isRefreshing = false
    private(set) var isBrowsingLAN = false
    var lastError: String?

    @ObservationIgnored private var hasHydrated = false
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var activeResolvers: [String: NWConnection] = [:]
    @ObservationIgnored private let networkQueue = DispatchQueue(label: "com.regentslabs.mobile.cloak-bonjour", qos: .utility)

    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: CloakCompanionRedirectPolicy(), delegateQueue: nil)
    }()

    init() {}

    var isPairedAndConfirmed: Bool {
        pairedMac?.confirmed == true
    }

    var pairedDeviceName: String {
        pairedMac?.deviceName ?? "Cloak on Mac"
    }

    /// Hydrates saved v2 paired endpoint (or migrates a legacy `CloakPeer.Connection` cleanly).
    func hydrate(legacyPeer: CloakPeer.Connection? = nil) async {
        guard !hasHydrated else { return }
        hasHydrated = true
        let saved = await Self.loadPairedEndpointOffMain()
        if let saved {
            pairedMac = saved
            activeRoute = saved.lastResolvedRoute ?? .offline
        } else if let legacyPeer {
            let migrated = CloakPairedMacEndpoint(
                id: legacyPeer.id,
                deviceName: legacyPeer.name,
                lanOrigin: CloakEndpointValidator.validatedLANOrigin(legacyPeer.origin.absoluteString),
                tailscaleOrigin: CloakEndpointValidator.validatedTailscaleOrigin(legacyPeer.origin.absoluteString),
                token: legacyPeer.token,
                invitation: legacyPeer.invitation,
                confirmed: legacyPeer.confirmed
            )
            pairedMac = migrated
            _ = CloakCompanionKeychain.savePairedEndpoint(migrated)
        }
    }

    @concurrent
    private static func loadPairedEndpointOffMain() async -> CloakPairedMacEndpoint? {
        CloakCompanionKeychain.loadPairedEndpoint()
    }

    // MARK: - Bonjour `_cloak-handoff._tcp` Zero-Config LAN Discovery

    func startLANDiscovery() {
        guard browser == nil else { return }
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: CloakCompanionProtocol.bonjourServiceType,
            domain: "local."
        )
        let parameters = NWParameters()
        parameters.includePeerToPeer = true

        let nwBrowser = NWBrowser(for: descriptor, using: parameters)
        nwBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isBrowsingLAN = true
                case .failed, .cancelled:
                    self.isBrowsingLAN = false
                default:
                    break
                }
            }
        }

        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.handleBrowseResults(results)
            }
        }

        nwBrowser.start(queue: networkQueue)
        browser = nwBrowser
        isBrowsingLAN = true
    }

    func stopLANDiscovery() {
        browser?.cancel()
        browser = nil
        for (_, connection) in activeResolvers {
            connection.cancel()
        }
        activeResolvers.removeAll()
        isBrowsingLAN = false
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var validFingerprints = Set<String>()
        for result in results {
            guard case .service(let serviceName, _, _, _) = result.endpoint,
                  case .bonjour(let txtRecord) = result.metadata
            else { continue }

            let dict = Self.extractTXTDictionary(txtRecord)
            guard let parsed = CloakBonjourTXTRecord.parse(dict) else { continue }
            validFingerprints.insert(parsed.fingerprint)
            resolveServiceEndpoint(result.endpoint, serviceName: serviceName, txt: parsed)
        }
        discoveredMacs.removeAll { !validFingerprints.contains($0.txt.fingerprint) }
    }

    private func resolveServiceEndpoint(
        _ endpoint: NWEndpoint,
        serviceName: String,
        txt: CloakBonjourTXTRecord
    ) {
        let key = txt.fingerprint
        if activeResolvers[key] != nil { return }

        let connection = NWConnection(to: endpoint, using: .tcp)
        activeResolvers[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                let resolvedURL = Self.lanURL(from: connection.currentPath?.remoteEndpoint)
                connection.cancel()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.activeResolvers.removeValue(forKey: key)
                    if let resolvedURL {
                        self.upsertDiscoveredMac(
                            CloakDiscoveredMac(
                                serviceName: serviceName,
                                lanOrigin: resolvedURL,
                                txt: txt
                            )
                        )
                    }
                }
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    self?.activeResolvers.removeValue(forKey: key)
                }
            default:
                break
            }
        }
        connection.start(queue: networkQueue)
    }

    private func upsertDiscoveredMac(_ mac: CloakDiscoveredMac) {
        if let idx = discoveredMacs.firstIndex(where: { $0.id == mac.id }) {
            discoveredMacs[idx] = mac
        } else {
            discoveredMacs.append(mac)
        }

        // Automatically attach live LAN address & Tailscale fallback for our paired Mac.
        if var paired = pairedMac,
           let fp = paired.fingerprint,
           fp.lowercased() == mac.txt.fingerprint.lowercased()
        {
            var changed = false
            if paired.lanOrigin != mac.lanOrigin {
                paired.lanOrigin = mac.lanOrigin
                changed = true
            }
            if let ts = mac.txt.tailscaleOrigin, paired.tailscaleOrigin != ts {
                paired.tailscaleOrigin = ts
                changed = true
            }
            if paired.bonjourServiceName != mac.serviceName {
                paired.bonjourServiceName = mac.serviceName
                changed = true
            }
            if changed {
                pairedMac = paired
                _ = CloakCompanionKeychain.savePairedEndpoint(paired)
            }
        }
    }

    private nonisolated static func extractTXTDictionary(_ record: NWTXTRecord) -> [String: String] {
        var dict: [String: String] = [:]
        for key in ["v", "proto", "device", "fp", "ts", "caps"] {
            if let entry = record.getEntry(for: key) {
                switch entry {
                case .string(let value):
                    dict[key] = value
                case .data(let data):
                    if let decoded = String(data: data, encoding: .utf8) {
                        dict[key] = decoded
                    }
                default:
                    break
                }
            }
        }
        return dict
    }

    private nonisolated static func lanURL(from endpoint: NWEndpoint?) -> URL? {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        let rawHost: String
        switch host {
        case .ipv4(let addr):
            rawHost = "\(addr)"
        case .ipv6(let addr):
            let text = "\(addr)".split(separator: "%").first.map(String.init) ?? "\(addr)"
            rawHost = "[\(text)]"
        case .name(let name, _):
            rawHost = name
        @unknown default:
            return nil
        }
        let cleanedHost = rawHost.split(separator: "%").first.map(String.init) ?? rawHost
        return CloakEndpointValidator.validatedLANOrigin("http://\(cleanedHost):\(port.rawValue)")
    }

    // MARK: - Pairing & Lifecycle

    func pair(with invite: CloakPairingInvite) async throws {
        let token = SymmetricKey(size: .bits256)
            .withUnsafeBytes { Data($0) }
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        let endpoint = CloakPairedMacEndpoint(
            id: UUID(),
            deviceName: invite.deviceName,
            fingerprint: invite.fingerprint,
            bonjourServiceName: invite.bonjourServiceName,
            lanOrigin: invite.lanOrigin,
            tailscaleOrigin: invite.tailscaleOrigin,
            token: token,
            invitation: invite.invite,
            confirmed: false
        )
        pairedMac = endpoint
        _ = CloakCompanionKeychain.savePairedEndpoint(endpoint)
        try await confirmDeviceStatus()
    }

    func confirmDeviceStatus() async throws {
        guard var mac = pairedMac else { throw CloakCompanionTransportError.notPaired }
        var (status, data, _, route) = try await performRequest(mac: mac, method: "GET", path: "device")
        if status == 401, let invite = mac.invitation {
            let body = try JSONEncoder().encode([
                "name": UIDevice.current.name,
                "token": mac.token,
            ])
            let (registered, _, _, _) = try await performRequest(
                mac: mac,
                method: "POST",
                path: "pair",
                body: body,
                authorizationOverride: invite
            )
            guard registered == 200 || registered == 202 else {
                throw CloakCompanionTransportError.unauthorized
            }
            (status, data, _, route) = try await performRequest(mac: mac, method: "GET", path: "device")
        }

        guard status == 200 || status == 202 else {
            if status == 401 {
                disconnectLocally()
                throw CloakCompanionTransportError.unauthorized
            }
            throw CloakCompanionTransportError.serverError(status, nil)
        }

        struct DevicePayload: Decodable { let name: String }
        if let decoded = try? JSONDecoder().decode(DevicePayload.self, from: data) {
            mac.deviceName = decoded.name
        }
        mac.confirmed = (status == 200)
        if mac.confirmed { mac.invitation = nil }
        mac.lastResolvedRoute = route
        mac.lastSeenAt = Date()
        pairedMac = mac
        activeRoute = route
        _ = CloakCompanionKeychain.savePairedEndpoint(mac)
    }

    func disconnectLocally() {
        CloakCompanionKeychain.deletePairedEndpoint()
        pairedMac = nil
        walletsSummary = nil
        pendingApprovals = []
        activeRoute = .offline
    }

    // MARK: - Authenticated Companion Endpoints

    func refreshCompanionState() async {
        guard isPairedAndConfirmed, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        lastError = nil

        async let summaryResult: CloakLocalWalletsSummary? = {
            try? await self.fetchWalletsSummary()
        }()
        async let approvalsResult: [CloakRemoteApprovalRequest]? = {
            try? await self.fetchPendingApprovals()
        }()

        let (summary, approvals) = await (summaryResult, approvalsResult)
        if let summary {
            walletsSummary = summary
        }
        if let approvals {
            pendingApprovals = approvals.filter { $0.status == .pending && !$0.isExpired() }
        }
    }

    func fetchWalletsSummary() async throws -> CloakLocalWalletsSummary {
        guard let mac = pairedMac, mac.confirmed else { throw CloakCompanionTransportError.notPaired }
        let (status, data, response, route) = try await performRequest(
            mac: mac,
            method: "GET",
            path: "wallets/summary"
        )
        try validateHTTPStatus(status, data: data)
        let signature = response.value(forHTTPHeaderField: CloakCompanionProtocol.signatureHeaderName)
        guard CloakCompanionSignatureVerifier.verify(headerValue: signature, body: data, bearerToken: mac.token) else {
            throw CloakCompanionTransportError.invalidSignature
        }
        let summary = try JSONDecoder().decode(CloakLocalWalletsSummary.self, from: data)
        try summary.validateRedaction()
        walletsSummary = summary
        recordActiveRoute(route)
        return summary
    }

    func fetchPendingApprovals() async throws -> [CloakRemoteApprovalRequest] {
        guard let mac = pairedMac, mac.confirmed else { throw CloakCompanionTransportError.notPaired }
        let (status, data, _, route) = try await performRequest(
            mac: mac,
            method: "GET",
            path: "approvals/pending"
        )
        try validateHTTPStatus(status, data: data)
        let decoded = try JSONDecoder().decode(CloakPendingApprovalsResponse.self, from: data)
        let active = decoded.approvals.filter { $0.status == .pending && !$0.isExpired() }
        pendingApprovals = active
        recordActiveRoute(route)
        return active
    }

    func submitApprovalDecision(
        id: UUID,
        decision: CloakRemoteApprovalDecisionRequest
    ) async throws -> CloakRemoteApprovalDecisionResponse {
        guard let mac = pairedMac, mac.confirmed else { throw CloakCompanionTransportError.notPaired }
        let body = try JSONEncoder().encode(decision)
        let (status, data, _, route) = try await performRequest(
            mac: mac,
            method: "POST",
            path: "approvals/\(id.uuidString)/decision",
            body: body
        )
        try validateHTTPStatus(status, data: data)
        let decoded = try JSONDecoder().decode(CloakRemoteApprovalDecisionResponse.self, from: data)
        pendingApprovals.removeAll { $0.id == id }
        recordActiveRoute(route)
        return decoded
    }

    func fetchGuardianBundle() async throws -> CloakVaultGuardianBundle {
        guard let mac = pairedMac, mac.confirmed else { throw CloakCompanionTransportError.notPaired }
        let (status, data, response, route) = try await performRequest(
            mac: mac,
            method: "GET",
            path: "vault/guardian-bundle"
        )
        if status == 404 {
            throw CloakCompanionTransportError.notFound("Stage a .cloakvault recovery shard in Cloak on your Mac first.")
        }
        try validateHTTPStatus(status, data: data)
        let signature = response.value(forHTTPHeaderField: CloakCompanionProtocol.signatureHeaderName)
        guard CloakCompanionSignatureVerifier.verify(headerValue: signature, body: data, bearerToken: mac.token) else {
            throw CloakCompanionTransportError.invalidSignature
        }
        let bundle = try JSONDecoder().decode(CloakVaultGuardianBundle.self, from: data)
        try bundle.verifyIntegrity()
        recordActiveRoute(route)
        return bundle
    }

    func sendChatTurn(_ request: CloakChatTurnRequest) async throws -> CloakChatTurnResponse {
        guard let mac = pairedMac, mac.confirmed else { throw CloakCompanionTransportError.notPaired }
        let body = try JSONEncoder().encode(request)
        let (status, data, _, route) = try await performRequest(
            mac: mac,
            method: "POST",
            path: "chat/turn",
            body: body
        )
        try validateHTTPStatus(status, data: data)
        let response = try JSONDecoder().decode(CloakChatTurnResponse.self, from: data)
        recordActiveRoute(route)
        return response
    }

    func fetchIncomingTransfers() async throws -> [CloakTranscript] {
        guard let mac = pairedMac, mac.confirmed else { throw CloakCompanionTransportError.notPaired }
        let (status, data, _, route) = try await performRequest(
            mac: mac,
            method: "GET",
            path: "transfers"
        )
        try validateHTTPStatus(status, data: data)
        let batch = try JSONDecoder().decode([CloakTranscript].self, from: data)
        for item in batch { try item.validate() }
        recordActiveRoute(route)
        return batch
    }

    func sendTranscript(_ snapshot: CloakTranscript) async throws {
        guard let mac = pairedMac, mac.confirmed else { throw CloakCompanionTransportError.notPaired }
        try snapshot.validate()
        let body = try JSONEncoder().encode(snapshot)
        let (status, data, _, route) = try await performRequest(
            mac: mac,
            method: "POST",
            path: "transfers",
            body: body
        )
        try validateHTTPStatus(status, data: data)
        recordActiveRoute(route)
    }

    func acknowledgeTransfer(_ id: UUID) async throws {
        guard let mac = pairedMac, mac.confirmed else { throw CloakCompanionTransportError.notPaired }
        let (status, data, _, route) = try await performRequest(
            mac: mac,
            method: "DELETE",
            path: "transfers/\(id.uuidString)"
        )
        if status != 404 {
            try validateHTTPStatus(status, data: data)
        }
        recordActiveRoute(route)
    }

    /// Streams a `CloakChatTurnRequest` into the app's standard `StreamEvent` pipeline for `InferenceRoute.cloakMac`.
    func streamChatTurn(_ request: CloakChatTurnRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor [weak self] in
                guard let self else {
                    continuation.finish(throwing: CloakCompanionTransportError.notPaired)
                    return
                }
                do {
                    let response = try await self.sendChatTurn(request)
                    continuation.yield(.text(response.answer))
                    let metrics = GenerationMetrics(
                        tokensPerSecond: nil,
                        timeToFirstTokenSeconds: Double(response.latencyMs) / 1000.0
                    )
                    continuation.yield(.completed(metrics))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - LAN-First / Tailscale-Fallback Execution

    private func performRequest(
        mac: CloakPairedMacEndpoint,
        method: String,
        path: String,
        body: Data? = nil,
        authorizationOverride: String? = nil
    ) async throws -> (Int, Data, HTTPURLResponse, CloakTransportRoute) {
        let candidates = mac.resolvedCandidates(discoveredMacs: discoveredMacs, preferLAN: true)
        guard !candidates.isEmpty else {
            throw CloakCompanionTransportError.unreachable(mac.deviceName)
        }

        var lastTransportError: Error?
        for candidate in candidates {
            let url = candidate.origin
                .appendingPathComponent("v1")
                .appendingPathComponent(path)
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.httpBody = body
            req.timeoutInterval = candidate.route == .lan ? 3.5 : 8.0
            req.setValue("Bearer \(authorizationOverride ?? mac.token)", forHTTPHeaderField: "Authorization")
            if body != nil {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }

            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse, response.url == req.url else {
                    continue
                }
                Self.logger.debug("Cloak request /\(path, privacy: .public) succeeded via \(candidate.route.rawValue, privacy: .public) (\(http.statusCode))")
                return (http.statusCode, data, http, candidate.route)
            } catch let error as URLError where error.code == .cancelled {
                throw error
            } catch {
                lastTransportError = error
                Self.logger.info("Cloak candidate \(candidate.route.rawValue, privacy: .public) failed for /\(path, privacy: .public); trying fallback")
                continue
            }
        }

        activeRoute = .offline
        _ = lastTransportError
        throw CloakCompanionTransportError.unreachable(mac.deviceName)
    }

    private func recordActiveRoute(_ route: CloakTransportRoute) {
        activeRoute = route
        if var mac = pairedMac, mac.lastResolvedRoute != route {
            mac.lastResolvedRoute = route
            mac.lastSeenAt = Date()
            pairedMac = mac
            _ = CloakCompanionKeychain.savePairedEndpoint(mac)
        }
    }

    private func validateHTTPStatus(_ status: Int, data: Data) throws {
        guard (200...299).contains(status) else {
            struct ErrorPayload: Decodable {
                let error: String?
                let message: String?
            }
            let detail = (try? JSONDecoder().decode(ErrorPayload.self, from: data))?.message
            switch status {
            case 401:
                disconnectLocally()
                throw CloakCompanionTransportError.unauthorized
            case 403:
                throw CloakCompanionTransportError.forbidden(detail ?? "Cloak rejected this request due to security checks.")
            case 404:
                throw CloakCompanionTransportError.notFound(detail ?? "Resource not available on paired Cloak Mac.")
            case 409:
                throw CloakCompanionTransportError.conflict(detail ?? "This request was already decided.")
            case 410:
                throw CloakCompanionTransportError.expired(detail ?? "This approval request has expired.")
            default:
                throw CloakCompanionTransportError.serverError(status, detail)
            }
        }
    }

    #if DEBUG
    func seedPreviewCompanion(
        deviceName: String = "Sean’s Mac Studio",
        summary: CloakLocalWalletsSummary,
        approvals: [CloakRemoteApprovalRequest] = []
    ) {
        hasHydrated = true
        pairedMac = CloakPairedMacEndpoint(
            id: UUID(uuidString: "C10AC000-0000-0000-0000-000000000001") ?? UUID(),
            deviceName: deviceName,
            fingerprint: "a1b2c3d4e5f60718",
            bonjourServiceName: "SeanMacStudio._cloak-handoff._tcp",
            lanOrigin: URL(string: "http://192.168.1.42:17654"),
            tailscaleOrigin: URL(string: "https://sean-mac-studio.tail1234.ts.net:8443"),
            token: "preview-device-token",
            invitation: nil,
            confirmed: true,
            lastResolvedRoute: .lan
        )
        activeRoute = .lan
        walletsSummary = summary
        pendingApprovals = approvals
    }
    #endif
}
