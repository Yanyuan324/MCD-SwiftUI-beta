import Foundation
import Security

public enum McdKeychainError: Error, Sendable {
    case unexpectedData
    case status(OSStatus)
}

/// Minimal Keychain storage for the official session and signing material.
/// The values are device-bound and never written to UserDefaults.
public enum McdKeychain {
    public static func save<T: Encodable>(
        _ value: T, service: String = "com.yanyuan.mcd.nativepay", account: String
    ) throws {
        let data = try JSONEncoder().encode(value)
        let lookup: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        // Prefer an in-place update. Deleting first could lose a newly rotated
        // session if the subsequent add failed.
        var status = SecItemUpdate(lookup as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = lookup
            item.merge(changes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw McdKeychainError.status(status) }
    }

    public static func load<T: Decodable>(
        _ type: T.Type, service: String = "com.yanyuan.mcd.nativepay", account: String
    ) throws -> T? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw McdKeychainError.status(status) }
        guard let data = result as? Data else { throw McdKeychainError.unexpectedData }
        return try JSONDecoder().decode(type, from: data)
    }

    public static func delete(
        service: String = "com.yanyuan.mcd.nativepay", account: String
    ) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw McdKeychainError.status(status)
        }
    }
}
