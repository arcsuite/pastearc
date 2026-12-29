import Foundation

/// Persisted offline trial & license state stored locally (zero macOS Keychain prompts).
/// Because PasteArc's `PA2.` / `PA1.` license keys are Ed25519-signed (publicly verifiable,
/// not secret passwords), storing them in a `0600` Application Support file mirrored to
/// `UserDefaults` preserves full cryptographic unforgeability and clock-rollback resistance
/// while guaranteeing zero macOS Keychain password dialogs across installs and updates.
public struct LicenseKeychainState: Codable, Equatable, Sendable {
    public var firstLaunchEpoch: TimeInterval
    public var lastObservedEpoch: TimeInterval
    public var licenseKey: String?

    public init(
        firstLaunchEpoch: TimeInterval,
        lastObservedEpoch: TimeInterval,
        licenseKey: String? = nil
    ) {
        self.firstLaunchEpoch = firstLaunchEpoch
        self.lastObservedEpoch = lastObservedEpoch
        self.licenseKey = licenseKey
    }
}

/// Zero-prompt local persistence store for PasteArc's offline trial & Ed25519 license state.
/// Mirrors state atomically between `~/Library/Application Support/PasteArc/.license_state.json`
/// (mode 0600) and `UserDefaults` with an in-memory lock cache and 15-minute write throttle.
public enum LicenseKeychainStore: Sendable {
    private static let defaultsKey = "com.pastearc.license.state_v2"
    /// Minimum interval between disk writes for `lastObservedEpoch` (15 minutes).
    private static let observedWriteThrottleSeconds: TimeInterval = 900

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cachedState: LicenseKeychainState?
    private nonisolated(unsafe) static var lastObservedPersistTime: TimeInterval = 0

    /// Loads or initializes the unified license & trial state without touching macOS Keychain.
    public static func loadOrCreateState(now: Date = Date()) -> LicenseKeychainState {
        lock.lock()
        defer { lock.unlock() }
        return loadOrCreateStateLocked(now: now)
    }

    /// Updates `lastObservedEpoch` if clock advanced by at least 15 minutes (throttled writes).
    @discardableResult
    public static func recordObservedTimestampIfNeeded(_ now: Date = Date()) -> LicenseKeychainState {
        lock.lock()
        defer { lock.unlock() }

        var state = loadOrCreateStateLocked(now: now)
        let nowEpoch = now.timeIntervalSince1970
        if nowEpoch > state.lastObservedEpoch {
            state.lastObservedEpoch = nowEpoch
            cachedState = state
            if nowEpoch - lastObservedPersistTime >= observedWriteThrottleSeconds {
                persistAll(state)
                lastObservedPersistTime = nowEpoch
            }
        }
        return state
    }

    @discardableResult
    public static func saveLicenseKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }

        var state = loadOrCreateStateLocked()
        state.licenseKey = trimmed
        cachedState = state
        return persistAll(state)
    }

    public static func deleteLicenseKey() {
        lock.lock()
        defer { lock.unlock() }

        var state = loadOrCreateStateLocked()
        state.licenseKey = nil
        cachedState = state
        _ = persistAll(state)
    }

    private static func loadOrCreateStateLocked(now: Date = Date()) -> LicenseKeychainState {
        if let cached = cachedState {
            return cached
        }

        let fileState = readStateFromDisk()
        let defaultsState = readStateFromDefaults()

        if let merged = mergeStates(fileState, defaultsState) {
            cachedState = merged
            lastObservedPersistTime = merged.lastObservedEpoch
            if fileState != merged { writeStateToDisk(merged) }
            if defaultsState != merged { writeStateToDefaults(merged) }
            return merged
        }

        let epoch = now.timeIntervalSince1970
        let initial = LicenseKeychainState(firstLaunchEpoch: epoch, lastObservedEpoch: epoch, licenseKey: nil)
        persistAll(initial)
        cachedState = initial
        lastObservedPersistTime = epoch
        return initial
    }

    // MARK: - Dual-Mirror Local Persistence (Zero Keychain Calls)

    private static var stateFileURL: URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupport
            .appendingPathComponent("PasteArc", isDirectory: true)
            .appendingPathComponent(".license_state.json", isDirectory: false)
    }

    private static func mergeStates(_ a: LicenseKeychainState?, _ b: LicenseKeychainState?) -> LicenseKeychainState? {
        switch (a, b) {
        case (nil, nil):
            return nil
        case (let s?, nil), (nil, let s?):
            return s
        case (let s1?, let s2?):
            return LicenseKeychainState(
                firstLaunchEpoch: min(s1.firstLaunchEpoch, s2.firstLaunchEpoch),
                lastObservedEpoch: max(s1.lastObservedEpoch, s2.lastObservedEpoch),
                licenseKey: s1.licenseKey ?? s2.licenseKey
            )
        }
    }

    @discardableResult
    private static func persistAll(_ state: LicenseKeychainState) -> Bool {
        let diskOK = writeStateToDisk(state)
        writeStateToDefaults(state)
        return diskOK
    }

    @discardableResult
    private static func writeStateToDisk(_ state: LicenseKeychainState) -> Bool {
        guard let url = stateFileURL,
              let data = try? JSONEncoder().encode(state) else { return false }
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    private static func readStateFromDisk() -> LicenseKeychainState? {
        guard let url = stateFileURL,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LicenseKeychainState.self, from: data)
    }

    private static func writeStateToDefaults(_ state: LicenseKeychainState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    private static func readStateFromDefaults() -> LicenseKeychainState? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(LicenseKeychainState.self, from: data)
    }
}
