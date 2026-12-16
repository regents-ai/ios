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

struct DarkbloomTelemetrySample: Identifiable, Sendable, Equatable {
    let id: UUID
    let timestamp: Date
    let tokensPerSecond: Double?
    let memoryUsedGB: Double?
    let requestsServed: Int
    let activeRequests: Int
    let isServing: Bool

    init(
        id: UUID = UUID(), timestamp: Date = Date(), tokensPerSecond: Double?,
        memoryUsedGB: Double?, requestsServed: Int, activeRequests: Int, isServing: Bool
    ) {
        self.id = id; self.timestamp = timestamp; self.tokensPerSecond = tokensPerSecond
        self.memoryUsedGB = memoryUsedGB; self.requestsServed = requestsServed
        self.activeRequests = activeRequests; self.isServing = isServing
    }
}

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

private final class CloakCompanionSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, Sendable {
    private let pinnedSPKI = OSAllocatedUnfairLock<String?>(initialState: nil)

    func setExpectedSPKIPin(_ pin: String?) {
        let normalized = CloakSPKIPinVerifier.normalizedPin(pin)
        pinnedSPKI.withLock { $0 = normalized }
    }

    var currentExpectedSPKIPin: String? {
        pinnedSPKI.withLock { $0 }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let host = challenge.protectionSpace.host.lowercased()
        if host.hasSuffix(".ts.net") {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        if CloakEndpointValidator.isPrivateOrLocalHost(host),
           let expectedPin = pinnedSPKI.withLock({ $0 })
        {
            guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
                  let leaf = chain.first
            else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            let leafDER = SecCertificateCopyData(leaf) as Data
            if CloakSPKIPinVerifier.verify(certificateDER: leafDER, expectedPin: expectedPin) {
                completionHandler(.useCredential, URLCredential(trust: serverTrust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }
}

private struct LegacyCloakPeerConnection: Decodable {
    let id: UUID; let origin: URL; let name, token: String; let invitation: String?; let confirmed: Bool
}

enum CloakCompanionKeychain {
    enum GuardianLoadResult: Sendable {
        case loaded(CloakVaultGuardianBundle)
        case notFound
        case authCancelled
        case corrupted(String)
    }

    private static let endpointService = "com.regentslabs.mobile.cloak-companion-endpoint.v2"
    private static let guardianService = "com.regentslabs.mobile.cloak-vault-guardian.v1"
    private static let approvalSigningKeyService = "com.regentslabs.mobile.cloak-approval-signing-key.v1"
    private static let account = "default"
    private static let writeQueue = DispatchQueue(label: "com.regentslabs.mobile.cloak-keychain", qos: .utility)
    private static let guardianQueue = DispatchQueue(label: "com.regentslabs.mobile.cloak-guardian-keychain", qos: .userInitiated)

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
        let data = try RegentsJSON.encode(value)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            delete(service: service)
        }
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
    static func savePairedEndpointAsync(_ endpoint: CloakPairedMacEndpoint) { writeQueue.async { try? write(endpoint, service: endpointService) } }
    static func deletePairedEndpointAsync() { writeQueue.async { delete(service: endpointService) } }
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
    static func hasStoredGuardianBundleOffMain() async -> Bool {
        await withCheckedContinuation { continuation in
            guardianQueue.async { continuation.resume(returning: hasStoredGuardianBundle()) }
        }
    }
    static func saveGuardianBundleOffMain(_ bundle: CloakVaultGuardianBundle) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            guardianQueue.async {
                do {
                    try saveGuardianBundle(bundle)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    static func loadGuardianBundleOffMain(prompt: String? = "Verify your .cloakvault recovery guardian") async -> GuardianLoadResult {
        await withCheckedContinuation { continuation in
            guardianQueue.async {
                var q: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: guardianService,
                    kSecAttrAccount as String: account,
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                ]
                if let prompt {
                    let ctx = LAContext()
                    ctx.localizedReason = prompt
                    q[kSecUseAuthenticationContext as String] = ctx
                }
                var res: AnyObject?
                let status = SecItemCopyMatching(q as CFDictionary, &res)
                switch status {
                case errSecSuccess:
                    guard let data = res as? Data, let decoded = try? RegentsJSON.decode(CloakVaultGuardianBundle.self, from: data) else {
                        continuation.resume(returning: .corrupted("Stored recovery shard could not be decoded. Re-sync from Cloak Desktop."))
                        return
                    }
                    continuation.resume(returning: .loaded(decoded))
                case errSecItemNotFound:
                    continuation.resume(returning: .notFound)
                case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
                    continuation.resume(returning: .authCancelled)
                default:
                    continuation.resume(returning: .corrupted("Keychain could not read the recovery shard (status \(status))."))
                }
            }
        }
    }
    static func deleteGuardianBundleOffMain() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            guardianQueue.async {
                delete(service: guardianService)
                continuation.resume()
            }
        }
    }

    private enum ApprovalSigningKey {
        case secureEnclave(SecureEnclave.P256.Signing.PrivateKey)
        case software(P256.Signing.PrivateKey)

        var publicKeyX963Base64: String {
            switch self {
            case .secureEnclave(let key): key.publicKey.x963Representation.base64EncodedString()
            case .software(let key): key.publicKey.x963Representation.base64EncodedString()
            }
        }

        func signDERBase64(_ payload: Data) throws -> String {
            switch self {
            case .secureEnclave(let key):
                return try key.signature(for: payload).derRepresentation.base64EncodedString()
            case .software(let key):
                return try key.signature(for: payload).derRepresentation.base64EncodedString()
            }
        }
    }

    private static func loadOrCreateApprovalSigningKey() throws -> ApprovalSigningKey {
        let storedData = readRaw(service: approvalSigningKeyService)
        if SecureEnclave.isAvailable {
            if let storedData, let loaded = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: storedData) {
                return .secureEnclave(loaded)
            }
            var err: Unmanaged<CFError>?
            if let ac = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                [.privateKeyUsage],
                &err
            ), let created = try? SecureEnclave.P256.Signing.PrivateKey(accessControl: ac) {
                try writeRaw(created.dataRepresentation, service: approvalSigningKeyService)
                return .secureEnclave(created)
            }
        }
        if let storedData, let loaded = try? P256.Signing.PrivateKey(rawRepresentation: storedData) {
            return .software(loaded)
        }
        let created = P256.Signing.PrivateKey()
        try writeRaw(created.rawRepresentation, service: approvalSigningKeyService)
        return .software(created)
    }

    /// Exports the device-bound P-256 public key (uncompressed X9.63 base64) so Cloak Desktop
    /// stores it on `POST /v1/pair` and cryptographically verifies every remote approval signature.
    static func approvalSigningPublicKeyBase64() throws -> String {
        try loadOrCreateApprovalSigningKey().publicKeyX963Base64
    }

    /// Signs a Cloak remote approval decision (`approvalId|challengeNonce|decision`)
    /// with a device-bound P-256 key stored in Secure Enclave (when available) or Keychain.
    /// Emits raw base64 ASN.1 DER matching Cloak Desktop's `verifyApprovalSignature`.
    static func signApprovalDecision(approvalID: UUID, challengeNonce: String, decision: CloakRemoteApprovalDecision) throws -> String {
        let payload = CloakRemoteApprovalDecisionRequest.canonicalSigningPayload(
            approvalID: approvalID, challengeNonce: challengeNonce, decision: decision
        )
        return try loadOrCreateApprovalSigningKey().signDERBase64(payload)
    }

    /// Signs a v3 RFC 8785 JCS exact-effect approval binding (`v3|<decision>|<jcs-json>`)
    /// with the device-bound P-256 key stored in Secure Enclave or Keychain.
    static func signApprovalDecisionV3(binding: CloakApprovalBindingV3, decision: CloakRemoteApprovalDecision) throws -> String {
        let payload = try CloakRemoteApprovalDecisionRequest.canonicalSigningPayloadV3(
            binding: binding, decision: decision
        )
        return CloakCompanionProtocol.approvalSignaturePrefix + (try loadOrCreateApprovalSigningKey().signDERBase64(payload))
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

    private struct DevicePayload: Decodable {
        let name: String
        let platform: String?
        let capabilities: [String]?

        enum CodingKeys: String, CodingKey { case name, platform, capabilities }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            platform = try c.decodeIfPresent(String.self, forKey: .platform)
            if let arr = try? c.decodeIfPresent([String].self, forKey: .capabilities) {
                capabilities = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
            } else if let str = try? c.decodeIfPresent(String.self, forKey: .capabilities) {
                capabilities = str.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
            } else {
                capabilities = nil
            }
        }
    }

    private struct CompanionCacheSnapshot: Codable, Sendable {
        let walletsSummary: CloakLocalWalletsSummary?
        let controlStatus: CloakRemoteControlStatus?
        let remoteModels: [CloakMeshModel]
    }

    private(set) var pairedMac: CloakPairedMacEndpoint?
    private(set) var discoveredMacs: [CloakDiscoveredMac] = []
    private(set) var activeRoute: CloakTransportRoute = .offline
    private(set) var walletsSummary: CloakLocalWalletsSummary?
    private(set) var controlStatus: CloakRemoteControlStatus?
    private(set) var darkbloomTelemetryHistory: [DarkbloomTelemetrySample] = []
    private(set) var pendingApprovals: [CloakRemoteApprovalRequest] = []
    private(set) var remoteModels: [CloakMeshModel] = []
    private(set) var agentHomeSnapshot: CloakAgentHomeSnapshot?
    private(set) var desktopAllowances: CloakDesktopAllowancesResponse?
    private(set) var aztecHandoffs: [CloakAztecHandoffSession] = []
    private(set) var aztecHandoffSnapshot: CloakAztecHandoffListResponse?
    private(set) var isLoadingRemoteModels = false
    private(set) var isLoadingAgentHome = false
    private(set) var isLoadingAllowances = false
    private(set) var isLoadingAztecHandoffs = false
    private(set) var isRefreshing = false
    private(set) var isPairing = false
    private(set) var isBrowsingLAN = false
    private(set) var lastWalletsSummaryWasAuthenticatedTLS = false
    var lastError: String?

    @ObservationIgnored var allowedConnectionsProvider: @MainActor () -> AllowedConnectionsPolicy = { .cloudAllowed }
    @ObservationIgnored var networkPostureProvider: @MainActor () -> RegentNetworkPosture = { .onlineWiFi }
    @ObservationIgnored var onDisconnected: (@MainActor () -> Void)?
    @ObservationIgnored private let snapshotStore = RegentDiskSnapshotStore<CompanionCacheSnapshot>(
        fileURL: RegentDiskSnapshotStore<CompanionCacheSnapshot>.defaultCacheURL(filename: "cloak-companion.v1.json")
    )
    @ObservationIgnored private var lastCompanionRefreshAt: Date = .distantPast
    @ObservationIgnored private var hasHydrated = false
    @ObservationIgnored private var pairingEpoch: UInt64 = 0
    @ObservationIgnored private var controlGeneration: UInt64 = 0
    @ObservationIgnored private var approvalsGeneration: UInt64 = 0
    @ObservationIgnored private var walletsGeneration: UInt64 = 0
    @ObservationIgnored private var modelsGeneration: UInt64 = 0
    @ObservationIgnored private var aztecGeneration: UInt64 = 0
    @ObservationIgnored private var activeTailscaleStreamTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var activeResolvers: [String: NWConnection] = [:]
    @ObservationIgnored private var activeProbeOrigins: Set<String> = []
    @ObservationIgnored private let networkQueue = DispatchQueue(label: "com.regentslabs.mobile.cloak-bonjour", qos: .utility)
    @ObservationIgnored private let sessionDelegate = CloakCompanionSessionDelegate()
    @ObservationIgnored private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false; cfg.urlCredentialStorage = nil; cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 8; cfg.timeoutIntervalForResource = 120
        return URLSession(configuration: cfg, delegate: sessionDelegate, delegateQueue: nil)
    }()

    init() {}
    var isPairedAndConfirmed: Bool { pairedMac?.confirmed == true }
    var pairedDeviceName: String { pairedMac?.deviceName ?? "Cloak Desktop" }
    var pairedPlatform: CloakDesktopPlatform { controlStatus?.platform ?? pairedMac?.platform ?? .unknown }

    /// Authenticated desktop capabilities sourced from HMAC-signed `/v1/control/status`
    /// and authenticated `/v1/device` (never from unauthenticated mDNS TXT alone).
    var effectiveCapabilities: Set<String> {
        var set = Set<String>()
        if let caps = controlStatus?.capabilities {
            for c in caps { set.insert(c.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        }
        if let caps = pairedMac?.capabilities {
            for c in caps { set.insert(c.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        }
        return set
    }

    func hasCapability(_ capability: String) -> Bool {
        effectiveCapabilities.contains(capability.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    var supportsOpenFaceBrowse: Bool { hasCapability("openface-browse") }
    var supportsAgentHome: Bool { hasCapability("agent-home") }
    var supportsClearSign: Bool { hasCapability("clear-sign") }
    var supportsWorkOps: Bool { hasCapability("work-ops") || hasCapability("poidh") }
    var supportsSecretsBroker: Bool { hasCapability("secrets-broker") }
    var supportsAztecZkTls: Bool { hasCapability(CloakAztecProtocol.capabilityToken) }

    func hydrate() async {
        guard !hasHydrated else { return }; hasHydrated = true
        let epoch = pairingEpoch
        let store = snapshotStore
        let (saved, legacy, cached) = await Self.loadStoredAndLegacyOffMain(snapshotStore: store)
        guard pairingEpoch == epoch, pairedMac == nil else { return }
        if let saved {
            pairedMac = saved
            sessionDelegate.setExpectedSPKIPin(saved.spkiPin)
            activeRoute = saved.lastResolvedRoute ?? .offline
            if let cached, cached.ownerKey == saved.id.uuidString {
                if walletsSummary == nil { walletsSummary = cached.payload.walletsSummary }
                if controlStatus == nil { controlStatus = cached.payload.controlStatus }
                if remoteModels.isEmpty { remoteModels = cached.payload.remoteModels }
            }
        } else if let legacy {
            let migrated = CloakPairedMacEndpoint(
                id: legacy.id, deviceName: legacy.name,
                lanOrigin: CloakEndpointValidator.validatedLANOrigin(legacy.origin.absoluteString),
                tailscaleOrigin: CloakEndpointValidator.validatedTailscaleOrigin(legacy.origin.absoluteString),
                token: legacy.token, invitation: legacy.invitation, confirmed: legacy.confirmed
            )
            pairedMac = migrated; CloakCompanionKeychain.savePairedEndpointAsync(migrated)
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
    ) async -> (CloakPairedMacEndpoint?, LegacyCloakPeerConnection?, RegentCachedSnapshot<CompanionCacheSnapshot>?) {
        (CloakCompanionKeychain.loadPairedEndpoint(),
         PrivateCloudKeychain.loadData(for: .cloakPeer).flatMap { try? RegentsJSON.decode(LegacyCloakPeerConnection.self, from: $0) },
         snapshotStore.load())
    }

    func handleAllowedConnectionsChanged(_ policy: AllowedConnectionsPolicy) {
        guard policy == .localOnly else { return }
        aztecGeneration &+= 1
        approvalsGeneration &+= 1
        aztecHandoffs = []
        aztecHandoffSnapshot = nil
        isLoadingAztecHandoffs = false
        pendingApprovals.removeAll { $0.kind.isAztecZkTlsAction }
        let tasks = activeTailscaleStreamTasks.values
        activeTailscaleStreamTasks.removeAll()
        for task in tasks { task.cancel() }
        if activeRoute == .tailscale {
            activeRoute = .offline
            if var mac = pairedMac, mac.lastResolvedRoute == .tailscale {
                mac.lastResolvedRoute = .offline
                pairedMac = mac
            }
        }
    }

    func startLANDiscovery() {
        let posture = networkPostureProvider()
        guard posture.isWiFi || posture.isOnline else { return }
        guard browser == nil else { return }
        let params = NWParameters(); params.includePeerToPeer = true
        let nwBrowser = NWBrowser(for: .bonjourWithTXTRecord(type: CloakCompanionProtocol.bonjourServiceType, domain: "local."), using: params)
        nwBrowser.stateUpdateHandler = { [weak self, weak nwBrowser] state in
            Task { @MainActor [weak self, weak nwBrowser] in
                guard let self, let nwBrowser, self.browser === nwBrowser else { return }
                switch state {
                case .ready:
                    self.isBrowsingLAN = true
                case .failed, .cancelled:
                    self.browser = nil
                    self.isBrowsingLAN = false
                default:
                    break
                }
            }
        }
        nwBrowser.browseResultsChangedHandler = { [weak self, weak nwBrowser] results, _ in
            Task { @MainActor [weak self, weak nwBrowser] in
                guard let self, let nwBrowser, self.browser === nwBrowser else { return }
                self.handleBrowseResults(results)
            }
        }
        nwBrowser.start(queue: networkQueue); browser = nwBrowser; isBrowsingLAN = true
    }

    func stopLANDiscovery() {
        browser?.cancel(); browser = nil
        activeResolvers.values.forEach { $0.cancel() }; activeResolvers.removeAll()
        discoveredMacs = []
        isBrowsingLAN = false
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var valid = Set<String>()
        for result in results {
            guard case .service(let serviceName, _, _, _) = result.endpoint, case .bonjour(let txt) = result.metadata,
                  let parsed = CloakBonjourTXTRecord.parse(Self.extractTXTDictionary(txt)) else { continue }
            valid.insert(parsed.fingerprint)
            let key = parsed.fingerprint; guard activeResolvers[key] == nil else { continue }
            let conn = NWConnection(to: result.endpoint, using: .tcp); activeResolvers[key] = conn
            let preferHTTPS = (pairedMac?.lanOrigin?.scheme?.lowercased() == "https") || (pairedMac?.spkiPin != nil)
            conn.stateUpdateHandler = { [weak self, weak conn] state in
                switch state {
                case .ready:
                    let url = Self.lanURL(from: conn?.currentPath?.remoteEndpoint, useHTTPS: preferHTTPS); conn?.cancel()
                    Task { @MainActor [weak self, weak conn] in
                        guard let self else { return }
                        if let conn, self.activeResolvers[key] === conn { self.activeResolvers.removeValue(forKey: key) }
                        if let url { self.upsertDiscoveredMac(CloakDiscoveredMac(serviceName: serviceName, lanOrigin: url, txt: parsed)) }
                    }
                case .failed, .cancelled:
                    Task { @MainActor [weak self, weak conn] in
                        guard let self else { return }
                        if let conn, self.activeResolvers[key] === conn { self.activeResolvers.removeValue(forKey: key) }
                    }
                default: break
                }
            }
            conn.start(queue: networkQueue)
        }
        discoveredMacs.removeAll { !valid.contains($0.txt.fingerprint) }
    }

    private func upsertDiscoveredMac(_ mac: CloakDiscoveredMac) {
        if let idx = discoveredMacs.firstIndex(where: { $0.id == mac.id }) { discoveredMacs[idx] = mac } else { discoveredMacs.append(mac) }
        guard let paired = pairedMac, paired.confirmed, let fp = paired.fingerprint,
              fp.lowercased() == mac.txt.fingerprint.lowercased() else { return }
        if paired.lanOrigin != mac.lanOrigin || activeRoute == .offline {
            Task { await verifyAndAdoptCandidateEndpoint(origin: mac.lanOrigin, isTailscale: false, serviceName: mac.serviceName, platform: mac.txt.platform, expectedFingerprint: fp) }
        }
        if allowedConnectionsProvider() != .localOnly, let ts = mac.txt.tailscaleOrigin, paired.tailscaleOrigin != ts {
            Task { await verifyAndAdoptCandidateEndpoint(origin: ts, isTailscale: true, serviceName: mac.serviceName, platform: mac.txt.platform, expectedFingerprint: fp) }
        }
    }

    /// Verifies a Bonjour-advertised candidate endpoint before adopting its updated IP/origin.
    /// When TLS authenticates the desktop (SPKI-pinned LAN HTTPS or Tailscale CA HTTPS), probes
    /// `GET /v1/device` directly because TLS already authenticated the server before sending headers.
    private func verifyAndAdoptCandidateEndpoint(
        origin: URL, isTailscale: Bool, serviceName: String, platform: CloakDesktopPlatform?, expectedFingerprint: String
    ) async {
        let probeKey = origin.absoluteString.lowercased()
        guard !activeProbeOrigins.contains(probeKey) else { return }
        activeProbeOrigins.insert(probeKey)
        defer { activeProbeOrigins.remove(probeKey) }
        let epoch = pairingEpoch
        guard let paired = pairedMac, paired.confirmed,
              paired.fingerprint?.lowercased() == expectedFingerprint.lowercased() else { return }
        if isTailscale && allowedConnectionsProvider() == .localOnly { return }

        let isServerAuthenticatedByTLS = origin.scheme?.lowercased() == "https"
            && (isTailscale || paired.spkiPin != nil)

        do {
            if isServerAuthenticatedByTLS {
                let deviceURL = origin.appendingPathComponent("v1").appendingPathComponent("device")
                var req = URLRequest(url: deviceURL)
                req.httpMethod = "GET"
                req.timeoutInterval = isTailscale ? 6.0 : 3.0
                req.setValue("Bearer \(paired.token)", forHTTPHeaderField: "Authorization")
                let (_, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      response.url == req.url else { return }
            } else {
                let nonce = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
                guard var components = URLComponents(url: origin.appendingPathComponent("v1").appendingPathComponent("probe"), resolvingAgainstBaseURL: false) else { return }
                components.queryItems = [URLQueryItem(name: "nonce", value: nonce)]
                guard let probeURL = components.url else { return }

                var req = URLRequest(url: probeURL)
                req.httpMethod = "GET"
                req.timeoutInterval = 3.0
                req.setValue(nonce, forHTTPHeaderField: "X-Cloak-Challenge")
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
            }
            guard pairingEpoch == epoch, var current = pairedMac, current.id == paired.id,
                  current.fingerprint?.lowercased() == expectedFingerprint.lowercased() else { return }
            if isTailscale && allowedConnectionsProvider() == .localOnly { return }
            if isTailscale { current.tailscaleOrigin = origin } else { current.lanOrigin = origin }
            current.bonjourServiceName = serviceName
            if let platform { current.platform = platform }
            let route: CloakTransportRoute = isTailscale ? .tailscale : .lan
            current.lastResolvedRoute = route
            current.lastSeenAt = Date()
            pairedMac = current
            activeRoute = route
            CloakCompanionKeychain.savePairedEndpointAsync(current)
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

    private nonisolated static func lanURL(from endpoint: NWEndpoint?, useHTTPS: Bool = false) -> URL? {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        let raw = switch host {
        case .ipv4(let a): "\(a)"
        case .ipv6(let a): "[\("\(a)".split(separator: "%").first.map(String.init) ?? "\(a)")]"
        case .name(let n, _): n
        @unknown default: ""
        }
        let scheme = useHTTPS ? "https" : "http"
        return raw.isEmpty ? nil : CloakEndpointValidator.validatedLANOrigin("\(scheme)://\(raw.split(separator: "%").first.map(String.init) ?? raw):\(port.rawValue)")
    }

    // MARK: - Pairing & Lifecycle

    private struct PairRegistrationPayload: Encodable {
        let name: String
        let token: String
        let publicKey: String
        let deviceKind: String
    }

    func pair(with invite: CloakPairingInvite) async throws {
        guard !isPairing else { return }
        isPairing = true
        let previousPin = pairedMac?.spkiPin
        var committed = false
        sessionDelegate.setExpectedSPKIPin(invite.spkiPin)
        defer {
            isPairing = false
            if !committed { sessionDelegate.setExpectedSPKIPin(previousPin) }
        }
        let token = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var endpoint = CloakPairedMacEndpoint(
            deviceName: invite.deviceName, fingerprint: invite.fingerprint, bonjourServiceName: invite.bonjourServiceName,
            lanOrigin: invite.lanOrigin, tailscaleOrigin: invite.tailscaleOrigin, token: token, invitation: invite.invite,
            platform: invite.platform, spkiPin: invite.spkiPin
        )
        let publicKey = try CloakCompanionKeychain.approvalSigningPublicKeyBase64()
        let body = try RegentsJSON.encode(PairRegistrationPayload(
            name: UIDevice.current.name,
            token: endpoint.token,
            publicKey: publicKey,
            deviceKind: "phone"
        ))
        let (reg, regData, _, _, _) = try await performRequest(mac: endpoint, method: "POST", path: "pair", body: body, authorizationOverride: invite.invite)
        guard reg == 200 || reg == 202 else {
            let bodyText = String(data: regData, encoding: .utf8)?.lowercased() ?? ""
            if reg == 401 && (bodyText.contains("invitation") || bodyText.contains("expired") || bodyText.contains("unavailable")) {
                throw CloakCompanionTransportError.expired("This 5-minute pairing QR code has expired. Generate a fresh QR code in Cloak Desktop.")
            }
            throw CloakCompanionTransportError.unauthorized
        }
        let (status, data, _, route, _) = try await performRequest(mac: endpoint, method: "GET", path: "device")
        guard status == 200 || status == 202 else {
            if status == 401 { throw CloakCompanionTransportError.unauthorized }
            throw CloakCompanionTransportError.serverError(status, nil)
        }
        if let decoded = try? RegentsJSON.decode(DevicePayload.self, from: data) {
            endpoint.deviceName = decoded.name
            if let p = CloakDesktopPlatform.parse(decoded.platform) { endpoint.platform = p }
            if let caps = decoded.capabilities, !caps.isEmpty { endpoint.capabilities = caps }
        }
        endpoint.confirmed = (status == 200)
        if endpoint.confirmed { endpoint.invitation = nil }
        endpoint.lastResolvedRoute = route
        endpoint.lastSeenAt = Date()

        // Only after handshake succeeds: clear any prior desktop state and commit the new pairing.
        disconnectLocally()
        committed = true
        sessionDelegate.setExpectedSPKIPin(endpoint.spkiPin)
        pairedMac = endpoint
        activeRoute = route
        CloakCompanionKeychain.savePairedEndpointAsync(endpoint)
    }

    func confirmDeviceStatus() async throws {
        let epoch = pairingEpoch
        guard var mac = pairedMac else { throw CloakCompanionTransportError.notPaired }
        var (status, data, _, route, authenticatedTransport) = try await performRequest(mac: mac, method: "GET", path: "device")
        guard pairingEpoch == epoch, pairedMac?.id == mac.id else { throw CancellationError() }
        if status == 401, let invite = mac.invitation {
            let publicKey = try CloakCompanionKeychain.approvalSigningPublicKeyBase64()
            let body = try RegentsJSON.encode(PairRegistrationPayload(
                name: UIDevice.current.name,
                token: mac.token,
                publicKey: publicKey,
                deviceKind: "phone"
            ))
            let (reg, regData, _, _, _) = try await performRequest(mac: mac, method: "POST", path: "pair", body: body, authorizationOverride: invite)
            guard pairingEpoch == epoch, pairedMac?.id == mac.id else { throw CancellationError() }
            guard reg == 200 || reg == 202 else {
                let bodyText = String(data: regData, encoding: .utf8)?.lowercased() ?? ""
                if reg == 401 && (bodyText.contains("invitation") || bodyText.contains("expired") || bodyText.contains("unavailable")) {
                    throw CloakCompanionTransportError.expired("This 5-minute pairing QR code has expired. Generate a fresh QR code in Cloak Desktop.")
                }
                throw CloakCompanionTransportError.unauthorized
            }
            (status, data, _, route, authenticatedTransport) = try await performRequest(mac: mac, method: "GET", path: "device")
            guard pairingEpoch == epoch, pairedMac?.id == mac.id else { throw CancellationError() }
        }
        guard status == 200 || status == 202 else {
            if status == 401 {
                if authenticatedTransport { disconnectLocally(ifEpoch: epoch) }
                throw CloakCompanionTransportError.unauthorized
            }
            throw CloakCompanionTransportError.serverError(status, nil)
        }
        if let decoded = try? RegentsJSON.decode(DevicePayload.self, from: data) {
            mac.deviceName = decoded.name
            if let p = CloakDesktopPlatform.parse(decoded.platform) { mac.platform = p }
            if let caps = decoded.capabilities, !caps.isEmpty { mac.capabilities = caps }
        }
        mac.confirmed = (status == 200); if mac.confirmed { mac.invitation = nil }
        mac.lastResolvedRoute = route; mac.lastSeenAt = Date()
        guard pairingEpoch == epoch, pairedMac?.id == mac.id else { return }
        pairedMac = mac; activeRoute = route; CloakCompanionKeychain.savePairedEndpointAsync(mac)
    }

    func disconnect() async throws {
        let epoch = pairingEpoch
        guard let mac = pairedMac else { return }
        let (status, _, _, _, _) = try await performRequest(mac: mac, method: "DELETE", path: "device", timeoutOverride: 4.0)
        guard pairingEpoch == epoch, pairedMac?.id == mac.id else { return }
        guard status == 204 || status == 200 || status == 401 else { throw CloakCompanionTransportError.serverError(status, "Reconnect to revoke this pairing in Cloak.") }
        disconnectLocally(ifEpoch: epoch)
    }

    func forceDisconnectLocally() {
        disconnectLocally()
    }

    func disconnectLocally(ifEpoch expectedEpoch: UInt64? = nil) {
        if let expectedEpoch, pairingEpoch != expectedEpoch { return }
        pairingEpoch &+= 1
        controlGeneration &+= 1
        approvalsGeneration &+= 1
        walletsGeneration &+= 1
        modelsGeneration &+= 1
        aztecGeneration &+= 1
        let tailscaleTasks = activeTailscaleStreamTasks.values
        activeTailscaleStreamTasks.removeAll()
        for task in tailscaleTasks { task.cancel() }
        let store = snapshotStore
        Task.detached(priority: .utility) { store.clear() }
        lastCompanionRefreshAt = .distantPast
        sessionDelegate.setExpectedSPKIPin(nil)
        lastWalletsSummaryWasAuthenticatedTLS = false
        CloakCompanionKeychain.deletePairedEndpointAsync()
        pairedMac = nil
        walletsSummary = nil
        controlStatus = nil
        darkbloomTelemetryHistory = []
        pendingApprovals = []
        remoteModels = []
        agentHomeSnapshot = nil
        desktopAllowances = nil
        aztecHandoffs = []
        aztecHandoffSnapshot = nil
        isLoadingAztecHandoffs = false
        lastLockdownDeliveryState = nil
        lastLockdownNotice = nil
        activeRoute = .offline
        lastError = nil
        onDisconnected?()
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
        let epoch = pairingEpoch
        lastCompanionRefreshAt = now
        isRefreshing = true; defer { isRefreshing = false }; lastError = nil
        async let s: CloakLocalWalletsSummary? = try? await fetchWalletsSummary()
        async let a: [CloakRemoteApprovalRequest]? = try? await fetchPendingApprovals()
        async let c: CloakRemoteControlStatus? = try? await fetchControlStatus()
        async let m: [CloakMeshModel]? = try? await fetchRemoteModels()
        let (summary, _, control, models) = await (s, a, c, m)
        guard pairingEpoch == epoch, isPairedAndConfirmed else { return }
        if supportsAgentHome {
            _ = try? await fetchAgentHomeStatus()
        }
        if summary != nil || control != nil || models != nil { persistCompanionSnapshot() }
    }

    func fetchRemoteModels() async throws -> [CloakMeshModel] {
        let epoch = pairingEpoch
        let gen = modelsGeneration
        isLoadingRemoteModels = true; defer { isLoadingRemoteModels = false }
        let res: CloakMeshModelsResponse = try await requestJSON(
            method: "GET",
            path: "models",
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to list remote models."
        )
        try res.validateRedaction()
        let sorted = CloakMeshModel.sortedCatalog(res.models)
        if pairingEpoch == epoch && modelsGeneration == gen {
            remoteModels = sorted
        }
        return sorted
    }

    func fetchControlStatus() async throws -> CloakRemoteControlStatus {
        let epoch = pairingEpoch
        let gen = controlGeneration
        let st: CloakRemoteControlStatus = try await requestJSON(method: "GET", path: "control/status", verifySignature: true)
        try st.validateRedaction()
        applyControlStatus(st, epoch: epoch, generation: gen)
        return st
    }

    func setAppsPaused(_ paused: Bool) async throws -> CloakRemoteControlStatus {
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        let st: CloakRemoteControlStatus = try await requestJSON(method: "POST", path: "control/apps", body: CloakControlAppsRequest(paused: paused), verifySignature: true)
        try st.validateRedaction()
        applyControlStatus(st, epoch: epoch, generation: gen)
        return st
    }

    func setEarnServing(provider: String, start: Bool) async throws -> CloakRemoteControlStatus {
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        let st: CloakRemoteControlStatus = try await requestJSON(method: "POST", path: "control/earn", body: CloakControlEarnRequest(provider: provider, action: start ? "start" : "stop"), verifySignature: true)
        try st.validateRedaction()
        applyControlStatus(st, epoch: epoch, generation: gen)
        return st
    }

    func setTaskmarketWorker(action: String? = nil, autoAccept: Bool? = nil) async throws -> CloakRemoteControlStatus {
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        let st: CloakRemoteControlStatus = try await requestJSON(
            method: "POST",
            path: "control/taskmarket",
            body: CloakControlTaskmarketRequest(action: action, autoAccept: autoAccept),
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to control Taskmarket remotely."
        )
        try st.validateRedaction()
        applyControlStatus(st, epoch: epoch, generation: gen)
        return st
    }

    func performTaskmarketTaskAction(taskID: String, action: String) async throws -> CloakRemoteControlStatus {
        let trimmedID = taskID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              trimmedID != ".",
              trimmedID != "..",
              !trimmedID.contains("/"),
              !trimmedID.contains("?"),
              !trimmedID.contains("#")
        else {
            throw CloakCompanionTransportError.notFound("Invalid Taskmarket job identifier.")
        }
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        let st: CloakRemoteControlStatus = try await requestJSON(
            method: "POST",
            path: "control/taskmarket/tasks/\(trimmedID)/action",
            body: CloakControlTaskmarketTaskActionRequest(action: action),
            verifySignature: true,
            notFoundMessage: "This Taskmarket job is no longer available on Cloak Desktop."
        )
        try st.validateRedaction()
        applyControlStatus(st, epoch: epoch, generation: gen)
        return st
    }

    func fetchTaskmarketTasks(limit: Int = 25, cursor: String? = nil) async throws -> CloakTaskmarketTasksPage {
        var queryItems = [URLQueryItem(name: "limit", value: String(max(1, min(100, limit))))]
        if let cursor, !cursor.isEmpty {
            queryItems.append(URLQueryItem(name: "cursor", value: cursor))
        }
        let page: CloakTaskmarketTasksPage = try await requestJSON(
            method: "GET",
            path: "control/taskmarket/tasks",
            queryItems: queryItems,
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to browse Taskmarket history."
        )
        try page.validateRedaction()
        return page
    }

    private(set) var lastLockdownDeliveryState: CloakRemoteCommandDeliveryState?
    private(set) var lastLockdownNotice: String?

    func lockDesktopToLocalOnly() async throws -> CloakRemoteControlStatus {
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        lastLockdownDeliveryState = .sent
        lastLockdownNotice = "Sending Local-only lockdown request to paired desktop…"
        do {
            let st: CloakRemoteControlStatus = try await requestJSON(method: "POST", path: "control/security-profile", body: CloakControlSecurityProfileRequest(securityProfile: CloakSecurityProfile.localOnly.rawValue), verifySignature: true)
            try st.validateRedaction()
            applyControlStatus(st, epoch: epoch, generation: gen)
            lastLockdownDeliveryState = .executed
            lastLockdownNotice = "Desktop locked to Local Only (companion listener paused while Local Only is active)."
            return st
        } catch {
            lastLockdownDeliveryState = .unreachablePendingConnectivity
            lastLockdownNotice = "Lockdown not confirmed — desktop is unreachable or asleep. Immediate execution cannot be guaranteed until connectivity returns."
            throw error
        }
    }

    func triggerStrictOfflineSession() async throws -> CloakRemoteControlStatus {
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        lastLockdownDeliveryState = .sent
        lastLockdownNotice = "Sending one-way Strict Offline Session request to paired desktop…"
        do {
            let st: CloakRemoteControlStatus = try await requestJSON(
                method: "POST",
                path: "control/strict-offline",
                body: EmptyBody(),
                verifySignature: true,
                notFoundMessage: "Update Cloak Desktop to trigger Strict Offline Session remotely."
            )
            try st.validateRedaction()
            applyControlStatus(st, epoch: epoch, generation: gen)
            lastLockdownDeliveryState = .executed
            lastLockdownNotice = "Desktop confirmed Strict Offline Session. Re-enable physically on your Mac."
            return st
        } catch {
            lastLockdownDeliveryState = .unreachablePendingConnectivity
            lastLockdownNotice = "Strict Offline Session not confirmed — desktop is unreachable or asleep."
            throw error
        }
    }

    func rotatePolicyEpoch() async throws -> CloakRemoteControlStatus {
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        let st: CloakRemoteControlStatus = try await requestJSON(
            method: "POST",
            path: "control/policy-epoch/rotate",
            body: EmptyBody(),
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to rotate PolicyEpoch remotely."
        )
        try st.validateRedaction()
        applyControlStatus(st, epoch: epoch, generation: gen)
        return st
    }

    func preemptMemoryForChat(modelID: String? = nil) async throws -> CloakRemoteControlStatus {
        struct PreemptBody: Encodable { let modelId: String? }
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        let st: CloakRemoteControlStatus = try await requestJSON(
            method: "POST",
            path: "control/memory/preempt",
            body: PreemptBody(modelId: modelID),
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to preempt serving memory remotely."
        )
        try st.validateRedaction()
        applyControlStatus(st, epoch: epoch, generation: gen)
        return st
    }

    func fetchAgentHomeStatus() async throws -> CloakAgentHomeSnapshot {
        let epoch = pairingEpoch
        isLoadingAgentHome = true; defer { isLoadingAgentHome = false }
        let snap: CloakAgentHomeSnapshot = try await requestJSON(
            method: "GET",
            path: "agent-home/status",
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to inspect Personal Agent Home."
        )
        try snap.validateRedaction()
        if pairingEpoch == epoch {
            agentHomeSnapshot = snap
        }
        return snap
    }

    func captureIntoContextPack(packID: String, title: String, content: String, source: String = "iphone") async throws -> CloakAgentHomeCaptureResponse {
        let trimmedPackID = packID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPackID.isEmpty,
              trimmedPackID != ".",
              trimmedPackID != "..",
              !trimmedPackID.contains("/"),
              !trimmedPackID.contains("?"),
              !trimmedPackID.contains("#")
        else {
            throw CloakCompanionTransportError.notFound("Invalid Project Context Pack identifier.")
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanContent.isEmpty else {
            throw CloakCompanionTransportError.forbidden("Enter both a title and note before capturing to desktop.")
        }
        if let leak = SecretTripwire.scan(cleanTitle).first ?? SecretTripwire.scan(cleanContent).first {
            throw CloakCompanionTransportError.forbidden("Blocked capture: detected sensitive \(leak.kind). Remove secrets before sending.")
        }
        let res: CloakAgentHomeCaptureResponse = try await requestJSON(
            method: "POST",
            path: "agent-home/packs/\(trimmedPackID)/capture",
            body: CloakAgentHomeCaptureRequest(title: String(cleanTitle.prefix(120)), content: String(cleanContent.prefix(4_000)), source: source),
            verifySignature: true,
            notFoundMessage: "This Project Context Pack is no longer available on Cloak Desktop."
        )
        _ = try? await fetchAgentHomeStatus()
        return res
    }

    func discoverOpenFaceModels(query: String = "", verifiedOnly: Bool = true, limit: Int = 20) async throws -> OpenFaceDiscoverResponse {
        guard allowedConnectionsProvider() != .localOnly else {
            throw CloakCompanionTransportError.forbidden("OpenFace discovery is blocked while iPhone is in Local-Only mode.")
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "source", value: "openface"),
            URLQueryItem(name: "verified_only", value: verifiedOnly ? "true" : "false"),
            URLQueryItem(name: "limit", value: String(max(1, min(40, limit)))),
        ]
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            items.append(URLQueryItem(name: "q", value: String(trimmedQuery.prefix(120))))
        }
        let res: OpenFaceDiscoverResponse = try await requestJSON(
            method: "GET",
            path: "models/discover",
            queryItems: items,
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to browse OpenFace models from iPhone.",
            timeoutOverride: 20.0
        )
        try res.validateRedaction()
        return res
    }

    func stageOpenFaceModel(_ request: OpenFaceStageRequest) async throws -> OpenFaceStageResponse {
        guard allowedConnectionsProvider() != .localOnly else {
            throw CloakCompanionTransportError.forbidden("Staging OpenFace models is blocked while iPhone is in Local-Only mode.")
        }
        return try await requestJSON(
            method: "POST",
            path: "models/openface/stage",
            body: request,
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to stage OpenFace models remotely.",
            timeoutOverride: 20.0
        )
    }

    func fetchDesktopAllowances() async throws -> CloakDesktopAllowancesResponse {
        guard CloakDesktopAllowancePolicy.isAllowanceScanAllowed(policy: allowedConnectionsProvider()) else {
            throw CloakCompanionTransportError.forbidden(CloakDesktopAllowancePolicy.localOnlyBlockedMessage)
        }
        let epoch = pairingEpoch
        isLoadingAllowances = true; defer { isLoadingAllowances = false }
        let res: CloakDesktopAllowancesResponse = try await requestJSON(
            method: "GET",
            path: "wallets/allowances",
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to inspect Tor-routed token allowances.",
            timeoutOverride: 15.0
        )
        try res.validateRedaction()
        if pairingEpoch == epoch {
            desktopAllowances = res
        }
        return res
    }

    func fetchAztecHandoffs() async throws -> CloakAztecHandoffListResponse {
        guard CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: allowedConnectionsProvider()) else {
            throw CloakCompanionTransportError.forbidden(CloakAztecHandoffPolicy.localOnlyBlockedMessage)
        }
        let epoch = pairingEpoch
        aztecGeneration &+= 1
        let gen = aztecGeneration
        isLoadingAztecHandoffs = true
        defer { if aztecGeneration == gen { isLoadingAztecHandoffs = false } }
        let res: CloakAztecHandoffListResponse = try await requestJSON(
            method: "GET",
            path: "wallets/aztec/handoffs",
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to enable Aztec & Revolut zkTLS handoffs.",
            timeoutOverride: 15.0
        )
        try res.validateRedaction()
        if pairingEpoch == epoch && aztecGeneration == gen {
            aztecHandoffSnapshot = res
            aztecHandoffs = res.handoffs
        }
        return res
    }

    func createAztecHandoff(_ request: CloakAztecCreateHandoffRequest) async throws -> CloakAztecHandoffSession {
        guard CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: allowedConnectionsProvider()) else {
            throw CloakCompanionTransportError.forbidden(CloakAztecHandoffPolicy.localOnlyBlockedMessage)
        }
        let epoch = pairingEpoch
        aztecGeneration &+= 1
        let gen = aztecGeneration
        let session: CloakAztecHandoffSession = try await requestJSON(
            method: "POST",
            path: "wallets/aztec/handoffs",
            body: request,
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to enable Aztec & Revolut zkTLS handoffs.",
            timeoutOverride: 20.0
        )
        try session.validateRedaction()
        if pairingEpoch == epoch && aztecGeneration == gen {
            upsertAztecHandoff(session)
        }
        return session
    }

    func fetchAztecHandoff(sessionId: String) async throws -> CloakAztecHandoffSession {
        guard CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: allowedConnectionsProvider()) else {
            throw CloakCompanionTransportError.forbidden(CloakAztecHandoffPolicy.localOnlyBlockedMessage)
        }
        let safeID = try validatedAztecSessionPathSegment(sessionId)
        let epoch = pairingEpoch
        let gen = aztecGeneration
        let session: CloakAztecHandoffSession = try await requestJSON(
            method: "GET",
            path: "wallets/aztec/handoffs/\(safeID)",
            verifySignature: true,
            notFoundMessage: "This Aztec handoff session was not found on your paired Cloak Desktop.",
            timeoutOverride: 15.0
        )
        try session.validateRedaction()
        if pairingEpoch == epoch && aztecGeneration == gen {
            upsertAztecHandoff(session)
        }
        return session
    }

    func submitAztecProof(_ request: CloakAztecSubmitProofRequest) async throws -> CloakAztecHandoffSession {
        guard CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: allowedConnectionsProvider()) else {
            throw CloakCompanionTransportError.forbidden(CloakAztecHandoffPolicy.localOnlyBlockedMessage)
        }
        let safeID = try validatedAztecSessionPathSegment(request.sessionId)
        let encodedSize = (try? RegentsJSON.encode(request))?.count ?? 0
        guard encodedSize > 0, encodedSize <= CloakAztecProtocol.maxProofPayloadBytes else {
            throw CloakCompanionTransportError.forbidden("Proof submission exceeds the 256 KB safety limit.")
        }
        let epoch = pairingEpoch
        aztecGeneration &+= 1
        let gen = aztecGeneration
        let updated: CloakAztecHandoffSession = try await requestJSON(
            method: "POST",
            path: "wallets/aztec/handoffs/\(safeID)/proof",
            body: request,
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to verify Aztec zkTLS proofs remotely.",
            timeoutOverride: 25.0
        )
        try updated.validateRedaction()
        if pairingEpoch == epoch && aztecGeneration == gen {
            upsertAztecHandoff(updated)
        }
        return updated
    }

    private func validatedAztecSessionPathSegment(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (6...128).contains(trimmed.utf8.count),
              trimmed != ".", trimmed != "..",
              trimmed.utf8.allSatisfy({
                  (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F
              }) else {
            throw CloakCompanionTransportError.notFound("Invalid Aztec handoff session identifier.")
        }
        return trimmed
    }

    private func upsertAztecHandoff(_ session: CloakAztecHandoffSession) {
        if let idx = aztecHandoffs.firstIndex(where: { $0.sessionId == session.sessionId }) {
            if session.revision >= aztecHandoffs[idx].revision {
                aztecHandoffs[idx] = session
            }
        } else {
            aztecHandoffs.insert(session, at: 0)
        }
    }

    func stagePOIDHProof(
        _ request: CloakPOIDHStageProofRequest,
        preflight: CloakPOIDHPreflightReport
    ) async throws -> CloakPOIDHStageProofResponse {
        guard CloakPOIDHStagePolicy.isDesktopStagingAllowed(policy: allowedConnectionsProvider()) else {
            throw CloakCompanionTransportError.forbidden(CloakPOIDHStagePolicy.localOnlyBlockedMessage)
        }
        try request.validate(preflight: preflight)
        return try await requestJSON(
            method: "POST",
            path: "work/poidh/stage-proof",
            body: request,
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to stage POIDH drafts remotely.",
            timeoutOverride: 25.0
        )
    }

    func stopActiveEngine(engineID: String) async throws -> CloakRemoteControlStatus {
        let trimmed = engineID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..",
              !trimmed.contains("/"), !trimmed.contains("?"), !trimmed.contains("#")
        else {
            throw CloakCompanionTransportError.notFound("Invalid desktop engine identifier.")
        }
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        let st: CloakRemoteControlStatus = try await requestJSON(
            method: "POST",
            path: "control/engines/\(trimmed)/stop",
            body: EmptyBody(),
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to stop active work engines remotely."
        )
        try st.validateRedaction()
        applyControlStatus(st, epoch: epoch, generation: gen)
        return st
    }

    func revokeAllBrokerLeases() async throws -> CloakRemoteControlStatus {
        let epoch = pairingEpoch
        controlGeneration &+= 1
        let gen = controlGeneration
        let st: CloakRemoteControlStatus = try await requestJSON(
            method: "POST",
            path: "control/broker/revoke-all",
            body: EmptyBody(),
            verifySignature: true,
            notFoundMessage: "Update Cloak Desktop to revoke active Secrets & SSH leases remotely."
        )
        try st.validateRedaction()
        applyControlStatus(st, epoch: epoch, generation: gen)
        return st
    }

    func requestLANEmbeddings(texts: [String]) async throws -> CloakLANEmbeddingsResponse {
        let clean = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !clean.isEmpty else {
            return CloakLANEmbeddingsResponse(data: [], model: nil)
        }
        return try await requestJSON(
            method: "POST",
            path: "embeddings",
            body: CloakLANEmbeddingsRequest(input: clean),
            notFoundMessage: "Paired Cloak Desktop does not expose LAN embeddings.",
            timeoutOverride: 20.0
        )
    }

    func requestSystemOneDecision(prompt: String) async throws -> CloakSystemOneDecisionResponse {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return CloakSystemOneDecisionResponse() }
        return try await requestJSON(
            method: "POST",
            path: "systemone",
            body: CloakSystemOneDecisionRequest(prompt: String(trimmed.prefix(2_000))),
            notFoundMessage: "Paired Cloak Desktop does not expose System One routing.",
            timeoutOverride: 10.0
        )
    }

    private func applyControlStatus(_ status: CloakRemoteControlStatus, epoch: UInt64, generation: UInt64) {
        guard pairingEpoch == epoch, generation >= controlGeneration else { return }
        controlStatus = status
        recordDarkbloomTelemetrySample(from: status)
        if var mac = pairedMac {
            var changed = false
            if mac.platform != status.platform {
                mac.platform = status.platform
                changed = true
            }
            if !status.capabilities.isEmpty && mac.capabilities != status.capabilities {
                mac.capabilities = status.capabilities
                changed = true
            }
            if changed {
                pairedMac = mac
                CloakCompanionKeychain.savePairedEndpointAsync(mac)
            }
        }
    }

    private func recordDarkbloomTelemetrySample(from status: CloakRemoteControlStatus) {
        let provider = status.earn.providers.first { $0.id.lowercased() == "darkbloom" }
        let monitor = status.darkbloom
        guard provider != nil || monitor != nil else { return }
        let sample = DarkbloomTelemetrySample(
            timestamp: monitor?.parsedLastHeartbeatAt ?? status.parsedUpdatedAt ?? Date(),
            tokensPerSecond: monitor?.tokensPerSecond,
            memoryUsedGB: monitor?.resolvedMemoryUsedGB,
            requestsServed: monitor?.requestsServed ?? provider?.requestsServed ?? 0,
            activeRequests: monitor?.activeRequests ?? 0,
            isServing: provider?.isServing ?? (monitor?.state.lowercased() == "running")
        )
        darkbloomTelemetryHistory.append(sample)
        if darkbloomTelemetryHistory.count > 24 {
            darkbloomTelemetryHistory.removeFirst(darkbloomTelemetryHistory.count - 24)
        }
    }

    func fetchWalletsSummary() async throws -> CloakLocalWalletsSummary {
        let epoch = pairingEpoch
        let gen = walletsGeneration
        let (data, authenticatedTransport) = try await requestRawWithAuth(method: "GET", path: "wallets/summary", verifySignature: true)
        let s = try RegentsJSON.decode(CloakLocalWalletsSummary.self, from: data)
        try s.validateRedaction()
        if pairingEpoch == epoch && walletsGeneration == gen {
            walletsSummary = s
            lastWalletsSummaryWasAuthenticatedTLS = authenticatedTransport
        }
        return s
    }

    /// Direct authenticated pull for a single bound proposal after a minimal-info push wakeup.
    func fetchApproval(id: UUID) async throws -> CloakRemoteApprovalRequest {
        let req: CloakRemoteApprovalRequest = try await requestJSON(
            method: "GET",
            path: "approvals/\(id.uuidString.lowercased())",
            verifySignature: true
        )
        if req.kind.isAztecZkTlsAction,
           !CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: allowedConnectionsProvider()) {
            throw CloakCompanionTransportError.forbidden(CloakAztecHandoffPolicy.localOnlyBlockedMessage)
        }
        return req
    }

    /// Pulls a bound Aztec/zkTLS approval only when outbound desktop handoffs are allowed (blocks before network under `.localOnly`).
    func fetchAztecApproval(id: UUID) async throws -> CloakRemoteApprovalRequest {
        guard CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: allowedConnectionsProvider()) else {
            throw CloakCompanionTransportError.forbidden(CloakAztecHandoffPolicy.localOnlyBlockedMessage)
        }
        return try await fetchApproval(id: id)
    }

    func fetchPendingApprovals() async throws -> [CloakRemoteApprovalRequest] {
        let epoch = pairingEpoch
        let gen = approvalsGeneration
        let res: CloakPendingApprovalsResponse = try await requestJSON(method: "GET", path: "approvals/pending", verifySignatureIfPresent: true)
        let allowAztec = CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: allowedConnectionsProvider())
        let active = res.approvals.filter { req in
            req.status == .pending && !req.isExpired() && (allowAztec || !req.kind.isAztecZkTlsAction)
        }
        if pairingEpoch == epoch && approvalsGeneration == gen {
            pendingApprovals = active
        }
        return active
    }

    func submitApprovalDecision(
        id: UUID,
        decision: CloakRemoteApprovalDecisionRequest,
        kind: CloakRemoteApprovalKind? = nil
    ) async throws -> CloakRemoteApprovalDecisionResponse {
        let isAztec = kind?.isAztecZkTlsAction == true
            || pendingApprovals.first(where: { $0.id == id })?.kind.isAztecZkTlsAction == true
        if isAztec, !CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: allowedConnectionsProvider()) {
            throw CloakCompanionTransportError.forbidden(CloakAztecHandoffPolicy.localOnlyBlockedMessage)
        }
        let epoch = pairingEpoch
        approvalsGeneration &+= 1
        let res: CloakRemoteApprovalDecisionResponse = try await requestJSON(method: "POST", path: "approvals/\(id.uuidString)/decision", body: decision)
        if pairingEpoch == epoch {
            pendingApprovals.removeAll { $0.id == id }
        }
        return res
    }

    func fetchGuardianBundle() async throws -> CloakVaultGuardianBundle {
        let b: CloakVaultGuardianBundle = try await requestJSON(method: "GET", path: "vault/guardian-bundle", verifySignature: true, notFoundMessage: "Stage a .cloakvault recovery shard in Cloak Desktop first.")
        try b.verifyIntegrity(); return b
    }
    func sendChatTurn(_ request: CloakChatTurnRequest) async throws -> CloakChatTurnResponse {
        try await requestJSON(method: "POST", path: "chat/turn", body: request, timeoutOverride: 80.0)
    }
    func fetchIncomingTransfers() async throws -> [CloakTranscript] {
        let batch: [CloakTranscript] = try await requestJSON(method: "GET", path: "transfers")
        var valid: [CloakTranscript] = []
        for item in batch {
            do {
                try item.validate()
                valid.append(item)
            } catch {
                Self.logger.warning("Skipped invalid incoming Cloak transcript \(item.id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return valid
    }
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
            let streamID = UUID()
            let task = Task { @MainActor [weak self] in
                guard let self else { continuation.finish(throwing: CloakCompanionTransportError.notPaired); return }
                let epoch = self.pairingEpoch
                guard let mac = self.pairedMac, mac.confirmed else {
                    continuation.finish(throwing: CloakCompanionTransportError.notPaired); return
                }
                let initialPosture = self.networkPostureProvider()
                let initialAllowLAN = initialPosture.isWiFi || (!initialPosture.isExpensive && initialPosture.isOnline)
                let initialAllowTailscale = initialPosture.isOnline && self.allowedConnectionsProvider() != .localOnly
                let candidates = mac.resolvedCandidates(discoveredMacs: [], preferLAN: true, allowTailscale: initialAllowTailscale)
                    .filter { candidate in
                        switch candidate.route {
                        case .lan: initialAllowLAN
                        case .tailscale: initialAllowTailscale
                        case .offline: false
                        }
                    }
                guard !candidates.isEmpty else {
                    if self.pairingEpoch == epoch { self.activeRoute = .offline }
                    continuation.finish(throwing: CloakCompanionTransportError.unreachable(mac.deviceName))
                    return
                }
                let session = self.session
                let hasSPKIPin = mac.spkiPin != nil
                for (index, candidate) in candidates.enumerated() {
                    let hasFallback = index + 1 < candidates.count
                    let isAuthenticatedCandidate = candidate.origin.scheme?.lowercased() == "https"
                        && (candidate.route == .tailscale || hasSPKIPin)
                    // Re-check live network posture & Allowed Connections before every candidate attempt.
                    let currentPosture = self.networkPostureProvider()
                    let currentPolicy = self.allowedConnectionsProvider()
                    if candidate.route == .tailscale && (!currentPosture.isOnline || currentPolicy == .localOnly) { continue }
                    if candidate.route == .lan && !(currentPosture.isWiFi || (!currentPosture.isExpensive && currentPosture.isOnline)) { continue }
                    guard self.pairingEpoch == epoch else {
                        continuation.finish(throwing: CloakCompanionTransportError.notPaired)
                        return
                    }
                    let receivedFlag = OSAllocatedUnfairLock(initialState: false)
                    let streamTimeout: TimeInterval = (candidate.route == .lan && hasFallback) ? 12 : 120
                    let candidateTask = Task {
                        try await Self.runMeshStreamCandidate(
                            origin: candidate.origin,
                            bearerToken: mac.token,
                            request: request,
                            session: session,
                            timeoutInterval: streamTimeout
                        ) { event in
                            receivedFlag.withLock { $0 = true }
                            continuation.yield(event)
                        }
                    }
                    if candidate.route == .tailscale {
                        self.activeTailscaleStreamTasks[streamID] = Task { _ = try? await candidateTask.value }
                    }
                    defer {
                        self.activeTailscaleStreamTasks.removeValue(forKey: streamID)
                    }
                    do {
                        try await withTaskCancellationHandler {
                            try await candidateTask.value
                        } onCancel: {
                            candidateTask.cancel()
                        }
                        if self.pairingEpoch == epoch { self.recordActiveRoute(candidate.route) }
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
                            if isAuthenticatedCandidate {
                                self.disconnectLocally(ifEpoch: epoch)
                                continuation.finish(throwing: CloakCompanionTransportError.unauthorized)
                                return
                            }
                            if !hasFallback {
                                continuation.finish(throwing: CloakCompanionTransportError.unauthorized)
                                return
                            }
                            Self.logger.warning("Ignoring unauthenticated LAN 401; falling back to next Cloak route")
                        case .forbidden(let msg):
                            continuation.finish(throwing: CloakCompanionTransportError.forbidden(msg))
                            return
                        case .notFound(let msg):
                            continuation.finish(throwing: CloakCompanionTransportError.notFound(msg))
                            return
                        case .serverError(let code, let detail):
                            continuation.finish(throwing: CloakCompanionTransportError.serverError(code, detail))
                            return
                        }
                    } catch {
                        let hadEvents = receivedFlag.withLock { $0 }
                        if hadEvents {
                            continuation.finish(throwing: error)
                            return
                        }
                        Self.logger.info("Cloak SSE candidate \(candidate.route.rawValue, privacy: .public) failed for /chat/stream")
                    }
                }
                if self.pairingEpoch == epoch { self.activeRoute = .offline }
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
        timeoutInterval: TimeInterval = 120,
        onEvent: @escaping @Sendable (CloakStreamEvent) -> Void
    ) async throws {
        try await CloakMeshStreamClient.streamFromOrigin(
            origin: origin,
            bearerToken: bearerToken,
            request: request,
            session: session,
            timeoutInterval: timeoutInterval,
            onEvent: onEvent
        )
    }

    // MARK: - Generic JSON & LAN-First / Tailscale-Fallback Execution

    private func requestJSON<Body: Encodable, Response: Decodable>(
        method: String, path: String, queryItems: [URLQueryItem] = [], body: Body? = EmptyBody?.none, deviceID: UUID? = nil,
        verifySignature: Bool = false, verifySignatureIfPresent: Bool = false, notFoundMessage: String? = nil,
        expectedStatuses: ClosedRange<Int> = 200...299, timeoutOverride: TimeInterval? = nil
    ) async throws -> Response {
        let data = try await requestRaw(method: method, path: path, queryItems: queryItems, body: try body.map { try RegentsJSON.encode($0) }, deviceID: deviceID,
                                        verifySignature: verifySignature, verifySignatureIfPresent: verifySignatureIfPresent,
                                        expectedStatuses: expectedStatuses, notFoundMessage: notFoundMessage,
                                        timeoutOverride: timeoutOverride)
        return try RegentsJSON.decode(Response.self, from: data)
    }

    private func requestRaw(
        method: String, path: String, queryItems: [URLQueryItem] = [], body: Data? = nil, deviceID: UUID? = nil,
        verifySignature: Bool = false, verifySignatureIfPresent: Bool = false,
        expectedStatuses: ClosedRange<Int> = 200...299, notFoundMessage: String? = nil, allow404: Bool = false,
        responseLimit: Int? = nil, timeoutOverride: TimeInterval? = nil
    ) async throws -> Data {
        try await requestRawWithAuth(
            method: method, path: path, queryItems: queryItems, body: body, deviceID: deviceID,
            verifySignature: verifySignature, verifySignatureIfPresent: verifySignatureIfPresent,
            expectedStatuses: expectedStatuses, notFoundMessage: notFoundMessage, allow404: allow404,
            responseLimit: responseLimit, timeoutOverride: timeoutOverride
        ).data
    }

    private func requestRawWithAuth(
        method: String, path: String, queryItems: [URLQueryItem] = [], body: Data? = nil, deviceID: UUID? = nil,
        verifySignature: Bool = false, verifySignatureIfPresent: Bool = false,
        expectedStatuses: ClosedRange<Int> = 200...299, notFoundMessage: String? = nil, allow404: Bool = false,
        responseLimit: Int? = nil, timeoutOverride: TimeInterval? = nil
    ) async throws -> (data: Data, authenticatedTransport: Bool) {
        try Task.checkCancellation()
        let epoch = pairingEpoch
        guard let mac = pairedMac, mac.confirmed, deviceID == nil || mac.id == deviceID else { throw CloakCompanionTransportError.notPaired }
        let (status, data, response, route, authenticatedTransport) = try await performRequest(mac: mac, method: method, path: path, queryItems: queryItems, body: body, responseLimit: responseLimit, timeoutOverride: timeoutOverride)
        try Task.checkCancellation()
        if allow404 && status == 404 { if pairingEpoch == epoch { recordActiveRoute(route) }; return (data, authenticatedTransport) }
        try validateHTTPStatus(status, data: data, expectedStatuses: expectedStatuses, notFoundMessage: notFoundMessage, epoch: epoch, authenticatedTransport: authenticatedTransport)
        let sigHeader = response.value(forHTTPHeaderField: CloakCompanionProtocol.signatureHeaderName)
        let shouldVerify = verifySignature || (verifySignatureIfPresent && sigHeader != nil)
        if shouldVerify, !CloakCompanionSignatureVerifier.verify(headerValue: sigHeader, body: data, bearerToken: mac.token) {
            throw CloakCompanionTransportError.invalidSignature
        }
        if pairingEpoch == epoch { recordActiveRoute(route) }
        return (data, authenticatedTransport)
    }

    private func performRequest(mac: CloakPairedMacEndpoint, method: String, path: String, queryItems: [URLQueryItem] = [], body: Data? = nil,
                                authorizationOverride: String? = nil, responseLimit: Int? = nil,
                                timeoutOverride: TimeInterval? = nil) async throws -> (Int, Data, HTTPURLResponse, CloakTransportRoute, Bool) {
        let initialPosture = networkPostureProvider()
        let initialAllowLAN = initialPosture.isWiFi || (!initialPosture.isExpensive && initialPosture.isOnline)
        let initialAllowTailscale = initialPosture.isOnline && allowedConnectionsProvider() != .localOnly
        let candidates = mac.resolvedCandidates(discoveredMacs: [], preferLAN: true, allowTailscale: initialAllowTailscale)
            .filter { candidate in
                switch candidate.route {
                case .lan: initialAllowLAN
                case .tailscale: initialAllowTailscale
                case .offline: false
                }
            }
        guard !candidates.isEmpty else {
            if pairedMac?.id == mac.id { activeRoute = .offline }
            throw CloakCompanionTransportError.unreachable(mac.deviceName)
        }
        let hasSPKIPin = mac.spkiPin != nil
        var unauthenticated401Fallback: (Int, Data, HTTPURLResponse, CloakTransportRoute, Bool)?
        for candidate in candidates {
            // Re-check live network posture & Allowed Connections before every candidate attempt.
            let posture = networkPostureProvider()
            let policy = allowedConnectionsProvider()
            if candidate.route == .tailscale && (!posture.isOnline || policy == .localOnly) { continue }
            if candidate.route == .lan && !(posture.isWiFi || (!posture.isExpensive && posture.isOnline)) { continue }
            let authenticatedCandidate = candidate.origin.scheme?.lowercased() == "https"
                && (candidate.route == .tailscale || hasSPKIPin)
            var requestURL = candidate.origin.appendingPathComponent("v1").appendingPathComponent(path)
            if !queryItems.isEmpty, var components = URLComponents(url: requestURL, resolvingAgainstBaseURL: true) {
                components.queryItems = queryItems
                if let built = components.url { requestURL = built }
            }
            var req = URLRequest(url: requestURL)
            req.httpMethod = method; req.httpBody = body
            req.timeoutInterval = timeoutOverride ?? (candidate.route == .lan ? 3.5 : (posture.isConstrained ? 12.0 : 8.0))
            req.setValue("Bearer \(authorizationOverride ?? mac.token)", forHTTPHeaderField: "Authorization")
            req.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
            if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            do {
                let (data, response) = if let responseLimit { try await Self.limitedResponse(for: req, session: session, limit: responseLimit) }
                else { try await session.data(for: req) }
                guard let http = response as? HTTPURLResponse, response.url == req.url else { continue }
                if http.statusCode == 401 && !authenticatedCandidate && authorizationOverride == nil {
                    unauthenticated401Fallback = (http.statusCode, data, http, candidate.route, false)
                    continue
                }
                return (http.statusCode, data, http, candidate.route, authenticatedCandidate)
            } catch let error as URLError where error.code == .cancelled { throw error }
            catch let error as CloakCompanionTransportError { throw error }
            catch { Self.logger.info("Cloak candidate \(candidate.route.rawValue, privacy: .public) failed for /\(path, privacy: .public)") }
        }
        if let fallback = unauthenticated401Fallback {
            return fallback
        }
        if pairedMac?.id == mac.id { activeRoute = .offline }
        throw CloakCompanionTransportError.unreachable(mac.deviceName)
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
            mac.lastResolvedRoute = route; mac.lastSeenAt = Date(); pairedMac = mac; CloakCompanionKeychain.savePairedEndpointAsync(mac)
        }
    }

    private func validateHTTPStatus(_ status: Int, data: Data, expectedStatuses: ClosedRange<Int>, notFoundMessage: String?, epoch: UInt64, authenticatedTransport: Bool) throws {
        guard !expectedStatuses.contains(status) else { return }
        struct ErrorPayload: Decodable { let error, message, detail: String? }
        let payload = try? RegentsJSON.decode(ErrorPayload.self, from: data)
        let detail = [payload?.message, payload?.detail, payload?.error]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        switch status {
        case 401:
            if authenticatedTransport { disconnectLocally(ifEpoch: epoch) }
            throw CloakCompanionTransportError.unauthorized
        case 403: throw CloakCompanionTransportError.forbidden(detail ?? "Cloak rejected this request due to security checks.")
        case 404: throw CloakCompanionTransportError.notFound(notFoundMessage ?? detail ?? "Resource not available on paired Cloak Desktop.")
        case 409:
            if let detail, detail.localizedCaseInsensitiveContains("policy_epoch_drift") {
                throw CloakCompanionTransportError.conflict("Cloak Desktop’s security posture changed (PolicyEpoch rotated). Refresh to review any updated request.")
            }
            throw CloakCompanionTransportError.conflict(detail ?? "This request was already decided.")
        case 410: throw CloakCompanionTransportError.expired(detail ?? "This approval request has expired.")
        default: throw CloakCompanionTransportError.serverError(status, detail)
        }
    }

    #if DEBUG
    func seedPreviewUnpaired() {
        hasHydrated = true; pairedMac = nil; activeRoute = .offline; walletsSummary = nil; pendingApprovals = []; remoteModels = []; controlStatus = nil; darkbloomTelemetryHistory = []; agentHomeSnapshot = nil; desktopAllowances = nil
    }

    func seedPreviewCompanion(
        deviceName: String = "Sean’s Mac Studio",
        platform: CloakDesktopPlatform = .macos,
        summary: CloakLocalWalletsSummary,
        approvals: [CloakRemoteApprovalRequest] = [],
        control: CloakRemoteControlStatus? = nil,
        remoteModels customModels: [CloakMeshModel]? = nil,
        darkbloomHistory: [DarkbloomTelemetrySample]? = nil,
        agentHome: CloakAgentHomeSnapshot? = nil,
        allowances: CloakDesktopAllowancesResponse? = nil
    ) {
        hasHydrated = true
        let defaultCaps = ["chat", "stream", "models", "embeddings", "decisions", "wallets", "approvals", "control", "screenshots", "transfers", "openface-browse", "agent-home", "clear-sign", "work-ops", "secrets-broker"]
        pairedMac = CloakPairedMacEndpoint(
            id: UUID(uuidString: "C10AC000-0000-0000-0000-000000000001") ?? UUID(), deviceName: deviceName, fingerprint: "a1b2c3d4e5f60718",
            bonjourServiceName: "SeanMacStudio._cloak-handoff._tcp", lanOrigin: URL(string: "http://192.168.1.42:17654"),
            tailscaleOrigin: URL(string: "https://sean-mac-studio.tail1234.ts.net:8443"), token: "preview-device-token", invitation: nil, confirmed: true, capabilities: defaultCaps, lastResolvedRoute: .lan, platform: platform
        )
        activeRoute = .lan; lastWalletsSummaryWasAuthenticatedTLS = true; walletsSummary = summary; pendingApprovals = approvals
        remoteModels = customModels ?? [
            CloakMeshModel(
                id: "qwen3.5-27b-q4",
                name: "Qwen 3.5 27B",
                family: "qwen",
                sizeBytes: 17_400_000_000,
                loaded: true,
                pinned: true,
                capabilities: ["tools", "reasoning"],
                quant: "Q4_K_M",
                contextWindow: 32_768,
                commitSha: "9f8e7d6c5b4a32109f8e7d6c5b4a32109f8e7d6c",
                verifiedChecks: ["ed25519_v2", "safetensors_audit"],
                measuredTokPerSec: 46.8,
                sourceKind: "openface",
                openface: CloakOpenFaceProvenance(
                    mirrorHost: "openface.co",
                    repoId: "Qwen/Qwen3.5-27B-Instruct-GGUF",
                    revision: "9f8e7d6c5b4a32109f8e7d6c5b4a32109f8e7d6c",
                    trustState: .verifiedWitness,
                    verifiedWitnessCount: 2,
                    validSignatureCount: 2,
                    signatureVersion: "v2",
                    transport: "p2p_hybrid",
                    swarmHealth: "healthy",
                    seedCount: 14,
                    securityAuditStatus: "safe",
                    licenseSpdx: "Apache-2.0",
                    sharingState: "active",
                    artifactId: "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                    infohashV2: "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
                ),
                hardwareFit: CloakDesktopHardwareFit(
                    status: .optimal,
                    recommendedQuant: "Q4_K_M",
                    estimatedMemoryBytes: 19_200_000_000,
                    desktopHardwareLabel: "Apple Silicon · 64 GB",
                    selectiveQuantInclude: "*Q4_K_M*.gguf"
                )
            ),
            CloakMeshModel(
                id: "llama3.3-70b-q4",
                name: "Llama 3.3 70B",
                family: "llama",
                sizeBytes: 42_500_000_000,
                loaded: false,
                pinned: false,
                capabilities: ["tools"],
                quant: "Q4_K_M",
                contextWindow: 131_072,
                sourceKind: "openface",
                openface: CloakOpenFaceProvenance(
                    mirrorHost: "openface.co",
                    repoId: "meta-llama/Llama-3.3-70B-Instruct-GGUF",
                    revision: "abcdef0123456789abcdef0123456789abcdef01",
                    trustState: .publisherSigned,
                    verifiedWitnessCount: 1,
                    validSignatureCount: 1,
                    signatureVersion: "v2",
                    transport: "https",
                    swarmHealth: "vulnerable",
                    seedCount: 4,
                    securityAuditStatus: "safe",
                    licenseSpdx: "Llama-3.3",
                    sharingState: "off"
                ),
                hardwareFit: CloakDesktopHardwareFit(
                    status: .fits,
                    recommendedQuant: "Q4_K_M",
                    estimatedMemoryBytes: 46_000_000_000,
                    desktopHardwareLabel: "Apple Silicon · 64 GB"
                )
            ),
        ]
        controlStatus = control ?? CloakRemoteControlStatus(
            platform: platform, deviceName: deviceName, securityProfile: summary.securityProfile, appsPaused: false, connectedAppCount: 2,
            earn: .init(providers: [
                .init(id: "darkbloom", name: "Darkbloom", status: "serving", canControl: true, activeModel: "Qwen 3.8 27B", requestsServed: 48, formattedEarnedUSD: "$3.40", settlement: "0% Regents cut · EigenLayer", detail: "Serving idle compute"),
                .init(id: "antseed", name: "Antseed", status: "coming_soon", canControl: false, settlement: "P2P USDC on Base", detail: "Peer-to-peer AI inference marketplace"),
            ]),
            capabilities: defaultCaps,
            policyEpoch: 7,
            postureHash: "sha256:8f4d2e91c6a07b35d2f1e0c9b8a7654321fedcba9876543210abcdef12345678",
            strictOfflineSession: false,
            spendGuardrails: CloakSpendGuardrailsStatus(
                enabled: true,
                dailySpentMicroUSD: 4_250_000,
                dailyLimitMicroUSD: 25_000_000,
                formattedDailySpent: "$4.25",
                formattedDailyLimit: "$25.00",
                quarantined: false
            ),
            memoryGovernor: CloakMemoryGovernorStatus(
                activeEngine: "local",
                activeModel: "Qwen 3.5 27B (Q4_K_M)",
                usedRAMGB: 19.2,
                budgetRAMGB: 44.8,
                totalRAMGB: 64.0,
                canPreemptForChat: true
            ),
            pendingAgentHomeProposalCount: 1,
            activeEngines: [
                CloakActiveEngineSummary(
                    id: "yukon", kind: "yukon", name: "Yukon Benchmark", status: "running",
                    primaryMetricLabel: "Frontier", primaryMetricValue: "0.842 (+0.031)",
                    secondaryDetail: "Trial 4/5 · Actual solver model: Qwen 3.5 27B",
                    activeRunCount: 1, canStop: true, hardwareBadge: "MLX · Metal"
                ),
                CloakActiveEngineSummary(
                    id: "bioemu", kind: "bioemu", name: "BioEmu2-MLX", status: "sampling",
                    primaryMetricLabel: "RMSD", primaryMetricValue: "1.42 Å",
                    secondaryDetail: "Molecule Airlock reviewed · 64/100 samples",
                    activeRunCount: 1, canStop: true, hardwareBadge: "Apple Silicon"
                ),
                CloakActiveEngineSummary(
                    id: "sealed_vm", kind: "sealed_vm", name: "Sealed Agent Box", status: "running",
                    primaryMetricLabel: "Sandbox", primaryMetricValue: "Offline",
                    secondaryDetail: "Pi workspace isolated · zero host egress",
                    activeRunCount: 1, canStop: true, hardwareBadge: "MicroVM"
                ),
            ],
            updatedAt: summary.generatedAt
        )
        agentHomeSnapshot = agentHome ?? CloakAgentHomeSnapshot(
            policyEpoch: 7,
            postureHash: "sha256:8f4d2e91c6a07b35",
            packs: [
                CloakAgentHomePackSummary(id: "a1000000-0000-0000-0000-000000000001", name: "Regents iOS 10x Companion", packVersion: 4, handoffCount: 3, hasLocalNotes: true, updatedAt: summary.generatedAt),
                CloakAgentHomePackSummary(id: "a1000000-0000-0000-0000-000000000002", name: "OpenFace v0.4.0 Witness Audit", packVersion: 2, handoffCount: 1, hasLocalNotes: false, updatedAt: summary.generatedAt),
            ],
            pendingProposals: [
                CloakAgentHomePendingProposal(
                    id: "b2000000-0000-0000-0000-000000000001",
                    opId: "agent_home.handoff.commit",
                    summary: "Commit architecture notes from Claude Code into Regents iOS pack",
                    exactEffect: "Append verified handoff markdown (2.4 KB) to Regents iOS 10x Companion",
                    proposalHash: "sha256:4a9c0e1b2d3f4a5b6c7d8e9f0a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b",
                    policyEpoch: 7,
                    postureHash: "sha256:8f4d2e91c6a07b35",
                    destinationLabel: "Regents iOS 10x Companion",
                    costCeilingMicroUsd: 0,
                    expiresAt: RegentsTimestamp.format(Date().addingTimeInterval(300))
                ),
            ],
            recentReceipts: [
                CloakAgentHomeReceiptSummary(id: "c3000000-0000-0000-0000-000000000001", opId: "agent_home.pack.capture", outcome: "completed", verified: true, completedAt: summary.generatedAt),
                CloakAgentHomeReceiptSummary(id: "c3000000-0000-0000-0000-000000000002", opId: "secrets.lease.issue", outcome: "completed", verified: true, completedAt: summary.generatedAt),
            ]
        )
        desktopAllowances = allowances ?? CloakDesktopAllowancesResponse(
            routedViaTor: true,
            network: "Base",
            chainId: 8453,
            allowances: [
                CloakDesktopAllowanceEntry(chainId: 8453, token: "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913", tokenSymbol: "USDC", spender: "0x3fC91A3afd70395Cd496C647d5a6CC9D4B2b7FAD", spenderLabel: "Uniswap Universal Router", allowanceFormatted: "Unlimited", isUnlimited: true),
            ]
        )
        if let darkbloomHistory {
            darkbloomTelemetryHistory = darkbloomHistory
        } else if let currentControl = controlStatus {
            darkbloomTelemetryHistory = []
            recordDarkbloomTelemetrySample(from: currentControl)
        }
    }
    #endif
}
