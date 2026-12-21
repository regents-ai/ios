import CryptoKit
import Foundation
import LocalAuthentication
import OSLog
import RegentsCore
import Security

struct LegacyCloakPeerConnection: Decodable {
    let id: UUID; let origin: URL; let name, token: String; let invitation: String?; let confirmed: Bool
}

enum CloakCompanionKeychain {
    enum GuardianLoadResult: Sendable {
        case loaded(CloakVaultGuardianBundle)
        case notFound
        case authCancelled
        case corrupted(String)
    }

    private static let logger = Logger(subsystem: "com.regentslabs.mobile", category: "CloakKeychain")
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
        // When a biometric/custom `SecAccessControl` is specified, replace the Keychain item
        // rather than calling `SecItemUpdate` (which updates data without upgrading access control).
        if accessControl != nil {
            delete(service: service)
        } else {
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
    static func savePairedEndpointAsync(_ endpoint: CloakPairedMacEndpoint) {
        writeQueue.async {
            do {
                try write(endpoint, service: endpointService)
            } catch {
                logger.error("Failed to persist paired Cloak endpoint in Keychain: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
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

    static func approvalSigningPublicKeyBase64() throws -> String {
        try loadOrCreateApprovalSigningKey().publicKeyX963Base64
    }

    static func signApprovalDecision(approvalID: UUID, challengeNonce: String, decision: CloakRemoteApprovalDecision) throws -> String {
        let payload = CloakRemoteApprovalDecisionRequest.canonicalSigningPayload(
            approvalID: approvalID, challengeNonce: challengeNonce, decision: decision
        )
        return try loadOrCreateApprovalSigningKey().signDERBase64(payload)
    }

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
