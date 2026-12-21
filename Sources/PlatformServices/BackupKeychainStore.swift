import Foundation
import Security

/// Native macOS Keychain storage (`Security` framework) for the user's Encrypted Backup passphrase.
/// Stored locally with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (never synced to cloud).
public enum BackupKeychainStore {
    private static let service = "com.pastearc.backup.passphrase"
    private static let account = "default"

    private static let savedFlagKey = "com.pastearc.backup.hasKeychainPassphrase"

    @discardableResult
    public static func savePassphrase(_ passphrase: String) -> Bool {
        guard let data = passphrase.data(using: .utf8), !data.isEmpty else { return false }
        deletePassphrase()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        let ok = SecItemAdd(query as CFDictionary, nil) == errSecSuccess
        if ok {
            UserDefaults.standard.set(true, forKey: savedFlagKey)
        }
        return ok
    }

    public static func loadPassphrase() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Returns whether the user has previously saved a backup passphrase without probing Keychain on Settings open.
    public static func hasSavedPassphrase() -> Bool {
        UserDefaults.standard.bool(forKey: savedFlagKey)
    }

    public static func deletePassphrase() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.set(false, forKey: savedFlagKey)
    }
}
