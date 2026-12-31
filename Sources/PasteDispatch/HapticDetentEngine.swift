import AppKit

/// Honest 3-level tactile strength mapped to macOS Force Touch Taptic Engine's discrete patterns.
/// (macOS `NSHapticFeedbackManager` exposes discrete patterns rather than continuous motor amplitude.)
public enum HapticFeedbackStrength: String, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case subtle = "subtle"
    case full = "full"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: "Off"
        case .subtle: "Subtle"
        case .full: "Full"
        }
    }

    public var subtitle: String {
        switch self {
        case .off: "Trackpad haptics disabled."
        case .subtle: "Gentle pulses for paste, delete, and boundaries only."
        case .full: "Full Force Touch detents for scrolling, dial ticks, and actions."
        }
    }
}

/// Multi-stage tactile MacBook Force Touch haptic engine for PasteArc (Main Stage, Revolver, Shake Wheel, Air Clips).
/// Uses Apple's official `NSHapticFeedbackManager` with both per-channel and cross-channel Taptic arbitration
/// so rapid scrolling and cross-layer handoffs produce crisp, unmistakable Swiss-watch detents instead of muddy double-buzzes.
@MainActor
public enum HapticDetentEngine {
    /// Active tactile strength level controlled from PasteArc Settings -> Sensory Feedback.
    public static var strength: HapticFeedbackStrength = .full

    /// Backward-compatible master toggle synced with `strength`.
    public static var isEnabled: Bool {
        get { strength != .off }
        set {
            if newValue {
                if strength == .off { strength = .full }
            } else {
                strength = .off
            }
        }
    }

    private static var lastScrubTickAt: TimeInterval = 0
    private static var lastRevolverTickAt: TimeInterval = 0
    private static var lastBoundaryAt: TimeInterval = 0
    private static var lastStampAt: TimeInterval = 0
    private static var lastDeleteAt: TimeInterval = 0
    private static var lastDragLiftAt: TimeInterval = 0
    /// Cross-channel Taptic arbitration timestamp: suppresses low-priority ticks (`scrubTick`, `revolverDetent`)
    /// for 40ms immediately following a decisive action pulse so the single physical motor never double-buzzes.
    private static var lastHighPriorityPulseAt: TimeInterval = 0

    /// Crisp Swiss-watch / revolver chamber click fired as each capsule snaps through center.
    /// 18ms Taptic cooldown + 40ms high-priority yield prevents hover jitter or action collisions from saturating the motor.
    public static func scrubTick() {
        guard strength == .full else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastHighPriorityPulseAt) >= 0.040 else { return }
        guard (now - lastScrubTickAt) >= 0.018 else { return }
        lastScrubTickAt = now
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Dedicated high-definition Force Touch detent for Revolver trackpad scrolling.
    /// Uses `.levelChange` with a 28ms Taptic cooldown + 40ms high-priority yield so scrolling never smears confirm pulses.
    public static func revolverDetent() {
        guard strength == .full else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastHighPriorityPulseAt) >= 0.040 else { return }
        guard (now - lastRevolverTickAt) >= 0.028 else { return }
        lastRevolverTickAt = now
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// Subtle elastic stop thud when reaching the first/last clip or an opacity floor/ceiling.
    public static func boundaryStop() {
        guard strength != .off else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastBoundaryAt) >= 0.35 else { return }
        lastBoundaryAt = now
        lastHighPriorityPulseAt = now
        let pattern: NSHapticFeedbackManager.FeedbackPattern = (strength == .subtle) ? .alignment : .generic
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Decisive tactile stamp pulse fired when committing / firing the center capsule or confirming an action.
    /// 45ms anti-collision cooldown prevents cross-layer handoffs (e.g. Revolver commit -> clipboard dispatch) from double-buzzing.
    public static func stampConfirm() {
        guard strength != .off else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastStampAt) >= 0.045 else { return }
        lastStampAt = now
        lastHighPriorityPulseAt = now
        let pattern: NSHapticFeedbackManager.FeedbackPattern = (strength == .subtle) ? .alignment : .levelChange
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Crisp mechanical pulse when deleting/dismissing a clip with Thanos Snap, toss-to-dismiss, or Trash actions.
    /// 45ms anti-collision cooldown prevents stacked delete pulses.
    public static func deleteSnap() {
        guard strength != .off else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastDeleteAt) >= 0.045 else { return }
        lastDeleteAt = now
        lastHighPriorityPulseAt = now
        let pattern: NSHapticFeedbackManager.FeedbackPattern = (strength == .subtle) ? .alignment : .generic
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Gentlemanly, feather-light tactile detent fired when a clip card lifts off into a drag session or arms Drag-to-Air.
    /// 45ms anti-collision cooldown prevents duplicate pulses during rapid drag handoffs.
    public static func dragLift() {
        guard strength != .off else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastDragLiftAt) >= 0.045 else { return }
        lastDragLiftAt = now
        lastHighPriorityPulseAt = now
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Crisp magnetic detent fired when the floating stage locks onto the screen's horizontal center axis.
    /// 120ms anti-jitter cooldown prevents buzzing when hovering near the snap boundary.
    public static func alignmentSnap() {
        guard strength != .off else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastBoundaryAt) >= 0.12 else { return }
        lastBoundaryAt = now
        lastHighPriorityPulseAt = now
        let pattern: NSHapticFeedbackManager.FeedbackPattern = (strength == .subtle) ? .alignment : .levelChange
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Fires an immediate preview pulse when the user selects a strength level in Settings (bypasses cooldowns).
    public static func playPreview(for level: HapticFeedbackStrength) {
        switch level {
        case .off:
            return
        case .subtle:
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        case .full:
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }
}
