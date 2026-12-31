import AppKit
import Foundation

/// Single `@MainActor` input-arbitration core for PasteArc's cross-surface gestures and modifier keys.
/// Centralizes modifier/drag collision policies so Air Clips (Ghost Option-Peek), Shake Wheel
/// (`⌥ Option` Bloom), and Tear-Off to Air never hijack or fight each other across surfaces.
@MainActor
public final class GlobalInputArbiter {
    public static let shared = GlobalInputArbiter()

    /// `true` while an internal or external PasteArc drag session (Shake Wheel / Drag-to-Air) is active.
    public private(set) var isDragSessionActive: Bool = false

    private init() {}

    public func beginDragSession() {
        isDragSessionActive = true
    }

    public func endDragSession() {
        isDragSessionActive = false
    }

    /// Pure policy: Ghost Air Clips may temporarily solidify on bare `⌥ Option` hold ONLY when
    /// the user is NOT actively dragging (neither mouse button down nor an active drag session).
    public nonisolated static func shouldAllowGhostAirOptionPeek(
        flags: NSEvent.ModifierFlags,
        isLeftMouseDown: Bool,
        isDragSessionActive: Bool
    ) -> Bool {
        guard !isLeftMouseDown, !isDragSessionActive else { return false }
        return flags.intersection([.option, .command, .control, .shift]) == .option
    }

    /// Pure policy: Tapping `⌥ Option` during a drag blooms Shake Wheel ONLY when the wheel is
    /// enabled, not already visible, newly pressed on this tick, and the cursor is OUTSIDE Main Stage
    /// (preserving `⌥ + Drop` onto Pinboard tabs to duplicate cleanly).
    public nonisolated static func shouldAllowShakeWheelOptionBloom(
        optionHeld: Bool,
        wasOptionHeldLastTick: Bool,
        isInsideMainStage: Bool,
        isWheelVisible: Bool,
        isConfigEnabled: Bool
    ) -> Bool {
        guard isConfigEnabled, !isWheelVisible else { return false }
        return optionHeld && !wasOptionHeldLastTick && !isInsideMainStage
    }

    /// Pure policy: Tear-Off to Air triggers on an empty drag release ONLY for single-item drags
    /// dropped outside Main Stage, without `Esc` cancellation, without an internal drop, and without
    /// Shake Wheel having been used during the drag.
    public nonisolated static func shouldAllowTearOffToAir(
        operationIsEmpty: Bool,
        tearOffEnabled: Bool,
        dragCount: Int,
        outsideStage: Bool,
        escapeKeyPressed: Bool,
        internalDropHandled: Bool,
        usedShakeWheel: Bool
    ) -> Bool {
        operationIsEmpty
            && tearOffEnabled
            && dragCount <= 1
            && outsideStage
            && !escapeKeyPressed
            && !internalDropHandled
            && !usedShakeWheel
    }
}
