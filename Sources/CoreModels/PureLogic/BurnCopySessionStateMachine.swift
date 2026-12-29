import Foundation

/// Pure, layout-independent policy rules for PasteArc's Burn Copy (one-time copy & paste) feature.
/// Zero AppKit/UI dependencies so every guard is deterministically unit-testable.
public enum BurnCopyPolicy {
    /// Physical ANSI virtual key codes (layout-independent across English, Persian, Cyrillic, CJK, etc.).
    public static let keyCodeC: Int64 = 8
    public static let keyCodeV: Int64 = 9
    public static let keyCodeEscape: Int64 = 53

    /// Supported backup auto-burn durations (in seconds) exposed in Settings → Privacy.
    public static let supportedTimeoutSeconds: [Int] = [30, 45, 60]
    public static let defaultTimeoutSeconds: Int = 45

    /// Standard `nspasteboard.org` markers added without overwriting rich pasteboard formats.
    public static let transientPasteboardTypes: [String] = [
        "org.nspasteboard.TransientType",
        "org.nspasteboard.ConcealedType"
    ]

    public static func clampTimeoutSeconds(_ raw: Int) -> Int {
        if supportedTimeoutSeconds.contains(raw) {
            return raw
        }
        return supportedTimeoutSeconds.min(by: { abs($0 - raw) < abs($1 - raw) }) ?? defaultTimeoutSeconds
    }

    /// Recognizes native paste shortcuts (`⌘V` and `⌥⇧⌘V` Paste and Match Style) by physical keyCode
    /// so Persian and non-Latin keyboard layouts work identically to English.
    /// Deliberately excludes `⌃` combos (Revolver, Sequence, Plain-Text) and bare `⌥⌘V` (Finder Move).
    public static func isPasteKeyEvent(
        keyCode: Int64,
        hasCommand: Bool,
        hasControl: Bool,
        hasOption: Bool,
        hasShift: Bool
    ) -> Bool {
        guard keyCode == keyCodeV, hasCommand, !hasControl else { return false }
        let isPlainPaste = !hasOption && !hasShift
        let isPasteAndMatchStyle = hasOption && hasShift
        return isPlainPaste || isPasteAndMatchStyle
    }

    /// Determines whether an observed paste keystroke should consume and burn the active Burn Copy session.
    public static func shouldBurnOnPaste(
        isEnabled: Bool,
        isArmed: Bool,
        isAnyPasteArcSurfaceVisible: Bool,
        currentChangeCount: Int,
        armedChangeCount: Int?
    ) -> Bool {
        guard isEnabled, isArmed, !isAnyPasteArcSurfaceVisible, let armedChangeCount else {
            return false
        }
        return currentChangeCount == armedChangeCount
    }

    /// Determines whether pressing Escape should immediately burn & disarm the active Burn Copy session.
    public static func shouldCancelOnEscape(
        isArmed: Bool,
        isAnyPasteArcSurfaceVisible: Bool
    ) -> Bool {
        isArmed && !isAnyPasteArcSurfaceVisible
    }

    /// App-adaptive settle delay (in milliseconds) after `⌘V` before wiping `NSPasteboard.general`
    /// so slower Electron / Chromium / JetBrains / VM targets finish reading the pasteboard cleanly.
    public static func pasteSettleDelayMs(forBundleID bundleID: String?) -> Int {
        switch AppCompatibilityDefaults.pasteTimingProfile(forBundleID: bundleID) {
        case .nativeFast:
            return 180
        case .standard:
            return 190
        case .terminal:
            return 210
        case .chromiumElectron:
            return 260
        case .heavyIDEOrVM:
            return 320
        default:
            return 190
        }
    }
}

/// Deterministic state machine for Burn Copy (one-time copy & paste).
/// Guarantees:
/// - Zero leakage into clipboard history (suppression ring covers both raw capture and post-marker `changeCount`s).
/// - Zero accidental wipe of newer user clipboard content (`changeCount` must still match before clearing).
/// - Zero double-burn race on rapid `⌘V` presses.
public struct BurnCopySessionStateMachine: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case idle
        case awaitingCapture(baselineChangeCount: Int, startedAt: Date)
        case armed(changeCount: Int, armedAt: Date, expiresAt: Date)
        case burning(changeCount: Int)
    }

    public private(set) var phase: Phase = .idle
    private var suppressedChangeCounts: [Int] = []
    private static let maxSuppressedRingSize = 12

    public init() {}

    public var isAwaitingCapture: Bool {
        if case .awaitingCapture = phase { return true }
        return false
    }

    public var isArmed: Bool {
        if case .armed = phase { return true }
        return false
    }

    public var isBurning: Bool {
        if case .burning = phase { return true }
        return false
    }

    public var activeChangeCount: Int? {
        switch phase {
        case .armed(let changeCount, _, _), .burning(let changeCount):
            return changeCount
        case .idle, .awaitingCapture:
            return nil
        }
    }

    public var armedExpiresAt: Date? {
        if case .armed(_, _, let expiresAt) = phase {
            return expiresAt
        }
        return nil
    }

    public mutating func beginCapture(baselineChangeCount: Int, now: Date = Date()) {
        phase = .awaitingCapture(baselineChangeCount: baselineChangeCount, startedAt: now)
    }

    /// Records a changeCount in the zero-leakage suppression ring so `PasteboardMonitor`
    /// never ingests Burn Copy payloads even during rapid back-to-back captures or marker tagging.
    public mutating func recordSuppressedChangeCount(_ changeCount: Int) {
        if !suppressedChangeCounts.contains(changeCount) {
            suppressedChangeCounts.append(changeCount)
            if suppressedChangeCounts.count > Self.maxSuppressedRingSize {
                suppressedChangeCounts.removeFirst(suppressedChangeCounts.count - Self.maxSuppressedRingSize)
            }
        }
    }

    /// Transitions `awaitingCapture -> armed` once the target app wrote to `NSPasteboard`
    /// and Burn Copy added its transient/concealed markers.
    @discardableResult
    public mutating func confirmCaptured(
        rawCapturedChangeCount: Int,
        finalTaggedChangeCount: Int,
        timeoutSeconds: Int,
        now: Date = Date()
    ) -> Bool {
        guard case .awaitingCapture = phase else { return false }
        recordSuppressedChangeCount(rawCapturedChangeCount)
        recordSuppressedChangeCount(finalTaggedChangeCount)
        let clamped = BurnCopyPolicy.clampTimeoutSeconds(timeoutSeconds)
        phase = .armed(
            changeCount: finalTaggedChangeCount,
            armedAt: now,
            expiresAt: now.addingTimeInterval(TimeInterval(clamped))
        )
        return true
    }

    public mutating func finishAwaitingWithoutCapture() {
        if case .awaitingCapture = phase {
            phase = .idle
        }
    }

    /// Queried by `PasteboardMonitor` before reading any bytes from `NSPasteboard`.
    public func shouldSuppressHistoryCapture(changeCount: Int) -> Bool {
        if suppressedChangeCounts.contains(changeCount) {
            return true
        }
        switch phase {
        case .idle:
            return false
        case .awaitingCapture(let baseline, _):
            // Suppress the imminent synthetic ⌘C (baseline+1) and marker addTypes (baseline+2)
            return changeCount == baseline + 1 || changeCount == baseline + 2
        case .armed(let armedCount, _, _):
            return changeCount == armedCount
        case .burning(let burningCount):
            return changeCount == burningCount
        }
    }

    /// If another app or PasteArc feature wrote a newer item to the clipboard,
    /// disarm immediately and return `true` so the caller does NOT wipe the user's new clipboard item.
    @discardableResult
    public mutating func invalidateIfPasteboardChanged(currentChangeCount: Int) -> Bool {
        guard case .armed(let armedCount, _, _) = phase else { return false }
        guard currentChangeCount != armedCount else { return false }
        phase = .idle
        return true
    }

    /// Checks whether the backup timer has elapsed. Returns `true` if expired (caller should wipe clipboard if `changeCount` matches).
    @discardableResult
    public mutating func invalidateIfExpired(now: Date = Date()) -> Bool {
        guard case .armed(_, _, let expiresAt) = phase else { return false }
        guard now >= expiresAt else { return false }
        phase = .idle
        return true
    }

    /// Consumes the single allowed paste on `⌘V` and moves into `.burning` so a second `⌘V` cannot re-trigger.
    @discardableResult
    public mutating func beginBurnOnPaste(currentChangeCount: Int) -> Bool {
        guard case .armed(let armedCount, _, _) = phase, currentChangeCount == armedCount else {
            return false
        }
        phase = .burning(changeCount: armedCount)
        return true
    }

    /// Completes the delayed post-paste burn. Returns `true` ONLY when `currentChangeCount` still matches
    /// the burned session so a newer copy during the ~200ms settle window is never wiped.
    @discardableResult
    public mutating func finishBurn(currentChangeCount: Int) -> Bool {
        guard case .burning(let burningCount) = phase else { return false }
        phase = .idle
        return currentChangeCount == burningCount
    }

    /// Immediately ends an active or burning session (manual Burn button, Escape, Sleep, Lock, Quit).
    /// Returns `true` if `currentChangeCount` still matches the session's payload and the clipboard should be cleared.
    @discardableResult
    public mutating func burnImmediately(currentChangeCount: Int) -> Bool {
        switch phase {
        case .armed(let count, _, _), .burning(let count):
            phase = .idle
            return currentChangeCount == count
        case .awaitingCapture, .idle:
            phase = .idle
            return false
        }
    }

    /// Disarms without clearing the clipboard (e.g., FinderCut took over or feature was toggled off after external copy).
    public mutating func cancelWithoutWiping() {
        phase = .idle
    }

    /// Remaining seconds for the HUD countdown indicator (`0` when idle).
    public func remainingSeconds(now: Date = Date()) -> Double {
        guard case .armed(_, _, let expiresAt) = phase else { return 0 }
        return max(0, expiresAt.timeIntervalSince(now))
    }

    /// Normalized countdown progress (`1.0` fresh -> `0.0` expired).
    public func remainingProgress(now: Date = Date()) -> Double {
        guard case .armed(_, let armedAt, let expiresAt) = phase else { return 0 }
        let total = max(1.0, expiresAt.timeIntervalSince(armedAt))
        return min(max(expiresAt.timeIntervalSince(now) / total, 0.0), 1.0)
    }
}
