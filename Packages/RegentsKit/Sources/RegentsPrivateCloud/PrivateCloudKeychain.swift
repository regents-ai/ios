import CryptoKit
import Foundation
import Security

/// Device-only Keychain storage (`WhenUnlockedThisDeviceOnly` — never synced to iCloud)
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
        loadData(for: key).flatMap { String(data: $0, encoding: .utf8) }
    }

    @discardableResult
    public static func saveString(_ value: String, for key: SecretKey) -> Bool {
        saveData(Data(value.utf8), for: key)
    }

    public static func loadOrCreateChatKey(forHistoryAt fileURL: URL, allowCreation: Bool) throws -> SymmetricKey {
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

    public static func loadData(for key: SecretKey) -> Data? { try? readData(for: key) }

    @discardableResult
    public static func saveData(_ data: Data, for key: SecretKey) -> Bool {
        let status = SecItemUpdate(baseQuery(key) as CFDictionary, storedAttributes(data) as CFDictionary)
        return (status == errSecItemNotFound ? addData(data, for: key) : status) == errSecSuccess
    }

    public static func delete(_ key: SecretKey) { SecItemDelete(baseQuery(key) as CFDictionary) }

    private static func baseQuery(_ key: SecretKey, account: String = "default") -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: key.rawValue, kSecAttrAccount as String: account]
    }

    private static func readData(for key: SecretKey, account: String = "default") throws -> Data? {
        var query = baseQuery(key, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let data = result as? Data else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode)) }
        return data
    }

    /// What every save writes, so an update also moves an older item to the device-only protection.
    internal static func storedAttributes(_ data: Data) -> [String: Any] {
        [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecValueData as String: data]
    }

    private static func addData(_ data: Data, for key: SecretKey, account: String = "default") -> OSStatus {
        SecItemAdd(baseQuery(key, account: account).merging(storedAttributes(data)) { $1 } as CFDictionary, nil)
    }
}
