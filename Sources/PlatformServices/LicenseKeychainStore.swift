import Foundation
import Security

/// Native macOS Keychain storage (`Security` framework) for PasteArc's offline trial timestamps
/// and activated Ed25519 license key. Stored locally with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
/// (zero cloud sync, zero phone-home tracking).
public enum LicenseKeychainStore {
    private static let service = "com.pastearc.license"
    private static let firstLaunchAccount = "first_launch_epoch"
    private static let lastObservedAccount = "last_observed_epoch"
    private static let licenseKeyAccount = "license_key"

    public static func loadOrInitializeFirstLaunch(now: Date = Date()) -> Date {
        if let existing = loadDate(account: firstLaunchAccount) {
            return existing
        }
        saveDate(now, account: firstLaunchAccount)
        saveDate(now, account: lastObservedAccount)
        return now
    }

    public static func loadLastObservedAt() -> Date? {
        loadDate(account: lastObservedAccount)
    }

    public static func recordObservedTimestamp(_ now: Date = Date()) {
        if let prev = loadDate(account: lastObservedAccount), now <= prev {
            return
        }
        saveDate(now, account: lastObservedAccount)
    }

    @discardableResult
    public static func saveLicenseKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return false }
        return write(data: data, account: licenseKeyAccount)
    }

    public static func loadLicenseKey() -> String? {
        guard let data = read(account: licenseKeyAccount) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func deleteLicenseKey() {
        delete(account: licenseKeyAccount)
    }

    private static func saveDate(_ date: Date, account: String) {
        let value = String(format: "%.3f", date.timeIntervalSince1970)
        if let data = value.data(using: .utf8) {
            _ = write(data: data, account: account)
        }
    }

    private static func loadDate(account: String) -> Date? {
        guard let data = read(account: account),
              let string = String(data: data, encoding: .utf8),
              let epoch = TimeInterval(string),
              epoch.isFinite, epoch > 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: epoch)
    }

    private static func write(data: Data, account: String) -> Bool {
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    private static func read(account: String) -> Data? {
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
        return data
    }

    private static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
