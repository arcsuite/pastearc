import Foundation

/// Configurable hold-key for Drag-to-Air (external drag from any macOS app + quick modifier click/drag inside PasteArc).
public enum AirDragHoldKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case control
    case shift
    case controlShift
    case aKey
    case disabled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .control: return "Control (⌃) — Recommended"
        case .shift: return "Shift (⇧)"
        case .controlShift: return "Control + Shift (⌃⇧)"
        case .aKey: return "Hold \"A\" Key (During Drag)"
        case .disabled: return "Disabled"
        }
    }

    public var shortBadge: String {
        switch self {
        case .control: return "⌃"
        case .shift: return "⇧"
        case .controlShift: return "⌃⇧"
        case .aKey: return "A"
        case .disabled: return "Off"
        }
    }
}

/// Controls how trackpad/mouse wheel scrolling interacts with opacity vs. scrollable long text inside Air Clips.
public enum AirScrollOpacityMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Automatically scrolls long overflowing text/code naturally; Option+Scroll or scrolling the top header
    /// adjusts opacity. On non-scrollable cards (images, colors, short text, collapsed pills), normal scroll adjusts opacity.
    case smartAuto
    /// Always requires holding Option (⌥) while scrolling to adjust opacity, reserving normal scroll for content everywhere.
    case optionScrollOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smartAuto: return "Smart (Auto)"
        case .optionScrollOnly: return "Always Option (⌥) + Scroll"
        }
    }
}

/// Persisted user configuration for PasteArc's **Pin to Air** (Tear-Off Floating Clips) feature.
/// Zero dependencies; strictly Codable & Sendable for cross-module SRP.
public struct AirClipConfiguration: Equatable, Codable, Sendable {
    public var isEnabled: Bool
    /// Default opacity of newly pinned floating cards (0.20 ... 1.0).
    public var defaultOpacity: Double
    /// Automatic visual opacity when Ghost Click-Through mode is active (0.15 ... 0.85).
    public var ghostModeOpacity: Double
    /// Scroll wheel / two-finger trackpad scroll over a floating card smoothly adjusts opacity.
    public var scrollToAdjustOpacity: Bool
    /// Smart routing between scrolling long text vs. adjusting opacity.
    public var scrollOpacityMode: AirScrollOpacityMode
    /// Double-clicking a floating card closes it smoothly without removing it from clipboard history.
    public var doubleClickToClose: Bool
    /// Briskly tossing / flicking a floating card dismisses it with momentum physics.
    public var tossToDismiss: Bool
    /// Dragging a clip outside the PasteArc stage and releasing over open space tears it off to Air.
    public var tearOffDragEnabled: Bool
    /// Hold key for dragging content from ANY macOS app directly to Air (and saving to PasteArc history).
    public var dragHoldKey: AirDragHoldKey
    /// Maximum simultaneous floating Air Clips to keep desktop memory & visual clutter bounded.
    public var maxConcurrentClips: Int

    public static let minOpacity: Double = 0.20
    public static let maxOpacity: Double = 1.00
    public static let minGhostOpacity: Double = 0.15
    public static let maxGhostOpacity: Double = 0.85

    public init(
        isEnabled: Bool = true,
        defaultOpacity: Double = 0.94,
        ghostModeOpacity: Double = 0.50,
        scrollToAdjustOpacity: Bool = true,
        scrollOpacityMode: AirScrollOpacityMode = .smartAuto,
        doubleClickToClose: Bool = true,
        tossToDismiss: Bool = true,
        tearOffDragEnabled: Bool = true,
        dragHoldKey: AirDragHoldKey = .control,
        maxConcurrentClips: Int = 8
    ) {
        self.isEnabled = isEnabled
        self.defaultOpacity = Self.clampOpacity(defaultOpacity)
        self.ghostModeOpacity = Self.clampGhostOpacity(ghostModeOpacity)
        self.scrollToAdjustOpacity = scrollToAdjustOpacity
        self.scrollOpacityMode = scrollOpacityMode
        self.doubleClickToClose = doubleClickToClose
        self.tossToDismiss = tossToDismiss
        self.tearOffDragEnabled = tearOffDragEnabled
        self.dragHoldKey = dragHoldKey
        self.maxConcurrentClips = max(1, min(16, maxConcurrentClips))
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case defaultOpacity
        case ghostModeOpacity
        case scrollToAdjustOpacity
        case scrollOpacityMode
        case doubleClickToClose
        case tossToDismiss
        case tearOffDragEnabled
        case dragHoldKey
        case maxConcurrentClips
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.defaultOpacity = Self.clampOpacity(try c.decodeIfPresent(Double.self, forKey: .defaultOpacity) ?? 0.94)
        self.ghostModeOpacity = Self.clampGhostOpacity(try c.decodeIfPresent(Double.self, forKey: .ghostModeOpacity) ?? 0.50)
        self.scrollToAdjustOpacity = try c.decodeIfPresent(Bool.self, forKey: .scrollToAdjustOpacity) ?? true
        self.scrollOpacityMode = try c.decodeIfPresent(AirScrollOpacityMode.self, forKey: .scrollOpacityMode) ?? .smartAuto
        self.doubleClickToClose = try c.decodeIfPresent(Bool.self, forKey: .doubleClickToClose) ?? true
        self.tossToDismiss = try c.decodeIfPresent(Bool.self, forKey: .tossToDismiss) ?? true
        self.tearOffDragEnabled = try c.decodeIfPresent(Bool.self, forKey: .tearOffDragEnabled) ?? true
        self.dragHoldKey = try c.decodeIfPresent(AirDragHoldKey.self, forKey: .dragHoldKey) ?? .control
        self.maxConcurrentClips = max(1, min(16, try c.decodeIfPresent(Int.self, forKey: .maxConcurrentClips) ?? 8))
    }

    public static func clampOpacity(_ value: Double) -> Double {
        min(maxOpacity, max(minOpacity, value))
    }

    public static func clampGhostOpacity(_ value: Double) -> Double {
        min(maxGhostOpacity, max(minGhostOpacity, value))
    }
}

/// Reason a floating Air Clip was dismissed (useful for animation selection & telemetry-free diagnostics).
public enum AirClipDismissReason: String, Sendable {
    case closeButton
    case doubleClick
    case tossGesture
    case keyboardShortcut
    case closeAll
    case capacityEvicted
    case secretExpired
}
