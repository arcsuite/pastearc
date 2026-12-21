import AppKit
import Foundation
import AppCore

/// Coordinates macOS system lifecycle, multi-display hot-plugging, memory pressure eviction,
/// and clean single-instance handoff with 0% idle CPU overhead.
@MainActor
public final class RuntimeResilienceManager {
    private struct ObserverTeardownPayload: @unchecked Sendable {
        let defaultObserver: (any NSObjectProtocol)?
        let workspaceObservers: [any NSObjectProtocol]
        let distributedObservers: [any NSObjectProtocol]
    }

    private final class ObserverStorage: @unchecked Sendable {
        var screenObserver: (any NSObjectProtocol)?
        var willSleepObserver: (any NSObjectProtocol)?
        var didWakeObserver: (any NSObjectProtocol)?
        var sessionResignObserver: (any NSObjectProtocol)?
        var sessionBecomeObserver: (any NSObjectProtocol)?
        var screenLockedObserver: (any NSObjectProtocol)?
        var screenUnlockedObserver: (any NSObjectProtocol)?
        var memoryPressureSource: (any DispatchSourceMemoryPressure)?

        func stop() {
            let payload = ObserverTeardownPayload(
                defaultObserver: screenObserver,
                workspaceObservers: [willSleepObserver, didWakeObserver, sessionResignObserver, sessionBecomeObserver].compactMap { $0 },
                distributedObservers: [screenLockedObserver, screenUnlockedObserver].compactMap { $0 }
            )
            screenObserver = nil
            willSleepObserver = nil
            didWakeObserver = nil
            sessionResignObserver = nil
            sessionBecomeObserver = nil
            screenLockedObserver = nil
            screenUnlockedObserver = nil
            let pressure = memoryPressureSource
            memoryPressureSource = nil
            pressure?.cancel()

            guard payload.defaultObserver != nil || !payload.workspaceObservers.isEmpty || !payload.distributedObservers.isEmpty else { return }
            let cleanup: @Sendable () -> Void = {
                if let defaultObs = payload.defaultObserver { NotificationCenter.default.removeObserver(defaultObs) }
                let wsCenter = NSWorkspace.shared.notificationCenter
                for obs in payload.workspaceObservers { wsCenter.removeObserver(obs) }
                let distCenter = DistributedNotificationCenter.default()
                for obs in payload.distributedObservers { distCenter.removeObserver(obs) }
            }
            if Thread.isMainThread {
                cleanup()
            } else {
                DispatchQueue.main.async(execute: cleanup)
            }
        }

        deinit {
            stop()
        }
    }

    private let storage = ObserverStorage()

    private var onMemoryPressure: (() -> Void)?
    private var onScreenParametersChanged: (() -> Void)?
    private var onSystemSleepOrLock: ((Bool) -> Void)?
    private var onSystemWakeOrUnlock: (() -> Void)?

    public init() {}

    /// Ensures only one PasteArc process holds SQLite locks and global hotkeys at a time.
    /// Terminates any older running instance with the same bundle identifier during clean handoff.
    public static func terminateOlderDuplicateInstances() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        for app in running where app.processIdentifier != currentPID {
            app.terminate()
        }
    }

    public func start(
        onMemoryPressure: @escaping @MainActor () -> Void,
        onScreenParametersChanged: @escaping @MainActor () -> Void,
        onSystemSleepOrLock: @escaping @MainActor (_ vaporizeSecrets: Bool) -> Void,
        onSystemWakeOrUnlock: @escaping @MainActor () -> Void
    ) {
        stop()
        self.onMemoryPressure = onMemoryPressure
        self.onScreenParametersChanged = onScreenParametersChanged
        self.onSystemSleepOrLock = onSystemSleepOrLock
        self.onSystemWakeOrUnlock = onSystemWakeOrUnlock

        // 1. Multi-display hot-plug / resolution / arrangement changes
        storage.screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onScreenParametersChanged?()
            }
        }

        // 2. Mac Sleep / Wake lifecycle
        let wsCenter = NSWorkspace.shared.notificationCenter
        storage.willSleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onSystemSleepOrLock?(false)
            }
        }
        storage.didWakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                TargetAppTracker.shared.captureCurrentIfExternal()
                self?.onSystemWakeOrUnlock?()
            }
        }

        // 3. Screen Lock / Fast User Switching (security hardening: vaporize RAM-only secrets)
        storage.sessionResignObserver = wsCenter.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onSystemSleepOrLock?(true)
            }
        }
        storage.sessionBecomeObserver = wsCenter.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                TargetAppTracker.shared.captureCurrentIfExternal()
                self?.onSystemWakeOrUnlock?()
            }
        }

        // 3b. Direct macOS Lock Screen (Control+Cmd+Q / Touch ID Lock) via DistributedNotificationCenter
        let distCenter = DistributedNotificationCenter.default()
        storage.screenLockedObserver = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onSystemSleepOrLock?(true)
            }
        }
        storage.screenUnlockedObserver = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                TargetAppTracker.shared.captureCurrentIfExternal()
                self?.onSystemWakeOrUnlock?()
            }
        }

        // 4. macOS Kernel Memory Pressure Source (.warning / .critical)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.onMemoryPressure?()
            }
        }
        source.resume()
        storage.memoryPressureSource = source
    }

    public func stop() {
        storage.stop()
    }
}
