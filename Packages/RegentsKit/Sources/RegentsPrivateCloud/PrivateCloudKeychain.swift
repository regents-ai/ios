import CryptoKit
import Foundation
import Security

/// Device-only Keychain storage (`AfterFirstUnlockThisDeviceOnly` — never synced to iCloud)
/// for private remote model credentials and local encrypted chat keys.
public enum PrivateCloudKeychain {
    public enum SecretKey: String, Sendable {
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

    public static func loadOrCreateChatKey() -> SymmetricKey {
        if let existing = loadData(for: .chatEncryptionKey), existing.count == 32 {
            return SymmetricKey(data: existing)
        }
        let fresh = SymmetricKey(size: .bits256)
        let bytes = fresh.withUnsafeBytes { Data($0) }
        _ = saveData(bytes, for: .chatEncryptionKey)
        return fresh
    }

    public static func loadData(for key: SecretKey) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key.rawValue,
            kSecAttrAccount as String: "default",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    public static func saveData(_ data: Data, for key: SecretKey) -> Bool {
        delete(key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key.rawValue,
            kSecAttrAccount as String: "default",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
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
