import AppKit
import Foundation
import CoreModels
#if DIRECT_DISTRIBUTION
import ApplicationServices
import Carbon.HIToolbox
#endif

/// Resolved screen anchor & bounding rect for Revolver (in AppKit bottom-left coordinates).
public struct CaretAnchorResult: Equatable, Sendable {
    public enum Source: String, Equatable, Sendable {
        /// Exact caret geometry from `AXBoundsForTextMarkerRange` or `kAXBoundsForRangeParameterizedAttribute`.
        case accessibilityCaret
        /// Heuristic horizontal caret estimate for Electron/Chromium/WebView inputs lacking exact bounds.
        case estimatedCaret
        /// Focused text box bounding frame without caret position.
        case accessibilityFocusedElement
        /// Fallback to live mouse cursor location.
        case mouseCursor
    }

    public let anchorPoint: CGPoint
    /// Exact caret rect (Tier 1), estimated caret rect, focused text-box rect (Tier 2), or cursor rect (Tier 3) in AppKit screen coordinates.
    public let anchorRect: CGRect
    /// Bounding rect of the focused text box / input element itself in AppKit screen coordinates (when available).
    public let focusedElementRect: CGRect?
    public let isRTLTextBox: Bool
    public let source: Source

    public var isExactCaret: Bool {
        source == .accessibilityCaret
    }

    public init(
        anchorPoint: CGPoint,
        anchorRect: CGRect? = nil,
        focusedElementRect: CGRect? = nil,
        isRTLTextBox: Bool = false,
        source: Source
    ) {
        self.anchorPoint = anchorPoint
        self.anchorRect = anchorRect ?? CGRect(x: anchorPoint.x, y: anchorPoint.y - 18, width: 2, height: 18)
        self.focusedElementRect = focusedElementRect
        self.isRTLTextBox = isRTLTextBox
        self.source = source
    }
}

/// Dual-Build Caret & Cursor Anchor Resolver.
/// - Queries the specific external `targetPID` application element first so Revolver ALWAYS attaches to the user's real text box
///   even if PasteArc was momentarily active.
/// - Handles empty text boxes, RTL Persian inputs, single-line fields, and multi-line editors gracefully.
@MainActor
public enum CaretAnchorResolver {
    /// Validates a converted AppKit screen rect against all connected display frames,
    /// rejecting NaN/infinite/zero-height rects, giant viewport garbage, and off-screen DOM coordinates
    /// (such as Electron/Chrome `-9999` hidden textareas) while supporting negative-origin multi-monitor setups.
    public nonisolated static func isAppKitRectOnAnyScreen(
        _ appKitRect: CGRect,
        screenFrames: [CGRect],
        maxReasonableHeight: CGFloat = 2200,
        tolerance: CGFloat = 24
    ) -> Bool {
        guard !appKitRect.isNull, !appKitRect.isInfinite else { return false }
        guard !appKitRect.origin.x.isNaN, !appKitRect.origin.y.isNaN,
              !appKitRect.size.width.isNaN, !appKitRect.size.height.isNaN else { return false }
        guard appKitRect.size.width > 0, appKitRect.size.height > 2,
              appKitRect.size.height <= maxReasonableHeight else { return false }
        guard !screenFrames.isEmpty else { return true }
        return screenFrames.contains { frame in
            frame.insetBy(dx: -tolerance, dy: -tolerance).intersects(appKitRect)
        }
    }

    public static func resolveAnchor(forTargetPID targetPID: pid_t? = nil) -> CaretAnchorResult {
        #if DIRECT_DISTRIBUTION
        if AXIsProcessTrusted(), let caret = resolveAccessibilityCaretPoint(targetPID: targetPID) {
            return caret
        }
        #endif
        let mouse = NSEvent.mouseLocation
        return CaretAnchorResult(
            anchorPoint: mouse,
            anchorRect: CGRect(x: mouse.x, y: mouse.y - 16, width: 2, height: 16),
            isRTLTextBox: false,
            source: .mouseCursor
        )
    }

    #if DIRECT_DISTRIBUTION
    private static func resolveAccessibilityCaretPoint(targetPID: pid_t?) -> CaretAnchorResult? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var focusedElement: AXUIElement?

        if let pid = targetPID, pid != ownPID {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.15)
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
               let element = AXSafeCast.element(focusedRef) {
                focusedElement = element
            }
        }

        if focusedElement == nil {
            let systemWide = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(systemWide, 0.15)
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
               let candidate = AXSafeCast.element(focusedRef) {
                var candidatePID: pid_t = 0
                if AXUIElementGetPid(candidate, &candidatePID) == .success, candidatePID != ownPID {
                    focusedElement = candidate
                }
            }
        }

        guard let focusedElement else { return nil }
        AXUIElementSetMessagingTimeout(focusedElement, 0.15)
        let focusedBounds = queryElementBounds(focusedElement)

        // Avoid copying multi-megabyte documents over AX IPC; check character count first.
        var textValue: String?
        var isRTL = false
        var numCharsRef: CFTypeRef?
        let charCount: Int? = (AXUIElementCopyAttributeValue(focusedElement, kAXNumberOfCharactersAttribute as CFString, &numCharsRef) == .success)
            ? (numCharsRef as? NSNumber)?.intValue
            : nil
        if charCount == nil || (charCount ?? 0) <= 4096 {
            var valRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(focusedElement, kAXValueAttribute as CFString, &valRef) == .success,
               let str = valRef as? String, !str.isEmpty {
                textValue = str
                isRTL = SearchTextNormalizer.prefersRightToLeft(String(str.prefix(256)))
            }
        }

        // Tier 1A: WebKit / Chromium / Electron exact TextMarker caret bounds (Safari, Chrome, Gemini, Slack, VS Code)
        var markerRangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedElement, "AXSelectedTextMarkerRange" as CFString, &markerRangeRef) == .success,
           let markerRangeRef {
            var markerBoundsRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                focusedElement,
                "AXBoundsForTextMarkerRange" as CFString,
                markerRangeRef,
                &markerBoundsRef
            ) == .success,
               let quartzRect = AXSafeCast.rect(markerBoundsRef),
               isValidQuartzCaretRect(quartzRect),
               let appKitRect = quartzRectToAppKitRect(quartzRect) {
                return CaretAnchorResult(
                    anchorPoint: CGPoint(x: appKitRect.minX, y: appKitRect.minY),
                    anchorRect: appKitRect,
                    focusedElementRect: focusedBounds,
                    isRTLTextBox: isRTL,
                    source: .accessibilityCaret
                )
            }
        }

        // Tier 1B: Native AppKit / NSTextView / SwiftUI exact SelectedTextRange caret bounds
        var selectedCFRange: CFRange?
        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedElement, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let rangeRef {
            if let parsedRange = AXSafeCast.range(rangeRef) {
                selectedCFRange = parsedRange
            }

            if let appKitRect = queryBoundsForRange(rangeRef, on: focusedElement) {
                return CaretAnchorResult(
                    anchorPoint: CGPoint(x: appKitRect.minX, y: appKitRect.minY),
                    anchorRect: appKitRect,
                    focusedElementRect: focusedBounds,
                    isRTLTextBox: isRTL,
                    source: .accessibilityCaret
                )
            }

            // Fallback for NSTextView / WebKit when 0-length caret at end-of-line returns empty bounds:
            // query the 1-character range immediately before the caret and anchor to its trailing edge.
            if let r = selectedCFRange, r.location > 0 {
                var prevRange = CFRange(location: r.location - 1, length: 1)
                if let prevRangeVal = AXValueCreate(.cfRange, &prevRange),
                   let prevRect = queryBoundsForRange(prevRangeVal, on: focusedElement) {
                    let caretX = isRTL ? prevRect.minX : prevRect.maxX
                    let caretRect = CGRect(x: caretX, y: prevRect.minY, width: 2, height: prevRect.height)
                    return CaretAnchorResult(
                        anchorPoint: CGPoint(x: caretX, y: caretRect.minY),
                        anchorRect: caretRect,
                        focusedElementRect: focusedBounds,
                        isRTLTextBox: isRTL,
                        source: .accessibilityCaret
                    )
                }
            }

            // Fallback when caret is at index 0 of a non-empty text box: query (0, 1) leading edge.
            if let r = selectedCFRange, r.location == 0 {
                var nextRange = CFRange(location: 0, length: 1)
                if let nextRangeVal = AXValueCreate(.cfRange, &nextRange),
                   let nextRect = queryBoundsForRange(nextRangeVal, on: focusedElement) {
                    let caretX = isRTL ? nextRect.maxX : nextRect.minX
                    let caretRect = CGRect(x: caretX, y: nextRect.minY, width: 2, height: nextRect.height)
                    return CaretAnchorResult(
                        anchorPoint: CGPoint(x: caretX, y: caretRect.minY),
                        anchorRect: caretRect,
                        focusedElementRect: focusedBounds,
                        isRTLTextBox: isRTL,
                        source: .accessibilityCaret
                    )
                }
            }
        }

        // Tier 2: Only anchor to focused element bounds if it is actually an editable text box / input.
        // Non-text focused elements (Finder windows, Desktop, buttons, read-only web pages) return nil
        // so Revolver cleanly centers on screen instead of snapping to an unrelated UI container.
        guard selectedCFRange != nil || isEditableTextElement(focusedElement) else {
            return nil
        }

        var posRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedElement, kAXPositionAttribute as CFString, &posRef) == .success,
           let pos = AXSafeCast.point(posRef),
           (pos.x != 0 || pos.y != 0) {
            do {
                var size = CGSize(width: 240, height: 28)
                var sizeRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(focusedElement, kAXSizeAttribute as CFString, &sizeRef) == .success,
                   let parsed = AXSafeCast.size(sizeRef),
                   parsed.width > 0, parsed.height > 0 {
                    size = parsed
                }
                let quartzRect = CGRect(origin: pos, size: size)
                if let appKitRect = quartzRectToAppKitRect(quartzRect) {
                    // For Electron / Chromium / WebView text boxes that expose kAXSelectedTextRange + kAXValue
                    // but not kAXBoundsForRange, estimate live caret (X, Y) from lines & character count before the caret.
                    if let selRange = selectedCFRange, let str = textValue {
                        let clampedLoc = min(max(selRange.location, 0), str.count)
                        let prefix = str.prefix(clampedLoc)
                        let prefixLines = prefix.split(separator: "\n", omittingEmptySubsequences: false)
                        let currentLine = prefixLines.last ?? ""
                        let currentLineCount = currentLine.count
                        let hasCJK = currentLine.unicodeScalars.contains(where: SearchTextNormalizer.isCJKScalar)
                        let approxAdvance: CGFloat = hasCJK ? 13.2 : (isRTL ? 6.8 : 7.4)
                        let usableW = max(24, appKitRect.width - 28)
                        let rawLineAdvance = CGFloat(currentLineCount) * approxAdvance
                        let wrappedOffsetInLine = rawLineAdvance.truncatingRemainder(dividingBy: usableW)
                        let offsetInLine = rawLineAdvance <= usableW ? rawLineAdvance : wrappedOffsetInLine
                        let estimatedX = isRTL
                            ? (appKitRect.maxX - 14 - offsetInLine)
                            : (appKitRect.minX + 14 + offsetInLine)

                        let caretHeight = min(appKitRect.height, 28)
                        let estimatedY: CGFloat
                        if appKitRect.height <= 44 {
                            estimatedY = appKitRect.minY
                        } else {
                            let lineHeight: CGFloat = 22
                            let topInset: CGFloat = 12
                            var visualLinesBefore = 0
                            for line in prefixLines.dropLast() {
                                let lineHasCJK = line.unicodeScalars.contains(where: SearchTextNormalizer.isCJKScalar)
                                let lineAdv: CGFloat = lineHasCJK ? 13.2 : (isRTL ? 6.8 : 7.4)
                                let visualCount = max(1, Int(ceil(max(1, CGFloat(line.count) * lineAdv) / usableW)))
                                visualLinesBefore += visualCount
                            }
                            visualLinesBefore += Int(floor(rawLineAdvance / usableW))
                            let rawY = appKitRect.maxY - topInset - CGFloat(visualLinesBefore + 1) * lineHeight
                            estimatedY = min(max(rawY, appKitRect.minY), max(appKitRect.minY, appKitRect.maxY - caretHeight))
                        }

                        let caretRect = CGRect(x: estimatedX, y: estimatedY, width: 2, height: caretHeight)
                        return CaretAnchorResult(
                            anchorPoint: CGPoint(x: estimatedX, y: caretRect.minY),
                            anchorRect: caretRect,
                            focusedElementRect: focusedBounds ?? appKitRect,
                            isRTLTextBox: isRTL,
                            source: .estimatedCaret
                        )
                    }
                    return CaretAnchorResult(
                        anchorPoint: CGPoint(x: isRTL ? appKitRect.maxX : appKitRect.minX, y: appKitRect.minY),
                        anchorRect: appKitRect,
                        focusedElementRect: focusedBounds ?? appKitRect,
                        isRTLTextBox: isRTL,
                        source: .accessibilityFocusedElement
                    )
                }
            }
        }

        return nil
    }

    private static func isEditableTextElement(_ element: AXUIElement) -> Bool {
        var enabledRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef) == .success,
           let isEnabled = enabledRef as? Bool, !isEnabled {
            return false
        }
        var roleRef: CFTypeRef?
        let role: String? = (AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success)
            ? (roleRef as? String)
            : nil
        if role == "AXWebArea" { return false }
        var editableRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &editableRef) == .success,
           let isEditable = editableRef as? Bool {
            return isEditable
        }
        var valueSettable = DarwinBoolean(false)
        let valueErr = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &valueSettable)
        if role == (kAXTextFieldRole as String)
            || role == (kAXTextAreaRole as String)
            || role == (kAXComboBoxRole as String)
            || role == "AXSearchField" {
            if valueErr == .success && !valueSettable.boolValue {
                var selSettable = DarwinBoolean(false)
                let selErr = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &selSettable)
                return selErr == .success && selSettable.boolValue
            }
            return true
        }
        if valueErr == .success,
           valueSettable.boolValue,
           role == "AXGroup" || role == "AXGenericElement" {
            return true
        }
        return false
    }

    private static func queryElementBounds(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              let pos = AXSafeCast.point(posRef),
              (pos.x != 0 || pos.y != 0) else {
            return nil
        }
        var size = CGSize(width: 240, height: 28)
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let parsed = AXSafeCast.size(sizeRef),
           parsed.width > 0, parsed.height > 0 {
            size = parsed
        }
        return quartzRectToAppKitRect(CGRect(origin: pos, size: size))
    }

    private static func queryBoundsForRange(_ rangeValue: CFTypeRef, on element: AXUIElement) -> CGRect? {
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &boundsRef
        ) == .success,
              let quartzRect = AXSafeCast.rect(boundsRef),
              isValidQuartzCaretRect(quartzRect) else {
            return nil
        }
        return quartzRectToAppKitRect(quartzRect)
    }

    /// Validates Quartz caret bounds while rejecting NaN/infinite, zero-height, degenerate `(0,0)`,
    /// and viewport-sized DOM garbage rects (`height > 220`), while supporting negative-origin secondary displays.
    private static func isValidQuartzCaretRect(_ rect: CGRect) -> Bool {
        guard !rect.isNull, !rect.isInfinite else { return false }
        guard !rect.origin.x.isNaN, !rect.origin.y.isNaN,
              !rect.size.width.isNaN, !rect.size.height.isNaN else { return false }
        guard rect.size.height > 2, rect.size.height <= 220 else { return false }
        if rect.origin.x == 0 && rect.origin.y == 0 && rect.size.width <= 2 { return false }
        return true
    }

    /// Converts a Quartz top-left global screen rect into an AppKit bottom-left rect (multi-monitor safe)
    /// and validates that it intersects at least one connected display frame.
    private static func quartzRectToAppKitRect(_ quartzRect: CGRect, maxReasonableHeight: CGFloat = 2200) -> CGRect? {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return nil }
        let safeHeight = max(quartzRect.height, 16)
        let appKitBottomY = primaryHeight - (quartzRect.origin.y + safeHeight)
        let converted = CGRect(
            x: quartzRect.origin.x,
            y: appKitBottomY,
            width: max(quartzRect.width, 2),
            height: safeHeight
        )
        guard isAppKitRectOnAnyScreen(converted, screenFrames: screens.map(\.frame), maxReasonableHeight: maxReasonableHeight) else {
            return nil
        }
        return converted
    }
    #endif
}

/// Classification of Accessibility notifications emitted by `LiveCaretAXObserver`.
public enum CaretAXEventKind: Equatable, Sendable {
    case textOrFocusChanged
    case windowGeometryChanged
}

/// Event-driven macOS Accessibility (`AXObserver`) caret, focus, and window-geometry tracker.
/// Subscribes to `kAXSelectedTextChangedNotification`, `kAXFocusedUIElementChangedNotification`,
/// `kAXValueChangedNotification`, `kAXWindowMovedNotification`, and `kAXWindowResizedNotification`
/// on the target app's PID for sub-frame tracking with near-zero idle CPU.
@MainActor
public final class LiveCaretAXObserver {
    #if DIRECT_DISTRIBUTION
    private struct AXTeardownPayload: @unchecked Sendable {
        let observer: AXObserver
        let appElement: AXUIElement?
    }

    private final class AXStorage: @unchecked Sendable {
        var observer: AXObserver?
        var observedAppElement: AXUIElement?
        var observedPID: pid_t = 0

        func teardown() {
            guard let obs = observer else { return }
            let payload = AXTeardownPayload(observer: obs, appElement: observedAppElement)
            observer = nil
            observedAppElement = nil
            observedPID = 0

            let cleanup: @Sendable () -> Void = {
                if let appElem = payload.appElement {
                    for notification in LiveCaretAXObserver.observedNotifications {
                        _ = AXObserverRemoveNotification(payload.observer, appElem, notification as CFString)
                    }
                }
                CFRunLoopRemoveSource(
                    CFRunLoopGetMain(),
                    AXObserverGetRunLoopSource(payload.observer),
                    .commonModes
                )
            }
            if Thread.isMainThread {
                cleanup()
            } else {
                DispatchQueue.main.async(execute: cleanup)
            }
        }

        deinit {
            teardown()
        }
    }

    private let storage = AXStorage()
    private var onChange: ((CaretAXEventKind) -> Void)?

    private nonisolated static let observedNotifications: [String] = [
        kAXSelectedTextChangedNotification,
        kAXFocusedUIElementChangedNotification,
        kAXValueChangedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification
    ]
    #endif

    public init() {}

    public func start(forPID pid: pid_t, onChange: @escaping @MainActor (CaretAXEventKind) -> Void) {
        #if DIRECT_DISTRIBUTION
        guard AXIsProcessTrusted(), pid > 0, pid != ProcessInfo.processInfo.processIdentifier else {
            stop()
            return
        }
        if storage.observedPID == pid && storage.observer != nil {
            self.onChange = onChange
            return
        }
        stop()

        self.onChange = onChange
        var newObserver: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let box = Unmanaged<LiveCaretAXObserver>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            let kind: CaretAXEventKind = (notifName == kAXWindowMovedNotification || notifName == kAXWindowResizedNotification)
                ? .windowGeometryChanged
                : .textOrFocusChanged
            Task { @MainActor in
                box.onChange?(kind)
            }
        }
        guard AXObserverCreate(pid, callback, &newObserver) == .success, let newObserver else {
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        for notification in Self.observedNotifications {
            _ = AXObserverAddNotification(newObserver, appElement, notification as CFString, selfPtr)
        }
        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(newObserver),
            .commonModes
        )
        storage.observer = newObserver
        storage.observedAppElement = appElement
        storage.observedPID = pid
        #endif
    }

    public func stop() {
        #if DIRECT_DISTRIBUTION
        storage.teardown()
        onChange = nil
        #endif
    }
}

/// Optional auto-paste trigger used strictly in `#if DIRECT_DISTRIBUTION` builds after stamping.
public enum DirectStampCommitResult: Equatable, Sendable {
    case stampedDirectly
    case copiedToClipboard
    case blockedBySecureInput
}

@MainActor
public enum AccessibilityPermissionHelper {
    public static var isDirectBuild: Bool {
        #if DIRECT_DISTRIBUTION
        return true
        #else
        return false
        #endif
    }

    public static var isAccessibilityGranted: Bool {
        #if DIRECT_DISTRIBUTION
        return AXIsProcessTrusted()
        #else
        return false
        #endif
    }

    /// Prompts macOS to show the native Accessibility permission sheet for PasteArc.
    public static func requestAccessibilityPrompt() {
        #if DIRECT_DISTRIBUTION
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        #endif
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Event-driven observer for macOS Accessibility permission changes (0% idle CPU, zero polling).
/// Listens to `com.apple.accessibility.api` distributed notifications and `NSApplication.didBecomeActiveNotification`,
/// schedules a single cancellable 150ms TCC re-check after distributed notifications (since macOS `tccd` frequently
/// posts `com.apple.accessibility.api` slightly before `AXIsProcessTrusted()` flips), and cleans up automatically on `deinit`.
@MainActor
public final class AccessibilityGrantObserver {
    private struct ObserverTeardownPayload: @unchecked Sendable {
        let distributed: (any NSObjectProtocol)?
        let appActive: (any NSObjectProtocol)?
    }

    private final class ObserverStorage: @unchecked Sendable {
        var distributedObserver: (any NSObjectProtocol)?
        var appActiveObserver: (any NSObjectProtocol)?
        var delayedRecheckTask: Task<Void, Never>?

        func stop() {
            delayedRecheckTask?.cancel()
            delayedRecheckTask = nil
            let payload = ObserverTeardownPayload(distributed: distributedObserver, appActive: appActiveObserver)
            distributedObserver = nil
            appActiveObserver = nil
            guard payload.distributed != nil || payload.appActive != nil else { return }
            let cleanup: @Sendable () -> Void = {
                if let dist = payload.distributed { DistributedNotificationCenter.default().removeObserver(dist) }
                if let app = payload.appActive { NotificationCenter.default.removeObserver(app) }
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

    public init() {}

    public var isObserving: Bool {
        storage.distributedObserver != nil || storage.appActiveObserver != nil
    }

    public func start(onChange: @escaping @MainActor () -> Void) {
        guard !isObserving else { return }
        storage.distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                onChange()
                guard let self, self.isObserving else { return }
                self.storage.delayedRecheckTask?.cancel()
                self.storage.delayedRecheckTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, let self, self.isObserving else { return }
                    self.storage.delayedRecheckTask = nil
                    onChange()
                }
            }
        }
        storage.appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                onChange()
            }
        }
    }

    public func stop() {
        storage.stop()
    }
}

/// Shared `eventSourceUserData` tag (`"PARC"`) stamped on every synthetic `CGEvent`
/// posted by PasteArc (Auto-Paste, Undo, Paste Sequence, Ghost Typer, Burn Copy, Finder Cut)
/// so PasteArc's own monitors & taps never misinterpret synthetic keystrokes as physical user input.
public enum PasteArcSyntheticEvent {
    public static let tag: Int64 = 0x5041_5243

    public static func stamp(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: tag)
    }

    public static func isPasteArcSynthetic(_ event: CGEvent?) -> Bool {
        guard let event else { return false }
        return event.getIntegerValueField(.eventSourceUserData) == tag
    }
}

@MainActor
public enum DirectStampDispatcher {
    #if DIRECT_DISTRIBUTION
    private static var cachedLayoutID: String?
    private static var cachedKeyCodes: [UniChar: CGKeyCode] = [:]

    /// Resolves the virtual keycode for an ASCII character (e.g. `'v'` or `'z'`) in the user's current
    /// ASCII-capable keyboard layout (supports Dvorak/Colemak/AZERTY/QWERTZ while preserving standard ANSI
    /// fallback on Persian/Arabic/non-Latin layouts).
    public static func resolvedVirtualKeyCode(forAsciiChar target: UniChar, fallback: CGKeyCode) -> CGKeyCode {
        guard let sourceRef = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else {
            return fallback
        }
        let layoutID: String? = {
            guard let ptr = TISGetInputSourceProperty(sourceRef, kTISPropertyInputSourceID) else { return nil }
            return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
        }()
        if let layoutID, layoutID == cachedLayoutID, let cached = cachedKeyCodes[target] {
            return cached
        }
        if layoutID != cachedLayoutID {
            cachedLayoutID = layoutID
            cachedKeyCodes.removeAll(keepingCapacity: true)
        }
        guard let dataPtr = TISGetInputSourceProperty(sourceRef, kTISPropertyUnicodeKeyLayoutData) else {
            return fallback
        }
        let cfData = Unmanaged<CFData>.fromOpaque(dataPtr).takeUnretainedValue()
        guard let bytePtr = CFDataGetBytePtr(cfData) else { return fallback }
        let layoutPtr = UnsafeRawPointer(bytePtr).assumingMemoryBound(to: UCKeyboardLayout.self)
        let keyboardType = UInt32(LMGetKbdType())

        var resolved: CGKeyCode = fallback
        for keyCode in 0..<128 {
            var deadKeyState: UInt32 = 0
            var chars: [UniChar] = [0, 0, 0, 0]
            var actualLength: Int = 0
            let status = UCKeyTranslate(
                layoutPtr,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                keyboardType,
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                chars.count,
                &actualLength,
                &chars
            )
            if status == noErr, actualLength == 1, chars[0] == target {
                resolved = CGKeyCode(keyCode)
                break
            }
        }
        cachedKeyCodes[target] = resolved
        return resolved
    }

    private static func resolvedPasteVirtualKeyCode() -> CGKeyCode {
        resolvedVirtualKeyCode(forAsciiChar: UniChar(0x76) /* 'v' */, fallback: 0x09)
    }

    private static func resolvedUndoVirtualKeyCode() -> CGKeyCode {
        resolvedVirtualKeyCode(forAsciiChar: UniChar(0x7A) /* 'z' */, fallback: 0x06)
    }
    #endif

    /// Returns `true` when macOS Secure Event Input is currently active (e.g. password field, Terminal Secure Keyboard Entry).
    public static var isSecureInputEnabled: Bool {
        #if DIRECT_DISTRIBUTION
        return IsSecureEventInputEnabled()
        #else
        return false
        #endif
    }

    /// Async-safe direct paste with layout-aware keycode and app-adaptive key-hold interval via `.cghidEventTap`.
    @discardableResult
    public static func triggerPasteAsync(targetPID: pid_t? = nil, keyHoldMs: Int = 14) async -> DirectStampCommitResult {
        #if DIRECT_DISTRIBUTION
        guard AXIsProcessTrusted() else {
            return .copiedToClipboard
        }
        if IsSecureEventInputEnabled() {
            return .blockedBySecureInput
        }
        let source = CGEventSource(stateID: .privateState) ?? CGEventSource(stateID: .hidSystemState)
        let cmdFlag = CGEventFlags.maskCommand
        let vCode = resolvedPasteVirtualKeyCode()

        guard let keyVDown = CGEvent(keyboardEventSource: source, virtualKey: vCode, keyDown: true),
              let keyVUp = CGEvent(keyboardEventSource: source, virtualKey: vCode, keyDown: false) else {
            return .copiedToClipboard
        }
        keyVDown.flags = cmdFlag
        keyVUp.flags = cmdFlag
        PasteArcSyntheticEvent.stamp(keyVDown)
        PasteArcSyntheticEvent.stamp(keyVUp)

        keyVDown.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(max(10, keyHoldMs)))
        keyVUp.post(tap: .cghidEventTap)
        return .stampedDirectly
        #else
        return .copiedToClipboard
        #endif
    }

    /// Async-safe layout-aware `⌘Z` Undo via `.cghidEventTap` (works across QWERTY, AZERTY, QWERTZ, Dvorak, Persian).
    @discardableResult
    public static func triggerUndoAsync(keyHoldMs: Int = 14) async -> DirectStampCommitResult {
        #if DIRECT_DISTRIBUTION
        guard AXIsProcessTrusted() else {
            return .copiedToClipboard
        }
        if IsSecureEventInputEnabled() {
            return .blockedBySecureInput
        }
        let source = CGEventSource(stateID: .privateState) ?? CGEventSource(stateID: .hidSystemState)
        let cmdFlag = CGEventFlags.maskCommand
        let zCode = resolvedUndoVirtualKeyCode()

        guard let keyZDown = CGEvent(keyboardEventSource: source, virtualKey: zCode, keyDown: true),
              let keyZUp = CGEvent(keyboardEventSource: source, virtualKey: zCode, keyDown: false) else {
            return .copiedToClipboard
        }
        keyZDown.flags = cmdFlag
        keyZUp.flags = cmdFlag
        PasteArcSyntheticEvent.stamp(keyZDown)
        PasteArcSyntheticEvent.stamp(keyZUp)

        keyZDown.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(max(10, keyHoldMs)))
        keyZUp.post(tap: .cghidEventTap)
        return .stampedDirectly
        #else
        return .copiedToClipboard
        #endif
    }

    /// Sends a single clean keystroke (e.g. Tab `0x30` or Return `0x24`) for Paste Sequence form-filling.
    @discardableResult
    public static func triggerKeystrokeAsync(keyCode: CGKeyCode, flags: CGEventFlags = []) async -> Bool {
        #if DIRECT_DISTRIBUTION
        guard AXIsProcessTrusted() else { return false }
        let source = CGEventSource(stateID: .privateState) ?? CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        down.flags = flags
        up.flags = flags
        PasteArcSyntheticEvent.stamp(down)
        PasteArcSyntheticEvent.stamp(up)
        down.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(16))
        up.post(tap: .cghidEventTap)
        return true
        #else
        return false
        #endif
    }
}
