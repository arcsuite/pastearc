import AppKit
import Foundation
import CoreModels
import PasteDispatch

/// Event-driven focus handoff & app-adaptive paste execution engine.
/// Replaces all `for _ in 0..<22` focus-polling loops with a one-shot `NSWorkspace.didActivateApplicationNotification`
/// continuation and `AppCompatibilityDefaults.pasteTimingProfile(forBundleID:)`.
@MainActor
public enum FocusHandoffEngine {

    /// Suspends until `targetApp` becomes the frontmost macOS application (zero polling).
    @discardableResult
    public static func waitForActivation(of targetApp: NSRunningApplication, timeoutMs: Int = 220) async -> Bool {
        await FocusActivationWaiter.waitForActivation(of: targetApp, timeoutMs: timeoutMs)
    }

    /// Suspends until `targetPID` becomes the frontmost macOS application (or returns immediately if already active),
    /// using an event-driven `NSWorkspace` notification with a bounded `timeoutMs` fallback (zero polling).
    @discardableResult
    public static func waitForActivation(of targetPID: pid_t, timeoutMs: Int = 220) async -> Bool {
        await FocusActivationWaiter.waitForActivation(of: targetPID, timeoutMs: timeoutMs)
    }

    /// Awaits event-driven activation of `targetApp` (if running) and applies the app-adaptive settle delay.
    /// Single source of truth for preparing a target app before batch paste, sequence playback, or Ghost Typing.
    @discardableResult
    public static func prepareTargetForDispatch(
        targetApp: NSRunningApplication?,
        bundleIDOverride: String? = nil,
        minimumSettleMs: Int = 45,
        timeoutMs: Int = 220
    ) async -> AppPasteTimingProfile {
        let profile = AppCompatibilityDefaults.pasteTimingProfile(
            forBundleID: bundleIDOverride ?? targetApp?.bundleIdentifier
        )
        if let app = targetApp, !app.isTerminated {
            _ = await waitForActivation(of: app, timeoutMs: timeoutMs)
        }
        guard !Task.isCancelled else { return profile }
        let settleMs = max(minimumSettleMs, profile.settleDelayMs)
        if settleMs > 0 {
            try? await Task.sleep(for: .milliseconds(settleMs))
        }
        return profile
    }

    /// Applies the per-step settle delay after writing to the pasteboard and fires a layout-aware
    /// synthetic `⌘V` targeting `targetApp?.processIdentifier`. Returns `nil` if cancelled before dispatch.
    @discardableResult
    public static func triggerSteppedPaste(
        for targetApp: NSRunningApplication?,
        timingProfile: AppPasteTimingProfile,
        minimumSettleMs: Int = 25
    ) async -> DirectStampCommitResult? {
        let settleMs = max(minimumSettleMs, timingProfile.settleDelayMs)
        if settleMs > 0 {
            try? await Task.sleep(for: .milliseconds(settleMs))
        }
        guard !Task.isCancelled else { return nil }
        return await DirectStampDispatcher.triggerPasteAsync(
            targetPID: targetApp?.processIdentifier,
            keyHoldMs: timingProfile.keyHoldMs
        )
    }

    /// Waits for `targetApp` activation (if not already frontmost), applies the app-specific settle delay,
    /// and fires a layout-aware synthetic `⌘V` with app-adaptive key-hold timing.
    @discardableResult
    public static func waitAndTriggerPaste(
        for targetApp: NSRunningApplication?,
        alreadyFrontmost: Bool = false
    ) async -> DirectStampCommitResult {
        if !alreadyFrontmost {
            if let app = targetApp, !app.isTerminated {
                _ = await waitForActivation(of: app.processIdentifier, timeoutMs: 220)
            } else {
                try? await Task.sleep(for: .milliseconds(60))
            }
        }

        let profile = AppCompatibilityDefaults.pasteTimingProfile(forBundleID: targetApp?.bundleIdentifier)
        let settleMs = alreadyFrontmost ? max(16, profile.settleDelayMs / 2) : profile.settleDelayMs
        try? await Task.sleep(for: .milliseconds(settleMs))

        return await DirectStampDispatcher.triggerPasteAsync(
            targetPID: targetApp?.processIdentifier,
            keyHoldMs: profile.keyHoldMs
        )
    }
}
