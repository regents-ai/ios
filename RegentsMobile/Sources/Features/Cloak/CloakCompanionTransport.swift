import CryptoKit
import Foundation
import LocalAuthentication
import Network
import Observation
import os
import OSLog
import RegentsCore
import RegentsPrivateCloud
import Security
import UIKit

struct CloakScreenshotFolder: Decodable, Identifiable, Sendable { let id, name: String }
struct CloakScreenshotSearch: Encodable, Identifiable, Equatable, Sendable { let id: UUID; let folderID, query: String }
struct CloakScreenshotResult: Decodable, Identifiable, Sendable { let id, name: String }

enum CloakCompanionTransportError: LocalizedError, Equatable {
    case notPaired, unreachable(String), unauthorized, invalidSignature, serverError(Int, String?)
    case conflict(String), expired(String), forbidden(String), notFound(String)

    var errorDescription: String? {
        switch self {
        case .notPaired: "Pair Cloak Desktop first to access local wallets and desktop controls."
        case .unreachable(let name): "Can’t reach \(name) over local Wi-Fi or Tailscale. Open Cloak Desktop and try again."
        case .unauthorized: "Cloak Desktop disconnected this iPhone. Scan a fresh pairing QR to reconnect."
        case .conflict(let m), .expired(let m), .forbidden(let m), .notFound(let m): m
        case .invalidSignature: "Rejected response from Cloak Desktop because its HMAC signature could not be verified."
        case .serverError(_, let detail): detail ?? "Cloak Desktop could not complete this request."
        }
    }
}

private final class CloakCompanionRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

private struct LegacyCloakPeerConnection: Decodable {
    let id: UUID; let origin: URL; let name, token: String; let invitation: String?; let confirmed: Bool
}

enum CloakCompanionKeychain {
    private static let rosterService = "com.regentslabs.mobile.cloak-companion-roster.v3"
    private static let endpointService = "com.regentslabs.mobile.cloak-companion-endpoint.v2"
    private static let guardianService = "com.regentslabs.mobile.cloak-vault-guardian.v1"
    private static let approvalSigningKeyService = "com.regentslabs.mobile.cloak-approval-signing-key.v1"
    private static let account = "default"
    private static let writeQueue = DispatchQueue(label: "com.regentslabs.mobile.cloak-keychain", qos: .utility)

    static func read<T: Decodable>(_ service: String, as type: T.Type, prompt: String? = nil) -> T? {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        if let prompt { let c = LAContext(); c.localizedReason = prompt; q[kSecUseAuthenticationContext as String] = c }
        var res: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &res) == errSecSuccess, let data = res as? Data else { return nil }
        return try? RegentsJSON.decode(type, from: data)
    }

    static func write<T: Encodable>(_ value: T, service: String, accessControl: SecAccessControl? = nil,
                                    accessible: CFString = kSecAttrAccessibleWhenUnlockedThisDeviceOnly) throws {
        let data = try RegentsJSON.encode(value); delete(service: service)
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: data]
        if let accessControl { q[kSecAttrAccessControl as String] = accessControl } else { q[kSecAttrAccessible as String] = accessible }
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func delete(service: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
    }

    static func loadPairedEndpoint() -> CloakPairedMacEndpoint? { read(endpointService, as: CloakPairedMacEndpoint.self) }
    static func loadPairedRoster() -> CloakPairedDesktopRoster {
        if let saved = read(rosterService, as: CloakPairedDesktopRoster.self) {
            return saved
        }
        if let single = loadPairedEndpoint() {
            let migrated = CloakPairedDesktopRoster.migrating(legacySingle: single)
            savePairedRosterAsync(migrated)
            return migrated
        }
        return CloakPairedDesktopRoster()
    }
    static func savePairedRosterAsync(_ roster: CloakPairedDesktopRoster) {
        writeQueue.async {
            if roster.desktops.isEmpty {
                delete(service: rosterService)
                delete(service: endpointService)
            } else {
                try? write(roster, service: rosterService)
                if let active = roster.activeDesktop {
                    try? write(active, service: endpointService)
                }
            }
        }
    }
    static func savePairedEndpointAsync(_ endpoint: CloakPairedMacEndpoint) {
        savePairedRosterAsync(CloakPairedDesktopRoster.migrating(legacySingle: endpoint))
    }
    static func deletePairedEndpointAsync() {
        writeQueue.async {
            delete(service: rosterService)
            delete(service: endpointService)
        }
    }
    static func saveGuardianBundle(_ bundle: CloakVaultGuardianBundle) throws {
        try bundle.verifyIntegrity(); var err: Unmanaged<CFError>?
        let ac = LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) ? SecAccessControlCreateWithFlags(kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.userPresence], &err) : nil
        try write(bundle, service: guardianService, accessControl: ac, accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
    }
    static func hasStoredGuardianBundle() -> Bool {
        let ctx = LAContext(); ctx.interactionNotAllowed = true
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: guardianService, kSecAttrAccount as String: account, kSecReturnAttributes as String: true, kSecUseAuthenticationContext as String: ctx, kSecMatchLimit as String: kSecMatchLimitOne]
        var res: AnyObject?; let status = SecItemCopyMatching(q as CFDictionary, &res); return status == errSecSuccess || status == errSecInteractionNotAllowed
    }
    @concurrent static func hasStoredGuardianBundleOffMain() async -> Bool { hasStoredGuardianBundle() }
    @concurrent static func saveGuardianBundleOffMain(_ bundle: CloakVaultGuardianBundle) async throws { try saveGuardianBundle(bundle) }
    @concurrent static func loadGuardianBundleOffMain(prompt: String? = "Verify your .cloakvault recovery guardian") async -> CloakVaultGuardianBundle? { read(guardianService, as: CloakVaultGuardianBundle.self, prompt: prompt) }
    @concurrent static func deleteGuardianBundleOffMain() async { delete(service: guardianService) }

    /// Returns the Base64-encoded SubjectPublicKeyInfo (DER) representation of the device-bound
    /// ECDSA P-256 signing key (creating and persisting it in Secure Enclave / Keychain if needed).
    /// Sent as `publicKey` in `POST /v1/pair` so Cloak Desktop verifies every approval cryptographically.
    static func approvalSigningPublicKeyBase64() throws -> String {
        let storedData = readRaw(service: approvalSigningKeyService)
        if SecureEnclave.isAvailable {
            let key: SecureEnclave.P256.Signing.PrivateKey
            if let storedData, let loaded = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: storedData) {
                key = loaded
            } else {
                var err: Unmanaged<CFError>?
                let ac = SecAccessControlCreateWithFlags(kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage], &err)
                let created = try SecureEnclave.P256.Signing.PrivateKey(accessControl: ac!)
                try writeRaw(created.dataRepresentation, service: approvalSigningKeyService)
                key = created
            }
            return key.publicKey.derRepresentation.base64EncodedString()
        } else {
            let key: P256.Signing.PrivateKey
            if let storedData, let loaded = try? P256.Signing.PrivateKey(rawRepresentation: storedData) {
                key = loaded
            } else {
                let created = P256.Signing.PrivateKey()
                try writeRaw(created.rawRepresentation, service: approvalSigningKeyService)
                key = created
            }
            return key.publicKey.derRepresentation.base64EncodedString()
        }
    }

    /// Signs a Cloak remote approval decision (`approvalId || challengeNonce || decision`)
    /// with a device-bound P-256 key stored in Secure Enclave (when available) or Keychain
    /// under `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
    static func signApprovalDecision(approvalID: UUID, challengeNonce: String, decision: CloakRemoteApprovalDecision) throws -> String {
        let payload = CloakRemoteApprovalDecisionRequest.canonicalSigningPayload(
            approvalID: approvalID, challengeNonce: challengeNonce, decision: decision
        )
        let storedData = readRaw(service: approvalSigningKeyService)
        if SecureEnclave.isAvailable {
            let key: SecureEnclave.P256.Signing.PrivateKey
            if let storedData, let loaded = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: storedData) {
                key = loaded
            } else {
                var err: Unmanaged<CFError>?
                let ac = SecAccessControlCreateWithFlags(kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage], &err)
                let created = try SecureEnclave.P256.Signing.PrivateKey(accessControl: ac!)
                try writeRaw(created.dataRepresentation, service: approvalSigningKeyService)
                key = created
            }
            let sig = try key.signature(for: payload)
            return CloakCompanionProtocol.approvalSignaturePrefix + sig.derRepresentation.base64EncodedString()
        } else {
            let key: P256.Signing.PrivateKey
            if let storedData, let loaded = try? P256.Signing.PrivateKey(rawRepresentation: storedData) {
                key = loaded
            } else {
                let created = P256.Signing.PrivateKey()
                try writeRaw(created.rawRepresentation, service: approvalSigningKeyService)
                key = created
            }
            return try CloakRemoteApprovalDecisionRequest.sign(
                approvalID: approvalID, challengeNonce: challengeNonce, decision: decision, using: key
            )
        }
    }

    private static func readRaw(service: String) -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var res: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &res) == errSecSuccess else { return nil }
        return res as? Data
    }

    private static func writeRaw(_ data: Data, service: String) throws {
        delete(service: service)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: data,
                                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}

@MainActor
@Observable
final class CloakCompanionTransport {
    private static let logger = Logger(subsystem: "com.regentslabs.mobile", category: "CloakCompanion")
    private struct EmptyBody: Encodable {}

    private struct CompanionCacheSnapshot: Codable, Sendable {
        let walletsSummary: CloakLocalWalletsSummary?
        let controlStatus: CloakRemoteControlStatus?
        let remoteModels: [CloakMeshModel]
    }

    private(set) var pairedMacs: [CloakPairedMacEndpoint] = []
    private(set) var activeMacID: UUID?
    private(set) var discoveredMacs: [CloakDiscoveredMac] = []
    private(set) var activeRoute: CloakTransportRoute = .offline
    private(set) var walletsSummary: CloakLocalWalletsSummary?
    private(set) var controlStatus: CloakRemoteControlStatus?
    private(set) var pendingApprovals: [CloakRemoteApprovalRequest] = []
    private(set) var remoteModels: [CloakMeshModel] = []
    private(set) var isLoadingRemoteModels = false
    private(set) var isRefreshing = false
    private(set) var isBrowsingLAN = false
    var lastError: String?

    var pairedMac: CloakPairedMacEndpoint? {
        if let activeMacID, let match = pairedMacs.first(where: { $0.id == activeMacID }) {
            return match
        }
        return pairedMacs.first
    }

    private var currentRoster: CloakPairedDesktopRoster {
        CloakPairedDesktopRoster(desktops: pairedMacs, activeDesktopID: activeMacID)
    }

    func canPair(fingerprint: String?) -> Bool {
        currentRoster.canPair(fingerprint: fingerprint)
    }

    private func applyRoster(_ roster: CloakPairedDesktopRoster, persist: Bool = true) {
        pairedMacs = roster.desktops
        activeMacID = roster.activeDesktopID
        if persist {
            CloakCompanionKeychain.savePairedRosterAsync(roster)
        }
    }

    private func updateDesktopInRoster(_ updated: CloakPairedMacEndpoint, activate: Bool = false) {
        var roster = currentRoster
        if (try? roster.upsert(updated, activate: activate)) != nil {
            applyRoster(roster, persist: true)
        }
    }

    @ObservationIgnored var allowedConnectionsProvider: @MainActor () -> AllowedConnectionsPolicy = { .cloudAllowed }
    @ObservationIgnored var networkPostureProvider: @MainActor () -> RegentNetworkPosture = { .onlineWiFi }
    @ObservationIgnored private let snapshotStore = RegentDiskSnapshotStore<CompanionCacheSnapshot>(
        fileURL: RegentDiskSnapshotStore<CompanionCacheSnapshot>.defaultCacheURL(filename: "cloak-companion.v1.json")
    )
    @ObservationIgnored private var lastCompanionRefreshAt: Date = .distantPast
    @ObservationIgnored private var hasHydrated = false
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var activeResolvers: [String: NWConnection] = [:]
    @ObservationIgnored private var activeProbeOrigins: Set<String> = []
    @ObservationIgnored private let networkQueue = DispatchQueue(label: "com.regentslabs.mobile.cloak-bonjour", qos: .utility)
    @ObservationIgnored private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false; cfg.urlCredentialStorage = nil; cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 8; cfg.timeoutIntervalForResource = 120
        return URLSession(configuration: cfg, delegate: CloakCompanionRedirectPolicy(), delegateQueue: nil)
    }()

    init() {}
    var isPairedAndConfirmed: Bool { pairedMac?.confirmed == true }
    var pairedDeviceName: String { pairedMac?.deviceName ?? "Cloak Desktop" }
    var pairedPlatform: CloakDesktopPlatform { controlStatus?.platform ?? pairedMac?.platform ?? .unknown }

    func hydrate() async {
        guard !hasHydrated else { return }; hasHydrated = true
        let store = snapshotStore
        let (savedRoster, legacy, cached) = await Self.loadStoredAndLegacyOffMain(snapshotStore: store)
        if !savedRoster.desktops.isEmpty {
            applyRoster(savedRoster, persist: false)
            if let active = savedRoster.activeDesktop {
                activeRoute = active.lastResolvedRoute ?? .offline
                if let cached, cached.ownerKey == active.id.uuidString {
                    if walletsSummary == nil { walletsSummary = cached.payload.walletsSummary }
                    if controlStatus == nil { controlStatus = cached.payload.controlStatus }
                    if remoteModels.isEmpty { remoteModels = cached.payload.remoteModels }
                }
            }
        } else if let legacy {
            let migrated = CloakPairedMacEndpoint(
                id: legacy.id, deviceName: legacy.name,
                lanOrigin: CloakEndpointValidator.validatedLANOrigin(legacy.origin.absoluteString),
                tailscaleOrigin: CloakEndpointValidator.validatedTailscaleOrigin(legacy.origin.absoluteString),
                token: legacy.token, invitation: legacy.invitation, confirmed: legacy.confirmed
            )
            applyRoster(CloakPairedDesktopRoster.migrating(legacySingle: migrated), persist: true)
            activeRoute = migrated.lastResolvedRoute ?? .offline
        }
        if legacy != nil { Task.detached(priority: .utility) { PrivateCloudKeychain.delete(.cloakPeer) } }
    }

    private func persistCompanionSnapshot() {
        guard let mac = pairedMac, mac.confirmed else { return }
        let snap = CompanionCacheSnapshot(walletsSummary: walletsSummary, controlStatus: controlStatus, remoteModels: remoteModels)
        let store = snapshotStore, ownerKey = mac.id.uuidString
        Task.detached(priority: .utility) { _ = try? store.save(snap, ownerKey: ownerKey) }
    }

    @concurrent
    private static func loadStoredAndLegacyOffMain(
        snapshotStore: RegentDiskSnapshotStore<CompanionCacheSnapshot>
    ) async -> (CloakPairedDesktopRoster, LegacyCloakPeerConnection?, RegentCachedSnapshot<CompanionCacheSnapshot>?) {
        (CloakCompanionKeychain.loadPairedRoster(),
         PrivateCloudKeychain.loadData(for: .cloakPeer).flatMap { try? RegentsJSON.decode(LegacyCloakPeerConnection.self, from: $0) },
         snapshotStore.load())
    }

    func startLANDiscovery() {
        let posture = networkPostureProvider()
        guard posture.isWiFi || posture.isOnline else { return }
        guard browser == nil else { return }
        let params = NWParameters(); params.includePeerToPeer = true
        let nwBrowser = NWBrowser(for: .bonjourWithTXTRecord(type: CloakCompanionProtocol.bonjourServiceType, domain: "local."), using: params)
        nwBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                switch state { case .ready: self?.isBrowsingLAN = true; case .failed, .cancelled: self?.isBrowsingLAN = false; default: break }
            }
        }
        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in Task { @MainActor [weak self] in self?.handleBrowseResults(results) } }
        nwBrowser.start(queue: networkQueue); browser = nwBrowser; isBrowsingLAN = true
    }

    func stopLANDiscovery() {
        browser?.cancel(); browser = nil; activeResolvers.values.forEach { $0.cancel() }; activeResolvers.removeAll(); isBrowsingLAN = false
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var valid = Set<String>()
        for result in results {
            guard case .service(let serviceName, _, _, _) = result.endpoint, case .bonjour(let txt) = result.metadata,
                  let parsed = CloakBonjourTXTRecord.parse(Self.extractTXTDictionary(txt)) else { continue }
            valid.insert(parsed.fingerprint)
            let key = parsed.fingerprint; guard activeResolvers[key] == nil else { continue }
            let conn = NWConnection(to: result.endpoint, using: .tcp); activeResolvers[key] = conn
            conn.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let url = Self.lanURL(from: conn.currentPath?.remoteEndpoint); conn.cancel()
                    Task { @MainActor [weak self] in
                        self?.activeResolvers.removeValue(forKey: key)
                        if let url { self?.upsertDiscoveredMac(CloakDiscoveredMac(serviceName: serviceName, lanOrigin: url, txt: parsed)) }
                    }
                case .failed, .cancelled: Task { @MainActor [weak self] in self?.activeResolvers.removeValue(forKey: key) }
                default: break
                }
            }
            conn.start(queue: networkQueue)
        }
        discoveredMacs.removeAll { !valid.contains($0.txt.fingerprint) }
    }

    private func upsertDiscoveredMac(_ mac: CloakDiscoveredMac) {
        if let idx = discoveredMacs.firstIndex(where: { $0.id == mac.id }) { discoveredMacs[idx] = mac } else { discoveredMacs.append(mac) }
        guard let paired = pairedMacs.first(where: {
            $0.confirmed && $0.fingerprint?.lowercased() == mac.txt.fingerprint.lowercased()
        }), let fp = paired.fingerprint else { return }
        if paired.lanOrigin != mac.lanOrigin {
            Task { await verifyAndAdoptCandidateEndpoint(desktopID: paired.id, origin: mac.lanOrigin, isTailscale: false, serviceName: mac.serviceName, platform: mac.txt.platform, expectedFingerprint: fp) }
        }
        if allowedConnectionsProvider() != .localOnly, let ts = mac.txt.tailscaleOrigin, paired.tailscaleOrigin != ts {
            Task { await verifyAndAdoptCandidateEndpoint(desktopID: paired.id, origin: ts, isTailscale: true, serviceName: mac.serviceName, platform: mac.txt.platform, expectedFingerprint: fp) }
        }
    }

    /// Probes an unauthenticated Bonjour-advertised candidate endpoint using an HMAC-SHA256
    /// challenge-response WITHOUT transmitting the paired bearer token, preventing silent
    /// endpoint hijacking or bearer-token exfiltration to spoofed mDNS responders.
    /// Sends `X-Cloak-Key-Id` (first 16 hex chars of SHA256(token)) so multi-device Cloak Desktops
    /// select the exact paired device's HMAC signing key.
    private func verifyAndAdoptCandidateEndpoint(
        desktopID: UUID, origin: URL, isTailscale: Bool, serviceName: String, platform: CloakDesktopPlatform?, expectedFingerprint: String
    ) async {
        let probeKey = "\(desktopID.uuidString)::\(origin.absoluteString.lowercased())"
        guard !activeProbeOrigins.contains(probeKey) else { return }
        activeProbeOrigins.insert(probeKey)
        defer { activeProbeOrigins.remove(probeKey) }
        guard let paired = pairedMacs.first(where: { $0.id == desktopID }), paired.confirmed,
              paired.fingerprint?.lowercased() == expectedFingerprint.lowercased() else { return }
        if isTailscale && allowedConnectionsProvider() == .localOnly { return }

        let nonce = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
        guard var components = URLComponents(url: origin.appendingPathComponent("v1").appendingPathComponent("probe"), resolvingAgainstBaseURL: false) else { return }
        components.queryItems = [URLQueryItem(name: "nonce", value: nonce)]
        guard let probeURL = components.url else { return }

        var req = URLRequest(url: probeURL)
        req.httpMethod = "GET"
        req.timeoutInterval = isTailscale ? 6.0 : 3.0
        req.setValue(nonce, forHTTPHeaderField: "X-Cloak-Challenge")
        req.setValue(CloakCompanionSignatureVerifier.keyID(for: paired.token), forHTTPHeaderField: CloakCompanionProtocol.keyIDHeaderName)
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  response.url == req.url else { return }
            guard CloakCompanionSignatureVerifier.verify(
                headerValue: http.value(forHTTPHeaderField: CloakCompanionProtocol.signatureHeaderName),
                body: data, bearerToken: paired.token
            ) else {
                Self.logger.warning("Rejected unauthenticated Bonjour candidate \(probeKey, privacy: .public)")
                return
            }
            struct ProbeResponse: Decodable { let nonce: String; let fingerprint: String? }
            guard let decoded = try? RegentsJSON.decode(ProbeResponse.self, from: data),
                  decoded.nonce == nonce,
                  decoded.fingerprint == nil || decoded.fingerprint?.lowercased() == expectedFingerprint.lowercased() else { return }
            guard var current = pairedMacs.first(where: { $0.id == desktopID }),
                  current.fingerprint?.lowercased() == expectedFingerprint.lowercased() else { return }
            if isTailscale { current.tailscaleOrigin = origin } else { current.lanOrigin = origin }
            current.bonjourServiceName = serviceName
            if let platform { current.platform = platform }
            updateDesktopInRoster(current, activate: false)
        } catch {
            Self.logger.debug("Bonjour endpoint probe failed for \(probeKey, privacy: .public)")
        }
    }

    private nonisolated static func extractTXTDictionary(_ record: NWTXTRecord) -> [String: String] {
        var dict: [String: String] = [:]
        for key in ["v", "proto", "device", "fp", "ts", "caps", "os", "platform"] {
            switch record.getEntry(for: key) {
            case .string(let v): dict[key] = v
            case .data(let d): if let s = String(data: d, encoding: .utf8) { dict[key] = s }
            default: break
            }
        }
        return dict
    }

    private nonisolated static func lanURL(from endpoint: NWEndpoint?) -> URL? {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        let raw = switch host {
        case .ipv4(let a): "\(a)"
        case .ipv6(let a): "[\("\(a)".split(separator: "%").first.map(String.init) ?? "\(a)")]"
        case .name(let n, _): n
        @unknown default: ""
        }
        return raw.isEmpty ? nil : CloakEndpointValidator.validatedLANOrigin("http://\(raw.split(separator: "%").first.map(String.init) ?? raw):\(port.rawValue)")
    }

    // MARK: - Pairing & Lifecycle

    func pair(with invite: CloakPairingInvite) async throws {
        guard canPair(fingerprint: invite.fingerprint) else {
            throw CloakCompanionTransportError.conflict(
                "You can pair up to \(CloakPairedDesktopRoster.maxPairedDesktops) Cloak Desktops. Disconnect one to add another."
            )
        }
        let token = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let endpoint = CloakPairedMacEndpoint(
            deviceName: invite.deviceName, fingerprint: invite.fingerprint, bonjourServiceName: invite.bonjourServiceName,
            lanOrigin: invite.lanOrigin, tailscaleOrigin: invite.tailscaleOrigin, token: token, invitation: invite.invite, platform: invite.platform
        )
        var roster = currentRoster
        try roster.upsert(endpoint, activate: true)
        applyRoster(roster, persist: true)
        clearTransientActiveState()
        try await confirmDeviceStatus()
    }

    func selectDesktop(_ id: UUID) {
        guard activeMacID != id else { return }
        var roster = currentRoster
        guard let selected = roster.select(id: id) else { return }
        applyRoster(roster, persist: true)
        clearTransientActiveState()
        activeRoute = selected.lastResolvedRoute ?? .offline
    }

    func confirmDeviceStatus() async throws {
        guard var mac = pairedMac else { throw CloakCompanionTransportError.notPaired }
        var (status, data, _, route) = try await performRequest(mac: mac, method: "GET", path: "device")
        if status == 401, let invite = mac.invitation {
            struct PairBody: Encodable {
                let name: String
                let token: String
                let publicKey: String?
                let deviceKind: String
            }
            let publicKey = try? CloakCompanionKeychain.approvalSigningPublicKeyBase64()
            let body = try RegentsJSON.encode(PairBody(
                name: UIDevice.current.name,
                token: mac.token,
                publicKey: publicKey,
                deviceKind: "phone"
            ))
            let (reg, _, _, _) = try await performRequest(mac: mac, method: "POST", path: "pair", body: body, authorizationOverride: invite)
            guard reg == 200 || reg == 202 else { throw CloakCompanionTransportError.unauthorized }
            (status, data, _, route) = try await performRequest(mac: mac, method: "GET", path: "device")
        }
        guard status == 200 || status == 202 else {
            if status == 401 { disconnectLocally(id: mac.id); throw CloakCompanionTransportError.unauthorized }
            throw CloakCompanionTransportError.serverError(status, nil)
        }
        struct DevicePayload: Decodable { let name: String; let platform: String? }
        if let decoded = try? RegentsJSON.decode(DevicePayload.self, from: data) {
            mac.deviceName = decoded.name
            if let p = CloakDesktopPlatform.parse(decoded.platform) { mac.platform = p }
        }
        mac.confirmed = (status == 200); if mac.confirmed { mac.invitation = nil }
        mac.lastResolvedRoute = route; mac.lastSeenAt = Date()
        updateDesktopInRoster(mac, activate: true)
        activeRoute = route
    }

    func disconnect(id: UUID? = nil) async throws {
        let targetID = id ?? pairedMac?.id
        guard let targetID, let mac = pairedMacs.first(where: { $0.id == targetID }) else { return }
        let (status, _, _, _) = try await performRequest(mac: mac, method: "DELETE", path: "device")
        guard status == 204 || status == 200 || status == 401 else { throw CloakCompanionTransportError.serverError(status, "Reconnect to revoke this pairing in Cloak.") }
        disconnectLocally(id: targetID)
    }

    func disconnectLocally(id: UUID? = nil) {
        let targetID = id ?? pairedMac?.id
        let wasActive = (targetID == nil || targetID == pairedMac?.id)
        if let targetID {
            var roster = currentRoster
            _ = roster.remove(id: targetID)
            applyRoster(roster, persist: true)
        } else {
            applyRoster(CloakPairedDesktopRoster(), persist: true)
        }
        if wasActive {
            let store = snapshotStore
            Task.detached(priority: .utility) { store.clear() }
            clearTransientActiveState()
            activeRoute = pairedMac?.lastResolvedRoute ?? .offline
        }
    }

    private func clearTransientActiveState() {
        lastCompanionRefreshAt = .distantPast
        walletsSummary = nil
        controlStatus = nil
        pendingApprovals = []
        remoteModels = []
        activeRoute = .offline
    }

    // MARK: - Companion & Screenshot Endpoints

    func refreshCompanionState(force: Bool = false) async {
        let posture = networkPostureProvider()
        guard isPairedAndConfirmed, !isRefreshing, (posture.isWiFi || posture.isOnline) else {
            if !posture.isWiFi && !posture.isOnline { activeRoute = .offline }
            return
        }
        let now = Date()
        guard force || now.timeIntervalSince(lastCompanionRefreshAt) >= 5.0 else { return }
        lastCompanionRefreshAt = now
        isRefreshing = true; defer { isRefreshing = false }; lastError = nil
        async let s: CloakLocalWalletsSummary? = try? await fetchWalletsSummary()
        async let a: [CloakRemoteApprovalRequest]? = try? await fetchPendingApprovals()
        async let c: CloakRemoteControlStatus? = try? await fetchControlStatus()
        async let m: [CloakMeshModel]? = try? await fetchRemoteModels()
        var changed = false
        if let summary = await s { walletsSummary = summary; changed = true }
        if let approvals = await a { pendingApprovals = approvals.filter { $0.status == .pending && !$0.isExpired() } }
        if let control = await c { controlStatus = control; changed = true }
        if let models = await m { remoteModels = models; changed = true }
        if changed { persistCompanionSnapshot() }
    }

    func fetchRemoteModels() async throws -> [CloakMeshModel] {
        isLoadingRemoteModels = true; defer { isLoadingRemoteModels = false }
        let res: CloakMeshModelsResponse = try await requestJSON(
            method: "GET",
            path: "models",
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to list remote models."
        )
        try res.validateRedaction()
        let sorted = CloakMeshModel.sortedCatalog(res.models)
        remoteModels = sorted
        return sorted
    }

    func fetchControlStatus() async throws -> CloakRemoteControlStatus {
        let st: CloakRemoteControlStatus = try await requestJSON(method: "GET", path: "control/status", verifySignature: true)
        try st.validateRedaction(); applyControlStatus(st); return st
    }

    func setAppsPaused(_ paused: Bool) async throws -> CloakRemoteControlStatus {
        let st: CloakRemoteControlStatus = try await requestJSON(method: "POST", path: "control/apps", body: CloakControlAppsRequest(paused: paused), verifySignature: true)
        try st.validateRedaction(); applyControlStatus(st); return st
    }

    func setEarnServing(provider: String, start: Bool) async throws -> CloakRemoteControlStatus {
        let st: CloakRemoteControlStatus = try await requestJSON(method: "POST", path: "control/earn", body: CloakControlEarnRequest(provider: provider, action: start ? "start" : "stop"), verifySignature: true)
        try st.validateRedaction(); applyControlStatus(st); return st
    }

    func lockDesktopToLocalOnly() async throws -> CloakRemoteControlStatus {
        let st: CloakRemoteControlStatus = try await requestJSON(method: "POST", path: "control/security-profile", body: CloakControlSecurityProfileRequest(securityProfile: CloakSecurityProfile.localOnly.rawValue), verifySignature: true)
        try st.validateRedaction(); applyControlStatus(st); return st
    }

    private func applyControlStatus(_ status: CloakRemoteControlStatus) {
        controlStatus = status
        if var mac = pairedMac, mac.platform != status.platform {
            mac.platform = status.platform
            updateDesktopInRoster(mac, activate: false)
        }
    }

    func fetchWalletsSummary() async throws -> CloakLocalWalletsSummary {
        let s: CloakLocalWalletsSummary = try await requestJSON(method: "GET", path: "wallets/summary", verifySignature: true)
        try s.validateRedaction(); walletsSummary = s; return s
    }

    func fetchPendingApprovals() async throws -> [CloakRemoteApprovalRequest] {
        let res: CloakPendingApprovalsResponse = try await requestJSON(method: "GET", path: "approvals/pending")
        let active = res.approvals.filter { $0.status == .pending && !$0.isExpired() }; pendingApprovals = active; return active
    }

    func submitApprovalDecision(id: UUID, decision: CloakRemoteApprovalDecisionRequest) async throws -> CloakRemoteApprovalDecisionResponse {
        let res: CloakRemoteApprovalDecisionResponse = try await requestJSON(method: "POST", path: "approvals/\(id.uuidString)/decision", body: decision)
        pendingApprovals.removeAll { $0.id == id }; return res
    }

    func fetchGuardianBundle() async throws -> CloakVaultGuardianBundle {
        let b: CloakVaultGuardianBundle = try await requestJSON(method: "GET", path: "vault/guardian-bundle", verifySignature: true, notFoundMessage: "Stage a .cloakvault recovery shard in Cloak Desktop first.")
        try b.verifyIntegrity(); return b
    }
    func sendChatTurn(_ request: CloakChatTurnRequest) async throws -> CloakChatTurnResponse {
        try await requestJSON(method: "POST", path: "chat/turn", body: request, timeoutOverride: 80.0)
    }
    func fetchIncomingTransfers() async throws -> [CloakTranscript] { let b: [CloakTranscript] = try await requestJSON(method: "GET", path: "transfers"); for i in b { try i.validate() }; return b }
    func sendTranscript(_ snapshot: CloakTranscript) async throws { try snapshot.validate(); _ = try await requestRaw(method: "POST", path: "transfers", body: try RegentsJSON.encode(snapshot)) }
    func acknowledgeTransfer(_ id: UUID) async throws { _ = try await requestRaw(method: "DELETE", path: "transfers/\(id.uuidString)", allow404: true) }
    func screenshotFolders(on deviceID: UUID? = nil) async throws -> [CloakScreenshotFolder] {
        struct Res: Decodable { let folders: [CloakScreenshotFolder] }
        let res: Res = try await requestJSON(method: "GET", path: "screenshots/folders", deviceID: deviceID, notFoundMessage: "Update Cloak Desktop to search screenshots.")
        return res.folders
    }

    func searchScreenshots(_ search: CloakScreenshotSearch, on deviceID: UUID? = nil) async throws -> [CloakScreenshotResult] {
        struct Res: Decodable { enum State: String, Decodable { case searching, ready, failed }; let state: State; let results: [CloakScreenshotResult]; let error: String? }
        try Task.checkCancellation()
        let path = "screenshots/search/\(search.id.uuidString)", encoded = try RegentsJSON.encode(search)
        let sub = Task {
            _ = try await requestRaw(method: "POST", path: "screenshots/search", body: encoded, deviceID: deviceID,
                                     expectedStatuses: 202...202, notFoundMessage: "This folder is no longer available. Refresh the approved folders.")
        }
        defer { if Task.isCancelled, isPairedAndConfirmed { Task { _ = try? await self.requestRaw(method: "DELETE", path: path, deviceID: deviceID, allow404: true) } } }
        _ = try await sub.value
        let maxPollAttempts = 45
        for _ in 0..<maxPollAttempts {
            try Task.checkCancellation()
            let res: Res = try await requestJSON(method: "GET", path: path, deviceID: deviceID, notFoundMessage: "This search has expired. Search again.")
            switch res.state {
            case .ready: return res.results
            case .failed: throw CloakCompanionTransportError.serverError(0, res.error ?? "Cloak couldn’t finish this search. Try again.")
            case .searching: try await Task.sleep(for: .seconds(1))
            }
        }
        throw CloakCompanionTransportError.serverError(504, "Screenshot search timed out on Cloak Desktop. Try again.")
    }

    func screenshotImage(_ result: CloakScreenshotResult, searchID: UUID, on deviceID: UUID? = nil) async throws -> Data {
        guard UUID(uuidString: result.id) != nil else { throw CloakCompanionTransportError.notFound("Cloak returned an invalid screenshot.") }
        return try await requestRaw(method: "GET", path: "screenshots/search/\(searchID.uuidString)/results/\(result.id)", deviceID: deviceID,
                                    notFoundMessage: "This screenshot is no longer available. Search again.", responseLimit: 1_480_000)
    }

    func streamChatTurn(_ request: CloakChatTurnRequest) -> AsyncThrowingStream<CloakStreamEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor [weak self] in
                guard let self else { continuation.finish(throwing: CloakCompanionTransportError.notPaired); return }
                guard let mac = self.pairedMac, mac.confirmed else {
                    continuation.finish(throwing: CloakCompanionTransportError.notPaired); return
                }
                let posture = self.networkPostureProvider()
                let allowLAN = posture.isWiFi || posture.isOnline
                let allowTailscale = posture.isOnline && self.allowedConnectionsProvider() != .localOnly
                let candidates = mac.resolvedCandidates(discoveredMacs: [], preferLAN: true, allowTailscale: allowTailscale)
                    .filter { candidate in
                        switch candidate.route {
                        case .lan: allowLAN
                        case .tailscale: allowTailscale
                        case .offline: false
                        }
                    }
                guard !candidates.isEmpty else {
                    self.activeRoute = .offline
                    continuation.finish(throwing: CloakCompanionTransportError.unreachable(mac.deviceName))
                    return
                }
                let session = self.session
                for candidate in candidates {
                    let receivedFlag = OSAllocatedUnfairLock(initialState: false)
                    do {
                        try await Self.runMeshStreamCandidate(
                            origin: candidate.origin,
                            bearerToken: mac.token,
                            request: request,
                            session: session
                        ) { event in
                            receivedFlag.withLock { $0 = true }
                            continuation.yield(event)
                        }
                        self.recordActiveRoute(candidate.route)
                        continuation.finish()
                        return
                    } catch is CancellationError {
                        continuation.finish(throwing: CancellationError())
                        return
                    } catch let error as URLError where error.code == .cancelled {
                        continuation.finish(throwing: CancellationError())
                        return
                    } catch let streamErr as CloakMeshStreamError {
                        switch streamErr {
                        case .unauthorized:
                            self.disconnectLocally()
                            continuation.finish(throwing: CloakCompanionTransportError.unauthorized)
                        case .forbidden(let msg):
                            continuation.finish(throwing: CloakCompanionTransportError.forbidden(msg))
                        case .notFound(let msg):
                            continuation.finish(throwing: CloakCompanionTransportError.notFound(msg))
                        case .serverError(let code, let detail):
                            continuation.finish(throwing: CloakCompanionTransportError.serverError(code, detail))
                        }
                        return
                    } catch {
                        let hadEvents = receivedFlag.withLock { $0 }
                        if hadEvents {
                            continuation.finish(throwing: error)
                            return
                        }
                        Self.logger.info("Cloak SSE candidate \(candidate.route.rawValue, privacy: .public) failed for /chat/stream")
                    }
                }
                self.activeRoute = .offline
                continuation.finish(throwing: CloakCompanionTransportError.unreachable(mac.deviceName))
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @concurrent
    private static func runMeshStreamCandidate(
        origin: URL,
        bearerToken: String,
        request: CloakChatTurnRequest,
        session: URLSession,
        onEvent: @escaping @Sendable (CloakStreamEvent) -> Void
    ) async throws {
        try await CloakMeshStreamClient.streamFromOrigin(
            origin: origin,
            bearerToken: bearerToken,
            request: request,
            session: session,
            timeoutInterval: 120,
            onEvent: onEvent
        )
    }

    // MARK: - Generic JSON & LAN-First / Tailscale-Fallback Execution

    private func requestJSON<Body: Encodable, Response: Decodable>(
        method: String, path: String, body: Body? = EmptyBody?.none, deviceID: UUID? = nil,
        verifySignature: Bool = false, notFoundMessage: String? = nil, expectedStatuses: ClosedRange<Int> = 200...299,
        timeoutOverride: TimeInterval? = nil
    ) async throws -> Response {
        let data = try await requestRaw(method: method, path: path, body: try body.map { try RegentsJSON.encode($0) }, deviceID: deviceID,
                                        verifySignature: verifySignature, expectedStatuses: expectedStatuses, notFoundMessage: notFoundMessage,
                                        timeoutOverride: timeoutOverride)
        return try RegentsJSON.decode(Response.self, from: data)
    }

    private func requestRaw(
        method: String, path: String, body: Data? = nil, deviceID: UUID? = nil, verifySignature: Bool = false,
        expectedStatuses: ClosedRange<Int> = 200...299, notFoundMessage: String? = nil, allow404: Bool = false,
        responseLimit: Int? = nil, timeoutOverride: TimeInterval? = nil
    ) async throws -> Data {
        try Task.checkCancellation()
        guard let mac = pairedMac, mac.confirmed, deviceID == nil || mac.id == deviceID else { throw CloakCompanionTransportError.notPaired }
        let (status, data, response, route) = try await performRequest(mac: mac, method: method, path: path, body: body, responseLimit: responseLimit, timeoutOverride: timeoutOverride)
        try Task.checkCancellation()
        if allow404 && status == 404 { recordActiveRoute(route); return data }
        try validateHTTPStatus(status, data: data, expectedStatuses: expectedStatuses, notFoundMessage: notFoundMessage)
        if verifySignature, !CloakCompanionSignatureVerifier.verify(headerValue: response.value(forHTTPHeaderField: CloakCompanionProtocol.signatureHeaderName),
                                                                    body: data, bearerToken: mac.token) {
            throw CloakCompanionTransportError.invalidSignature
        }
        recordActiveRoute(route); return data
    }

    private func performRequest(mac: CloakPairedMacEndpoint, method: String, path: String, body: Data? = nil,
                                authorizationOverride: String? = nil, responseLimit: Int? = nil,
                                timeoutOverride: TimeInterval? = nil) async throws -> (Int, Data, HTTPURLResponse, CloakTransportRoute) {
        let posture = networkPostureProvider()
        let allowLAN = posture.isWiFi || posture.isOnline
        let allowTailscale = posture.isOnline && allowedConnectionsProvider() != .localOnly
        let candidates = mac.resolvedCandidates(discoveredMacs: [], preferLAN: true, allowTailscale: allowTailscale)
            .filter { candidate in
                switch candidate.route {
                case .lan: allowLAN
                case .tailscale: allowTailscale
                case .offline: false
                }
            }
        guard !candidates.isEmpty else {
            activeRoute = .offline
            throw CloakCompanionTransportError.unreachable(mac.deviceName)
        }
        for candidate in candidates {
            var req = URLRequest(url: candidate.origin.appendingPathComponent("v1").appendingPathComponent(path))
            req.httpMethod = method; req.httpBody = body
            req.timeoutInterval = timeoutOverride ?? (candidate.route == .lan ? 3.5 : (posture.isConstrained ? 12.0 : 8.0))
            req.setValue("Bearer \(authorizationOverride ?? mac.token)", forHTTPHeaderField: "Authorization")
            req.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
            if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            do {
                let (data, response) = if let responseLimit { try await Self.limitedResponse(for: req, session: session, limit: responseLimit) }
                else { try await session.data(for: req) }
                guard let http = response as? HTTPURLResponse, response.url == req.url else { continue }
                return (http.statusCode, data, http, candidate.route)
            } catch let error as URLError where error.code == .cancelled { throw error }
            catch let error as CloakCompanionTransportError { throw error }
            catch { Self.logger.info("Cloak candidate \(candidate.route.rawValue, privacy: .public) failed for /\(path, privacy: .public)") }
        }
        activeRoute = .offline; throw CloakCompanionTransportError.unreachable(mac.deviceName)
    }

    @concurrent
    private static func limitedResponse(for request: URLRequest, session: URLSession, limit: Int) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request); defer { bytes.task.cancel() }
        let tooLarge = CloakCompanionTransportError.serverError(413, "This screenshot is too large to open.")
        guard response.expectedContentLength <= limit else { throw tooLarge }
        var data = Data(); data.reserveCapacity(Int(max(0, response.expectedContentLength)))
        for try await byte in bytes { guard data.count < limit else { throw tooLarge }; data.append(byte) }
        return (data, response)
    }

    private func recordActiveRoute(_ route: CloakTransportRoute) {
        activeRoute = route
        if var mac = pairedMac, mac.lastResolvedRoute != route {
            mac.lastResolvedRoute = route; mac.lastSeenAt = Date()
            updateDesktopInRoster(mac, activate: false)
        }
    }

    private func validateHTTPStatus(_ status: Int, data: Data, expectedStatuses: ClosedRange<Int>, notFoundMessage: String?) throws {
        guard !expectedStatuses.contains(status) else { return }
        struct ErrorPayload: Decodable { let error, message: String? }
        let payload = try? RegentsJSON.decode(ErrorPayload.self, from: data)
        let detail = payload?.error ?? payload?.message
        switch status {
        case 401: disconnectLocally(); throw CloakCompanionTransportError.unauthorized
        case 403: throw CloakCompanionTransportError.forbidden(detail ?? "Cloak rejected this request due to security checks.")
        case 404: throw CloakCompanionTransportError.notFound(notFoundMessage ?? detail ?? "Resource not available on paired Cloak Desktop.")
        case 409: throw CloakCompanionTransportError.conflict(detail ?? "This request was already decided.")
        case 410: throw CloakCompanionTransportError.expired(detail ?? "This approval request has expired.")
        default: throw CloakCompanionTransportError.serverError(status, detail)
        }
    }

    #if DEBUG
    func seedPreviewCompanion(deviceName: String = "Sean’s Mac Studio", platform: CloakDesktopPlatform = .macos, summary: CloakLocalWalletsSummary, approvals: [CloakRemoteApprovalRequest] = [], control: CloakRemoteControlStatus? = nil) {
        hasHydrated = true
        let previewMac = CloakPairedMacEndpoint(
            id: UUID(uuidString: "C10AC000-0000-0000-0000-000000000001") ?? UUID(), deviceName: deviceName, fingerprint: "a1b2c3d4e5f60718",
            bonjourServiceName: "SeanMacStudio._cloak-handoff._tcp", lanOrigin: URL(string: "http://192.168.1.42:17654"),
            tailscaleOrigin: URL(string: "https://sean-mac-studio.tail1234.ts.net:8443"), token: "preview-device-token", invitation: nil, confirmed: true, lastResolvedRoute: .lan, platform: platform
        )
        applyRoster(CloakPairedDesktopRoster(desktops: [previewMac], activeDesktopID: previewMac.id), persist: false)
        activeRoute = .lan; walletsSummary = summary; pendingApprovals = approvals
        remoteModels = [
            CloakMeshModel(id: "qwen3.5-27b-q4", name: "Qwen 3.5 27B", family: "qwen", sizeBytes: 17_400_000_000, loaded: true, pinned: true, capabilities: ["tools", "reasoning"], quant: "Q4_K_M"),
            CloakMeshModel(id: "llama3.3-70b-q4", name: "Llama 3.3 70B", family: "llama", sizeBytes: 42_500_000_000, loaded: false, pinned: false, capabilities: ["tools"], quant: "Q4_K_M"),
        ]
        controlStatus = control ?? CloakRemoteControlStatus(
            platform: platform, deviceName: deviceName, securityProfile: summary.securityProfile, appsPaused: false, connectedAppCount: 2,
            earn: .init(providers: [
                .init(id: "darkbloom", name: "Darkbloom", status: "serving", canControl: true, activeModel: "Qwen 3.8 27B", requestsServed: 48, formattedEarnedUSD: "$3.40", settlement: "0% Regents cut · EigenLayer", detail: "Serving idle compute"),
                .init(id: "antseed", name: "Antseed", status: "coming_soon", canControl: false, settlement: "P2P USDC on Base", detail: "Peer-to-peer AI inference marketplace"),
            ]),
            updatedAt: summary.generatedAt
        )
    }
    #endif
}
