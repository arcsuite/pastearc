import Foundation

/// Explicit lifecycle phase for the Revolver (Cursor Quick Paste) controller,
/// replacing scattered boolean flags (`isAppeared`, `isStamping`, `pendingDeleteClipID`, `isQuickMorphStripOpen`).
public enum RevolverPhase: Equatable, Sendable {
    case idle
    case presenting
    case visible
    case confirmingDelete(clipID: UUID)
    case quickMorphOpen
    case stamping
    case hiding
}

/// Pure, unit-testable state machine governing Revolver lifecycle transitions, generation-guarded
/// async hide/appear barriers, and mutation sync re-entrancy protection.
public struct RevolverStateMachine: Equatable, Sendable {
    public private(set) var phase: RevolverPhase = .idle
    public private(set) var sessionGeneration: UInt64 = 0
    public private(set) var isSyncMuted: Bool = false

    public init() {}

    public var isPresentingOrVisible: Bool {
        switch phase {
        case .presenting, .visible, .confirmingDelete, .quickMorphOpen:
            return true
        case .idle, .stamping, .hiding:
            return false
        }
    }

    public var isInteractive: Bool {
        switch phase {
        case .presenting, .visible, .confirmingDelete, .quickMorphOpen:
            return true
        case .idle, .stamping, .hiding:
            return false
        }
    }

    public var isStamping: Bool {
        phase == .stamping
    }

    public var pendingDeleteClipID: UUID? {
        if case .confirmingDelete(let id) = phase { return id }
        return nil
    }

    public var isQuickMorphOpen: Bool {
        phase == .quickMorphOpen
    }

    /// Starts a new Revolver presentation session and invalidates any in-flight `hiding` or `presenting` callbacks.
    @discardableResult
    public mutating func beginShow() -> UInt64 {
        sessionGeneration &+= 1
        phase = .presenting
        isSyncMuted = false
        return sessionGeneration
    }

    /// Completes transition from `.presenting` to `.visible` strictly for the matching session generation.
    @discardableResult
    public mutating func markAppeared(generation: UInt64) -> Bool {
        guard generation == sessionGeneration, phase == .presenting else { return false }
        phase = .visible
        return true
    }

    @discardableResult
    public mutating func armDelete(clipID: UUID) -> Bool {
        guard isInteractive else { return false }
        phase = .confirmingDelete(clipID: clipID)
        return true
    }

    public mutating func cancelDelete() {
        if case .confirmingDelete = phase {
            phase = .visible
        }
    }

    @discardableResult
    public mutating func toggleQuickMorph() -> Bool {
        switch phase {
        case .visible, .presenting, .confirmingDelete:
            phase = .quickMorphOpen
            return true
        case .quickMorphOpen:
            phase = .visible
            return false
        case .idle, .stamping, .hiding:
            return false
        }
    }

    /// Enters `.stamping` (copy + focus handoff + paste) and returns the active session generation.
    @discardableResult
    public mutating func beginStamp() -> UInt64 {
        phase = .stamping
        return sessionGeneration
    }

    /// Begins hiding Revolver and advances `sessionGeneration` so any stale appear/hide tasks become no-ops.
    @discardableResult
    public mutating func beginHide(animated: Bool) -> UInt64 {
        sessionGeneration &+= 1
        isSyncMuted = false
        phase = animated ? .hiding : .idle
        return sessionGeneration
    }

    /// Finalizes an animated hide strictly if no newer `beginShow()` occurred during the fade-out window.
    @discardableResult
    public mutating func finalizeHide(generation: UInt64) -> Bool {
        guard generation == sessionGeneration, phase == .hiding else { return false }
        phase = .idle
        return true
    }

    /// Mutes re-entrant `syncItems` notifications while Revolver is synchronously committing a local delete or undo.
    public mutating func beginMutationSyncGuard() {
        isSyncMuted = true
    }

    public mutating func endMutationSyncGuard() {
        isSyncMuted = false
    }
}

/// Platform-agnostic modifier mask for Revolver keyboard routing (shared by CGEventTap and local NSEvent fallback).
public struct RevolverKeyModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = RevolverKeyModifiers(rawValue: 1 << 0)
    public static let shift   = RevolverKeyModifiers(rawValue: 1 << 1)
    public static let option  = RevolverKeyModifiers(rawValue: 1 << 2)
    public static let control = RevolverKeyModifiers(rawValue: 1 << 3)
}

/// Semantic commands routed from keyboard events while Revolver is visible.
public enum RevolverKeyCommand: Equatable, Sendable {
    case stepUp
    case stepDown
    case commit(asPlainText: Bool)
    case escape
    case cycleForward
    case openFullStage
    case pinToAir
    case togglePin
    case togglePinnedFilter
    case armDelete
    case undoDelete
    case toggleQuickMorph
    case quickJumpAndCommit(index: Int)
}

/// Pure, layout-aware keyboard command router for Revolver.
/// - Respects layout-resolved `zKeyCode` and `fKeyCode` (AZERTY, QWERTZ, Dvorak, Colemak, Persian/Arabic ANSI fallback).
/// - Never hijacks `⌘Z` when Revolver has no deleted clips in its undo stack (passes through to the target app).
/// - Leaves Left/Right arrows and normal typing keys untouched so the user can nudge their live caret.
public enum RevolverKeyRouter {
    private static let numberRowKeyCodes: [UInt16: Int] = [
        18: 0, // 1
        19: 1, // 2
        20: 2, // 3
        21: 3, // 4
        23: 4, // 5
        22: 5, // 6
        26: 6, // 7
        28: 7, // 8
        25: 8  // 9
    ]

    public static func route(
        keyCode: UInt16,
        modifiers: RevolverKeyModifiers,
        hasUndoHistory: Bool,
        zKeyCode: UInt16 = 6,
        fKeyCode: UInt16 = 3,
        pKeyCode: UInt16 = 35
    ) -> RevolverKeyCommand? {
        if modifiers.isEmpty {
            switch keyCode {
            case 126: return .stepUp
            case 125: return .stepDown
            case 36, 76: return .commit(asPlainText: false)
            case 53: return .escape
            case 48: return .cycleForward
            default: return nil
            }
        }

        if modifiers == .shift {
            if keyCode == 36 || keyCode == 76 {
                return .commit(asPlainText: true)
            }
            if keyCode == 48 {
                return .togglePinnedFilter
            }
            return nil
        }

        if modifiers == .option {
            if keyCode == 49 {
                return .toggleQuickMorph
            }
            return nil
        }

        if modifiers == [.command, .shift] {
            if keyCode == pKeyCode {
                return .pinToAir
            }
            return nil
        }

        if modifiers == .command {
            if keyCode == fKeyCode {
                return .openFullStage
            }
            if keyCode == pKeyCode {
                return .togglePin
            }
            if keyCode == 51 {
                return .armDelete
            }
            if keyCode == zKeyCode {
                // Zero hijacking: only consume ⌘Z when Revolver actually has a deleted clip to restore.
                return hasUndoHistory ? .undoDelete : nil
            }
            if let quickIndex = numberRowKeyCodes[keyCode] {
                return .quickJumpAndCommit(index: quickIndex)
            }
        }

        return nil
    }
}

/// Precision scroll & momentum-inertia policy preventing accidental auto-paste on trackpad coasting or opening jitter.
public enum RevolverScrollPolicy {
    /// Minimum dwell time after Revolver opens before Command-scrubbing can arm release-to-paste.
    public static let openGraceInterval: TimeInterval = 0.12
    /// Minimum dwell time to ignore pure residual momentum inertia carried over from the app behind Revolver.
    public static let residualMomentumGraceInterval: TimeInterval = 0.15

    /// Returns `true` when an incoming scroll event is pure residual momentum inertia right after Revolver opens.
    public static func shouldIgnoreResidualMomentum(
        isMomentumPhase: Bool,
        isActiveGesturePhase: Bool,
        elapsedSinceShow: TimeInterval
    ) -> Bool {
        isMomentumPhase && !isActiveGesturePhase && elapsedSinceShow < residualMomentumGraceInterval
    }

    /// Arms `didScrubWhileHoldingCommand` ONLY when the user actively holds `⌘` (not momentum coasting),
    /// past the 120ms opening grace window, AND actually crossed into a different chamber.
    public static func shouldArmCommandReleaseCommit(
        isCommandHeld: Bool,
        isMomentumPhase: Bool,
        elapsedSinceShow: TimeInterval,
        didStepChamber: Bool
    ) -> Bool {
        guard isCommandHeld, !isMomentumPhase else { return false }
        guard elapsedSinceShow >= openGraceInterval else { return false }
        return didStepChamber
    }
}

/// Lifecycle policy governing automatic dismissal when the user switches away from the anchored app.
public enum RevolverLifecyclePolicy {
    public static let activationGraceInterval: TimeInterval = 0.15

    /// Returns `true` when an unrelated external application became active after the opening grace period,
    /// ensuring Revolver never floats orphaned over the wrong app after `⌘Tab` or Dock switches.
    public static func shouldDismissOnAppActivation(
        activatedPID: Int32,
        ownPID: Int32,
        targetPID: Int32?,
        elapsedSinceShow: TimeInterval
    ) -> Bool {
        guard activatedPID != ownPID else { return false }
        if let targetPID, activatedPID == targetPID { return false }
        guard elapsedSinceShow >= activationGraceInterval else { return false }
        return true
    }
}

/// User-selectable display mode for the Gentlemanly Outer-Lip Inline Text-Box Hook.
public enum InlineTextHookMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case smart = "smart"
    case emptyFieldsOnly = "emptyFieldsOnly"
    case off = "off"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smart: return "Smart"
        case .emptyFieldsOnly: return "Empty Fields Only"
        case .off: return "Off"
        }
    }

    public var subtitle: String {
        switch self {
        case .smart: return "Shows a subtle outer-lip notch on active text boxes; fades while typing or scrolling."
        case .emptyFieldsOnly: return "Appears only when the focused text box is empty."
        case .off: return "Disable the inline text-box notch (Revolver remains accessible via shortcut)."
        }
    }
}

/// Pure snapshot of a focused text box evaluated by `InlineTextHookPolicy`.
public struct InlineTextHookContext: Equatable, Sendable {
    public let bundleIdentifier: String?
    public let role: String?
    public let subrole: String?
    public let isEditable: Bool
    public let isSecureInputEnabled: Bool
    public let textLength: Int
    public let elementFrame: CGRect
    public let isRTL: Bool
    public let screenFrames: [CGRect]

    public init(
        bundleIdentifier: String?,
        role: String?,
        subrole: String?,
        isEditable: Bool,
        isSecureInputEnabled: Bool,
        textLength: Int,
        elementFrame: CGRect,
        isRTL: Bool,
        screenFrames: [CGRect]
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.role = role
        self.subrole = subrole
        self.isEditable = isEditable
        self.isSecureInputEnabled = isSecureInputEnabled
        self.textLength = textLength
        self.elementFrame = elementFrame
        self.isRTL = isRTL
        self.screenFrames = screenFrames
    }
}

/// Pure outer-lip placement result for the Inline Text-Box Micro-Notch (AppKit bottom-left coordinates).
public struct OuterLipPlacement: Equatable, Sendable {
    public enum DockEdge: Equatable, Sendable {
        /// Notch sits cleanly outside the bottom border of the text box.
        case bottomOuterLip
        /// Notch flips cleanly outside the top border when near the bottom edge of the display.
        case topOuterLip
    }

    public let origin: CGPoint
    public let dockEdge: DockEdge
    public let notchSize: CGSize

    public init(origin: CGPoint, dockEdge: DockEdge, notchSize: CGSize) {
        self.origin = origin
        self.dockEdge = dockEdge
        self.notchSize = notchSize
    }
}

/// Strict security, exclusion, and outer-lip geometry policy for the Inline Text-Box Hook.
public enum InlineTextHookPolicy {
    public static let minFieldWidth: CGFloat = 90
    public static let minFieldHeight: CGFloat = 18

    /// Terminals, password managers, and security-critical apps where the inline hook NEVER appears.
    public static let defaultExcludedBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
        "io.alacritty",
        "com.mitchellh.ghostty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "org.tabby",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "com.lastpass.LastPass",
        "com.dashlane.Dashlane",
        "org.keepassxc.keepassxc",
        "me.proton.pass.electron",
        "in.sinew.Enpass-Desktop",
        "com.keepersecurity.passwordmanager",
        "com.apple.SecurityAgent",
        "com.apple.LocalAuthentication.UIAgent",
        "com.apple.loginwindow",
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.ScreenSaver.Engine",
        "com.apple.screencaptureui"
    ]

    public static func shouldShowHook(
        mode: InlineTextHookMode,
        context: InlineTextHookContext,
        privacyExcludedBundleIDs: Set<String>,
        hookMutedBundleIDs: Set<String>,
        ownBundleID: String? = nil,
        hasClips: Bool,
        isAnyPasteArcSurfaceVisible: Bool
    ) -> Bool {
        guard mode != .off, hasClips, !isAnyPasteArcSurfaceVisible else { return false }
        guard !context.isSecureInputEnabled else { return false }
        if context.subrole == "AXSecureTextField" || context.role == "AXSecureTextField" {
            return false
        }
        if let bundleID = context.bundleIdentifier, !bundleID.isEmpty {
            if bundleID == ownBundleID { return false }
            if defaultExcludedBundleIDs.contains(bundleID) { return false }
            if privacyExcludedBundleIDs.contains(bundleID) { return false }
            if hookMutedBundleIDs.contains(bundleID) { return false }
        }
        guard context.isEditable else { return false }
        guard !context.elementFrame.isNull, !context.elementFrame.isInfinite else { return false }
        guard context.elementFrame.width >= minFieldWidth,
              context.elementFrame.height >= minFieldHeight else {
            return false
        }
        if !context.screenFrames.isEmpty {
            let intersectsAnyScreen = context.screenFrames.contains { frame in
                frame.insetBy(dx: -16, dy: -16).intersects(context.elementFrame)
            }
            guard intersectsAnyScreen else { return false }
        }
        if mode == .emptyFieldsOnly, context.textLength > 0 {
            return false
        }
        return true
    }

    /// Computes outer-lip placement strictly outside the text box border so it NEVER collides with
    /// inner Send buttons, 1Password icons, Grammarly badges, or clear buttons.
    /// When `enclosingWindowFrame` is provided and the text box sits near the bottom of its app window
    /// (typical of chat/AI/composer bars with Send/Attach toolbars underneath), automatically flips to
    /// `.topOuterLip` when room exists above the field so it never sits over or under bottom toolbars.
    public static func computeOuterLipPlacement(
        elementFrame: CGRect,
        isRTL: Bool,
        notchSize: CGSize,
        visibleFrame: CGRect,
        horizontalInset: CGFloat = 14,
        verticalGap: CGFloat = 2,
        enclosingWindowFrame: CGRect? = nil
    ) -> OuterLipPlacement {
        let margin: CGFloat = 8
        let rawX: CGFloat = isRTL
            ? (elementFrame.minX + horizontalInset)
            : (elementFrame.maxX - horizontalInset - notchSize.width)
        let clampedX = min(
            max(rawX, visibleFrame.minX + margin),
            max(visibleFrame.minX + margin, visibleFrame.maxX - notchSize.width - margin)
        )

        let bottomLipY = elementFrame.minY - notchSize.height - verticalGap
        let topLipY = elementFrame.maxY + verticalGap
        let hasTopRoom = (topLipY + notchSize.height <= visibleFrame.maxY - margin)
        let hasBottomRoom = (bottomLipY >= visibleFrame.minY + margin)

        // If the text box sits near the bottom edge of its enclosing app window (within ~76pt),
        // apps almost always place Send/Attach/Formatting buttons directly below the field.
        // Flip cleanly to `.topOuterLip` when space above is available.
        let nearWindowBottom: Bool = {
            guard let winFrame = enclosingWindowFrame else { return false }
            let bottomClearanceInWindow = elementFrame.minY - winFrame.minY
            return bottomClearanceInWindow < (notchSize.height + verticalGap + 52)
        }()

        let originY: CGFloat
        let edge: OuterLipPlacement.DockEdge
        if nearWindowBottom && hasTopRoom {
            originY = topLipY
            edge = .topOuterLip
        } else if hasBottomRoom {
            originY = bottomLipY
            edge = .bottomOuterLip
        } else if hasTopRoom {
            originY = topLipY
            edge = .topOuterLip
        } else {
            originY = min(
                max(bottomLipY, visibleFrame.minY + margin),
                max(visibleFrame.minY + margin, visibleFrame.maxY - notchSize.height - margin)
            )
            edge = .bottomOuterLip
        }

        return OuterLipPlacement(
            origin: CGPoint(x: clampedX, y: originY),
            dockEdge: edge,
            notchSize: notchSize
        )
    }
}



