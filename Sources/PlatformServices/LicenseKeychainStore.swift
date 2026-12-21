import Foundation
import Security

/// Unified Keychain-backed license & trial record stored as **ONE single Keychain item**
/// to prevent repeated macOS Keychain password prompts during ad-hoc development builds
/// and keep Keychain I/O minimal in production.
public struct LicenseKeychainState: Codable, Equatable, Sendable {
    public var firstLaunchEpoch: TimeInterval
    public var lastObservedEpoch: TimeInterval
    public var licenseKey: String?

    public init(firstLaunchEpoch: TimeInterval, lastObservedEpoch: TimeInterval, licenseKey: String? = nil) {
        self.firstLaunchEpoch = firstLaunchEpoch
        self.lastObservedEpoch = lastObservedEpoch
        self.licenseKey = licenseKey
    }
}

/// Native macOS Keychain storage (`Security` framework) for PasteArc's offline trial timestamps
/// and activated Ed25519 license key. Stored locally as a single JSON record under
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (zero cloud sync, zero phone-home tracking).
public enum LicenseKeychainStore {
    private static let service = "com.pastearc.license"
    private static let stateAccount = "state_v1"
    /// Throttle `lastObservedEpoch` Keychain writes to at most once every 15 minutes.
    private static let timestampWriteInterval: TimeInterval = 900

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedState: LicenseKeychainState?

    public static func loadOrInitializeState(now: Date = Date()) -> LicenseKeychainState {
        lock.lock()
        if let cached = cachedState {
            lock.unlock()
            return cached
        }
        lock.unlock()

        if let data = read(account: stateAccount),
           let decoded = try? JSONDecoder().decode(LicenseKeychainState.self, from: data),
           decoded.firstLaunchEpoch.isFinite, decoded.firstLaunchEpoch > 0 {
            lock.lock()
            cachedState = decoded
            lock.unlock()
            return decoded
        }

        let initial = LicenseKeychainState(
            firstLaunchEpoch: now.timeIntervalSince1970,
            lastObservedEpoch: now.timeIntervalSince1970,
            licenseKey: nil
        )
        saveState(initial)
        return initial
    }

    public static func recordObservedTimestampIfNeeded(_ now: Date = Date()) -> LicenseKeychainState {
        var state = loadOrInitializeState(now: now)
        let nowEpoch = now.timeIntervalSince1970
        if nowEpoch >= state.lastObservedEpoch + timestampWriteInterval {
            state.lastObservedEpoch = nowEpoch
            saveState(state)
        }
        return state
    }

    @discardableResult
    public static func saveLicenseKey(_ key: String, now: Date = Date()) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var state = loadOrInitializeState(now: now)
        state.licenseKey = trimmed
        state.lastObservedEpoch = max(state.lastObservedEpoch, now.timeIntervalSince1970)
        return saveState(state)
    }

    @discardableResult
    public static func deleteLicenseKey(now: Date = Date()) -> Bool {
        var state = loadOrInitializeState(now: now)
        guard state.licenseKey != nil else { return true }
        state.licenseKey = nil
        return saveState(state)
    }

    @discardableResult
    private static func saveState(_ state: LicenseKeychainState) -> Bool {
        guard let data = try? JSONEncoder().encode(state) else { return false }
        let ok = write(data: data, account: stateAccount)
        if ok {
            lock.lock()
            cachedState = state
            lock.unlock()
        }
        return ok
    }

    private static func write(data: Data, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        var addQuery = query
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        addQuery[kSecValueData as String] = data
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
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
}
