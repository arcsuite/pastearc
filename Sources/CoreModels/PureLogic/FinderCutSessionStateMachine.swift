import Foundation

/// Screen anchor positions for the Finder Cut floating Liquid Glass capsule.
public enum FinderCutHUDPosition: String, CaseIterable, Codable, Sendable {
    case topLeft
    case topCenter
    case topRight
    case bottomLeft
    case bottomCenter
    case bottomRight

    public var displayName: String {
        switch self {
        case .topLeft: return "Top Left"
        case .topCenter: return "Top Center"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomCenter: return "Bottom Center"
        case .bottomRight: return "Bottom Right"
        }
    }
}

/// Visual size presets for the Finder Cut floating Liquid Glass capsule.
public enum FinderCutHUDSize: String, CaseIterable, Codable, Sendable {
    case micro
    case compact
    case standard

    public var displayName: String {
        switch self {
        case .micro: return "Micro"
        case .compact: return "Compact"
        case .standard: return "Standard"
        }
    }
}

/// Resolved semantic intent of a keyboard shortcut inside Finder, supporting both physical keycodes
/// (so non-Latin layouts like Persian/Arabic/Russian work seamlessly) and Latin remapped layouts (Dvorak/Colemak).
public enum FinderCutKeyIntent: Equatable, Sendable {
    case cut
    case copy
    case paste
    case escape
    case other
}

/// Pure geometry helper for placing the Finder Cut capsule at any of the 6 screen anchors.
public enum FinderCutHUDLayout: Sendable {
    public static func origin(
        in visibleFrame: CGRect,
        panelSize: CGSize,
        position: FinderCutHUDPosition,
        horizontalMargin: CGFloat = 24,
        verticalMargin: CGFloat = 26
    ) -> CGPoint {
        let x: CGFloat
        switch position {
        case .topLeft, .bottomLeft:
            x = visibleFrame.minX + horizontalMargin
        case .topCenter, .bottomCenter:
            x = visibleFrame.midX - panelSize.width / 2.0
        case .topRight, .bottomRight:
            x = visibleFrame.maxX - panelSize.width - horizontalMargin
        }

        let y: CGFloat
        switch position {
        case .topLeft, .topCenter, .topRight:
            y = visibleFrame.maxY - panelSize.height - verticalMargin
        case .bottomLeft, .bottomCenter, .bottomRight:
            y = visibleFrame.minY + verticalMargin
        }

        let clampedX = min(max(x, visibleFrame.minX + 8), max(visibleFrame.minX + 8, visibleFrame.maxX - panelSize.width - 8))
        let clampedY = min(max(y, visibleFrame.minY + 8), max(visibleFrame.minY + 8, visibleFrame.maxY - panelSize.height - 8))
        return CGPoint(x: round(clampedX), y: round(clampedY))
    }
}

/// Pure, unit-testable policy governing native Finder Cut (`⌘X` → `⌘V` Move) interception.
/// Guarantees zero conflict with text editing (renaming files, Finder search bar), auxiliary Finder
/// sheets/dialogs (Get Info, Go to Folder, Quick Look), non-Finder apps, synthetic events, and PasteArc overlays.
public enum FinderCutPolicy: Sendable {
    public static let finderBundleID = "com.apple.finder"
    /// Default auto-expiration window (10 minutes) preventing accidental stale moves long after cutting.
    public static let defaultExpirationSeconds: TimeInterval = 600

    public static let keyCodeX: Int64 = 7
    public static let keyCodeC: Int64 = 8
    public static let keyCodeV: Int64 = 9
    public static let keyCodeEscape: Int64 = 53

    /// Accessibility roles where `⌘X` / `⌘V` / `Esc` MUST pass through untouched for normal text editing.
    public static let textEditingRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField",
        "AXWebArea"
    ]

    /// Accessibility subroles that indicate editable text or secure fields.
    public static let textEditingSubroles: Set<String> = [
        "AXSearchField",
        "AXSecureTextField"
    ]

    /// Finder auxiliary window subroles (Get Info, Go to Folder, Connect to Server, Quick Look, sheets)
    /// where `⌘X` / `⌘V` must NEVER be hijacked.
    public static let bypassedWindowSubroles: Set<String> = [
        "AXDialog",
        "AXSystemDialog",
        "AXSheet",
        "AXFloatingWindow",
        "AXSystemFloatingWindow"
    ]

    /// Finder container roles that support deterministic empty-selection pre-checks.
    /// Excludes `AXBrowser` (Column View) where top-level AXSelectedRows can report empty even with an active selection.
    public static let selectableContainerRoles: Set<String> = [
        "AXOutline",
        "AXList",
        "AXTable",
        "AXIconView"
    ]

    public static func isFinderBundleID(_ bundleID: String?) -> Bool {
        bundleID == finderBundleID
    }

    public static func isTextEditingRole(_ role: String?, subrole: String?) -> Bool {
        if let role, textEditingRoles.contains(role) {
            return true
        }
        if let subrole, textEditingSubroles.contains(subrole) {
            return true
        }
        return false
    }

    /// Returns `true` when the focused Finder window is an auxiliary panel/dialog/sheet (Get Info,
    /// Go to Folder, Connect to Server, Quick Look) rather than a standard Finder browser window.
    public static func isBypassedFinderWindow(role: String?, subrole: String?) -> Bool {
        if role == "AXSheet" {
            return true
        }
        if let subrole, bypassedWindowSubroles.contains(subrole) {
            return true
        }
        return false
    }

    /// Returns `true` when all cut source URLs already reside directly inside `destinationFolderURL`.
    /// Prevents consuming a pending Cut session or showing a false "Moving…" HUD on an accidental same-folder `⌘V`.
    public static func isSameDestinationFolder(sourceURLs: [URL], destinationFolderURL: URL?) -> Bool {
        guard !sourceURLs.isEmpty, let dest = destinationFolderURL else { return false }
        let normalizedDest = dest.standardizedFileURL.resolvingSymlinksInPath().path
        return sourceURLs.allSatisfy { url in
            let parentPath = url.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path
            return parentPath == normalizedDest
        }
    }

    /// Resolves key intent cleanly across QWERTY, non-Latin (Persian/Arabic/Russian via physical keycode),
    /// and Latin remapped layouts (Dvorak/Colemak via lowercase ASCII letter when present).
    public static func resolveKeyIntent(keyCode: Int64, lowercaseLatinChar: Character?) -> FinderCutKeyIntent {
        if keyCode == keyCodeEscape {
            return .escape
        }
        if let ch = lowercaseLatinChar, ch.isASCII && ch.isLetter {
            switch ch {
            case "x": return .cut
            case "c": return .copy
            case "v": return .paste
            default: return .other
            }
        }
        switch keyCode {
        case keyCodeX: return .cut
        case keyCodeC: return .copy
        case keyCodeV: return .paste
        default: return .other
        }
    }

    public static func shouldInterceptCut(
        isEnabled: Bool,
        isFinderFrontmost: Bool,
        isEditingText: Bool,
        isBypassedWindow: Bool = false,
        isSyntheticEvent: Bool,
        isAnyPasteArcSurfaceVisible: Bool
    ) -> Bool {
        isEnabled
            && isFinderFrontmost
            && !isEditingText
            && !isBypassedWindow
            && !isSyntheticEvent
            && !isAnyPasteArcSurfaceVisible
    }

    public static func shouldInterceptPaste(
        isEnabled: Bool,
        isFinderFrontmost: Bool,
        isEditingText: Bool,
        isBypassedWindow: Bool = false,
        isSyntheticEvent: Bool,
        isAnyPasteArcSurfaceVisible: Bool,
        isPasteSequenceHijacking: Bool,
        hasActiveCut: Bool,
        currentChangeCount: Int,
        cutChangeCount: Int?
    ) -> Bool {
        guard isEnabled,
              isFinderFrontmost,
              !isEditingText,
              !isBypassedWindow,
              !isSyntheticEvent,
              !isAnyPasteArcSurfaceVisible,
              !isPasteSequenceHijacking,
              hasActiveCut,
              let cutChangeCount else {
            return false
        }
        return currentChangeCount == cutChangeCount
    }

    public static func shouldCancelOnEscape(
        isEnabled: Bool,
        cancelOnEscapeEnabled: Bool,
        isFinderFrontmost: Bool,
        isEditingText: Bool,
        isAnyPasteArcSurfaceVisible: Bool = false,
        hasActiveCut: Bool
    ) -> Bool {
        isEnabled
            && cancelOnEscapeEnabled
            && isFinderFrontmost
            && !isEditingText
            && !isAnyPasteArcSurfaceVisible
            && hasActiveCut
    }

    /// Returns `true` when pressing `⌘C` in Finder should immediately disarm any pending Cut (0ms lag).
    public static func shouldCancelOnCopy(
        isEnabled: Bool,
        isFinderFrontmost: Bool,
        isEditingText: Bool,
        isAnyPasteArcSurfaceVisible: Bool = false,
        hasActiveCut: Bool
    ) -> Bool {
        isEnabled
            && isFinderFrontmost
            && !isEditingText
            && !isAnyPasteArcSurfaceVisible
            && hasActiveCut
    }

    /// Formats a compact, human-readable Cut badge label (e.g. `"Report.pdf"` or `"3 items"`).
    public static func formatCutLabel(itemCount: Int, firstItemName: String?) -> String {
        if itemCount <= 1, let raw = firstItemName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if raw.count > 26 {
                return String(raw.prefix(25)) + "…"
            }
            return raw
        }
        return itemCount == 1 ? "1 item" : "\(itemCount) items"
    }
}

/// Explicit lifecycle phase for native Finder Cut (`⌘X` → `⌘V` Move).
public enum FinderCutPhase: Equatable, Sendable {
    case idle
    case awaitingCopyChange(baselineChangeCount: Int, startedAt: Date)
    case cutActive(changeCount: Int, itemCount: Int, displayLabel: String, startedAt: Date)
}

/// Pure, deterministic state machine for native Finder Cut (`⌘X` → `⌘V` Move).
/// Never touches the filesystem directly — coordinates `⌘X` → `⌘C` capture and `⌘V` → `⌥⌘V` native Finder Move.
public struct FinderCutSessionStateMachine: Equatable, Sendable {
    public private(set) var phase: FinderCutPhase = .idle
    /// Bounded ring of recent cut changeCounts to suppress from clipboard history (prevents double-cut race leaks).
    public private(set) var suppressedHistoryChangeCounts: [Int] = []
    /// Baseline change count while awaiting Finder's `⌘C` write (used to suppress immediate capture race).
    public private(set) var awaitingSuppressionBaseline: Int? = nil

    public init() {}

    public var hasActiveCut: Bool {
        if case .cutActive = phase { return true }
        return false
    }

    public var isAwaitingCapture: Bool {
        if case .awaitingCopyChange = phase { return true }
        return false
    }

    public var awaitingBaselineChangeCount: Int? {
        if case .awaitingCopyChange(let baseline, _) = phase { return baseline }
        return nil
    }

    public var activeCutChangeCount: Int? {
        if case .cutActive(let count, _, _, _) = phase { return count }
        return nil
    }

    public var activeCutLabel: String? {
        if case .cutActive(_, _, let label, _) = phase { return label }
        return nil
    }

    public var activeCutItemCount: Int {
        if case .cutActive(_, let count, _, _) = phase { return count }
        return 0
    }

    private mutating func recordSuppressedChangeCount(_ count: Int) {
        if !suppressedHistoryChangeCounts.contains(count) {
            suppressedHistoryChangeCounts.append(count)
            if suppressedHistoryChangeCounts.count > 8 {
                suppressedHistoryChangeCounts.removeFirst(suppressedHistoryChangeCounts.count - 8)
            }
        }
    }

    public mutating func beginCut(baselineChangeCount: Int, skipHistory: Bool, now: Date = Date()) {
        phase = .awaitingCopyChange(baselineChangeCount: baselineChangeCount, startedAt: now)
        // Preserve recent suppressedHistoryChangeCounts so rapid back-to-back Cmd+X presses never leak prior cuts.
        awaitingSuppressionBaseline = skipHistory ? baselineChangeCount : nil
    }

    @discardableResult
    public mutating func confirmCutCaptured(
        changeCount: Int,
        itemCount: Int,
        firstItemName: String?,
        skipHistory: Bool,
        now: Date = Date()
    ) -> Bool {
        guard case .awaitingCopyChange(let baseline, _) = phase,
              changeCount != baseline,
              itemCount > 0 else {
            return false
        }
        let label = FinderCutPolicy.formatCutLabel(itemCount: itemCount, firstItemName: firstItemName)
        phase = .cutActive(changeCount: changeCount, itemCount: itemCount, displayLabel: label, startedAt: now)
        awaitingSuppressionBaseline = nil
        if skipHistory {
            recordSuppressedChangeCount(changeCount)
        }
        return true
    }

    public mutating func finishAwaitingWithoutCapture() {
        if case .awaitingCopyChange = phase {
            phase = .idle
            awaitingSuppressionBaseline = nil
        }
    }

    /// Invalidates an active cut session if the user copied something else (`⌘C` anywhere on macOS).
    @discardableResult
    public mutating func invalidateIfPasteboardChanged(currentChangeCount: Int) -> Bool {
        guard case .cutActive(let cutCount, _, _, _) = phase else { return false }
        if currentChangeCount != cutCount {
            phase = .idle
            return true
        }
        return false
    }

    /// Invalidates an active cut session if it has exceeded the stale-cut TTL window.
    @discardableResult
    public mutating func invalidateIfExpired(
        now: Date = Date(),
        maxAgeSeconds: TimeInterval = FinderCutPolicy.defaultExpirationSeconds
    ) -> Bool {
        guard maxAgeSeconds > 0,
              case .cutActive(_, _, _, let startedAt) = phase else { return false }
        if now.timeIntervalSince(startedAt) >= maxAgeSeconds {
            phase = .idle
            awaitingSuppressionBaseline = nil
            return true
        }
        return false
    }

    /// Consumes the active cut session when the user presses `⌘V` in Finder.
    /// Returns `true` if `⌘V` should be translated into native Finder `⌥⌘V` (Move Item Here).
    @discardableResult
    public mutating func consumeForMove(
        currentChangeCount: Int,
        now: Date = Date(),
        maxAgeSeconds: TimeInterval = FinderCutPolicy.defaultExpirationSeconds
    ) -> Bool {
        if invalidateIfExpired(now: now, maxAgeSeconds: maxAgeSeconds) {
            return false
        }
        guard case .cutActive(let cutCount, _, _, _) = phase,
              currentChangeCount == cutCount else {
            if case .cutActive = phase {
                phase = .idle
            }
            return false
        }
        phase = .idle
        return true
    }

    public mutating func cancel() {
        phase = .idle
        awaitingSuppressionBaseline = nil
    }

    /// Returns `true` when `PasteboardMonitor` observes a changeCount produced by a Finder Cut `⌘X`
    /// and the user has enabled "Skip Cut-Only Files in History".
    public func shouldSuppressHistoryCapture(changeCount: Int, skipHistoryEnabled: Bool) -> Bool {
        guard skipHistoryEnabled else { return false }
        if suppressedHistoryChangeCounts.contains(changeCount) {
            return true
        }
        if let baseline = awaitingSuppressionBaseline, changeCount == baseline + 1 {
            return true
        }
        return false
    }
}
