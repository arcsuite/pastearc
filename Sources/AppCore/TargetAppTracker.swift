import AppKit
import Foundation

/// Single authoritative `@MainActor` tracker for the user's last active external macOS application.
/// Eliminates duplicate `previousFrontmostApp` caches across Main Stage, Revolver, and Sequence.
@MainActor
public final class TargetAppTracker {
    public static let shared = TargetAppTracker()

    /// Transient macOS system overlay agents that should never overwrite the user's real destination app.
    private static let ignoredSystemBundleIDs: Set<String> = [
        "com.apple.Spotlight",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.loginwindow",
        "com.apple.WindowManager"
    ]

    public private(set) var lastExternalApp: NSRunningApplication?
    private var workspaceObserver: (any NSObjectProtocol)?
    private var changeListeners: [UUID: @MainActor (NSRunningApplication?) -> Void] = [:]

    public init() {
        captureCurrentIfExternal()
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor [weak self] in
                self?.recordIfExternal(app)
            }
        }
    }

    @discardableResult
    public func addObserver(_ handler: @escaping @MainActor (NSRunningApplication?) -> Void) -> UUID {
        let token = UUID()
        changeListeners[token] = handler
        handler(lastExternalApp)
        return token
    }

    public func removeObserver(_ token: UUID) {
        changeListeners.removeValue(forKey: token)
    }

    /// Captures the current frontmost application if it is an eligible external app.
    public func captureCurrentIfExternal() {
        if let active = NSWorkspace.shared.frontmostApplication {
            recordIfExternal(active)
        }
    }

    /// Returns the live frontmost external app if one is currently active, otherwise the last tracked external app.
    public func resolvedTargetApp(fallback: NSRunningApplication? = nil) -> NSRunningApplication? {
        if let active = NSWorkspace.shared.frontmostApplication, isEligibleExternal(active) {
            lastExternalApp = active
            return active
        }
        if let cached = lastExternalApp, !cached.isTerminated {
            return cached
        }
        if let fallback, !fallback.isTerminated, isEligibleExternal(fallback) {
            lastExternalApp = fallback
            return fallback
        }
        return nil
    }

    /// Cleanly yields PasteArc activation and restores focus to the target application.
    public func restoreFocus(to explicitTarget: NSRunningApplication? = nil) {
        let target = explicitTarget ?? resolvedTargetApp()
        if let app = target, !app.isTerminated {
            if NSApplication.shared.isActive {
                NSApplication.shared.yieldActivation(to: app)
            }
            app.activate()
        } else if NSApplication.shared.isActive {
            NSApplication.shared.hide(nil)
        }
    }

    private func recordIfExternal(_ app: NSRunningApplication) {
        guard isEligibleExternal(app) else { return }
        let changed = lastExternalApp?.processIdentifier != app.processIdentifier
        lastExternalApp = app
        if changed {
            for listener in changeListeners.values {
                listener(app)
            }
        }
    }

    private func isEligibleExternal(_ app: NSRunningApplication) -> Bool {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return false
        }
        if let bid = app.bundleIdentifier {
            if bid == Bundle.main.bundleIdentifier { return false }
            if Self.ignoredSystemBundleIDs.contains(bid) { return false }
        }
        return !app.isTerminated
    }
}
