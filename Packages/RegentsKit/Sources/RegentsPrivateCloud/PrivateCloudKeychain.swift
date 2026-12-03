import CryptoKit
import Foundation
import Security

/// Device-only Keychain storage (`AfterFirstUnlockThisDeviceOnly` — never synced to iCloud)
/// for private remote model credentials and local encrypted chat keys.
public enum PrivateCloudKeychain {
    public enum SecretKey: String, Sendable {
        case cloakPeer = "com.regentslabs.mobile.cloak-peer.v1"
        case coinbaseAppRegistration = "com.regentslabs.mobile.coinbase-app-registration.v1"
        case chatEncryptionKey = "com.regentslabs.mobile.chat-key.v1"
        case veniceAPIKey = "com.regentslabs.mobile.venice-api-key.v1"
        case boundlessGatewayURL = "com.regentslabs.mobile.boundless-gateway-url.v1"
        case boundlessGatewayKey = "com.regentslabs.mobile.boundless-gateway-key.v1"
        case boundlessTempoKey = "com.regentslabs.mobile.boundless-tempo-key.v1"
    }

    public static func loadString(for key: SecretKey) -> String? {
        guard let data = loadData(for: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func saveString(_ value: String, for key: SecretKey) -> Bool {
        saveData(Data(value.utf8), for: key)
    }

    /// Keep the original device key whenever there is a saved history to open.
    public static func loadOrCreateChatKey(forHistoryAt fileURL: URL, allowCreation: Bool) throws -> SymmetricKey {
        // The original threads.sealed file uses the account from earlier app versions.
        let account = UUID(uuidString: fileURL.deletingPathExtension().lastPathComponent)?.uuidString ?? "default"
        func existingKey() throws -> SymmetricKey? {
            guard let data = try readData(for: .chatEncryptionKey, account: account) else { return nil }
            guard data.count == 32 else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode)) }
            return SymmetricKey(data: data)
        }

        if let key = try existingKey() { return key }
        guard allowCreation else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecItemNotFound)) }
        do {
            _ = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        } catch CocoaError.fileReadNoSuchFile {
            let key = SymmetricKey(size: .bits256)
            let status = addData(key.withUnsafeBytes { Data($0) }, for: .chatEncryptionKey, account: account)
            if status == errSecSuccess { return key }
            if status == errSecDuplicateItem, let stored = try existingKey() { return stored }
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecItemNotFound))
    }

    public static func loadData(for key: SecretKey) -> Data? {
        try? readData(for: key)
    }

    private static func readData(for key: SecretKey, account: String = "default") throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key.rawValue,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let data = result as? Data else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode)) }
        return data
    }

    @discardableResult
    public static func saveData(_ data: Data, for key: SecretKey) -> Bool {
        delete(key)
        return addData(data, for: key) == errSecSuccess
    }

    private static func addData(_ data: Data, for key: SecretKey, account: String = "default") -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key.rawValue,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        return SecItemAdd(query as CFDictionary, nil)
    }

    public static func delete(_ key: SecretKey) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key.rawValue,
            kSecAttrAccount as String: "default",
        ]
        SecItemDelete(query as CFDictionary)
    }
}
