import AppKit
import Foundation

/// Shared event-driven waiting utility for macOS application activation.
/// Suspends until the target app/PID becomes frontmost via `NSWorkspace.didActivateApplicationNotification`
/// with a bounded timeout fallback (zero polling loops).
@MainActor
public enum FocusActivationWaiter {
    private final class WaitState: @unchecked Sendable {
        var resumed = false
        var observer: (any NSObjectProtocol)?
        var timeoutTask: Task<Void, Never>?
        var continuation: CheckedContinuation<Bool, Never>?

        @MainActor
        func finish(_ matched: Bool) {
            guard !resumed else { return }
            resumed = true
            if let obs = observer {
                NSWorkspace.shared.notificationCenter.removeObserver(obs)
                observer = nil
            }
            timeoutTask?.cancel()
            timeoutTask = nil
            continuation?.resume(returning: matched)
            continuation = nil
        }
    }

    @discardableResult
    public static func waitForActivation(of targetApp: NSRunningApplication, timeoutMs: Int = 220) async -> Bool {
        guard !targetApp.isTerminated else { return false }
        return await waitForActivation(of: targetApp.processIdentifier, timeoutMs: timeoutMs)
    }

    @discardableResult
    public static func waitForActivation(of targetPID: pid_t, timeoutMs: Int = 220) async -> Bool {
        if Task.isCancelled { return false }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID {
            return true
        }

        let state = WaitState()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.continuation = continuation

                if Task.isCancelled {
                    state.finish(false)
                    return
                }

                state.observer = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { note in
                    let activatedPID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                    Task { @MainActor in
                        if activatedPID == targetPID || NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID {
                            state.finish(true)
                        }
                    }
                }

                // Re-check immediately after registering observer to close any sub-microsecond race.
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID {
                    state.finish(true)
                    return
                }

                state.timeoutTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(timeoutMs))
                    state.finish(NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID)
                }
            }
        } onCancel: {
            Task { @MainActor in
                state.finish(false)
            }
        }
    }
}
