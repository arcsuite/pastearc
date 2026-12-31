import AppKit
import CoreGraphics
import Foundation
import CoreModels
#if DIRECT_DISTRIBUTION
import ApplicationServices
#endif

/// Resolved on-screen window metadata under a drop coordinate.
public struct DropWindowInfo: Equatable, Sendable {
    public let pid: pid_t
    public let windowID: CGWindowID
    public let appName: String
    public let windowTitle: String?
    public let frame: CGRect

    public init(pid: pid_t, windowID: CGWindowID, appName: String, windowTitle: String?, frame: CGRect) {
        self.pid = pid
        self.windowID = windowID
        self.appName = appName
        self.windowTitle = windowTitle
        self.frame = frame
    }
}

/// Outcome of a drop activation / direct paste attempt.
public enum DropActivationResult: Equatable, Sendable {
    case delegatedToNativeDrop
    case pastedIntoTarget(appName: String)
    case blockedBySecureInput
    case missingAccessibilityPermission
    case targetUnavailable
}

/// Activates inactive windows & text boxes under a drag-and-drop coordinate,
/// brings the target window to the surface via event-driven `NSWorkspace` activation + 5-tier app timing,
/// safely focuses verified AX text inputs, and dispatches layout-aware Direct Auto-Paste.
@MainActor
public enum DropTargetActivator {
    private static let editableTextRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField"
    ]

    /// Resolves the topmost non-PasteArc window under `appKitPoint` (AppKit bottom-left screen coordinates).
    public static func resolveTopWindow(at appKitPoint: CGPoint, excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> DropWindowInfo? {
        guard let quartzPoint = appKitToQuartz(appKitPoint) else { return nil }
        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        let excludedApps: Set<String> = [
            "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Wallpaper"
        ]

        for info in windowList {
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.05,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPID,
                  let windowID = info[kCGWindowNumber as String] as? CGWindowID,
                  let ownerName = info[kCGWindowOwnerName as String] as? String,
                  !excludedApps.contains(ownerName),
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width >= 60, bounds.height >= 40,
                  bounds.contains(quartzPoint) else {
                continue
            }
            let title = info[kCGWindowName as String] as? String
            return DropWindowInfo(
                pid: pid,
                windowID: windowID,
                appName: ownerName,
                windowTitle: title,
                frame: bounds
            )
        }
        return nil
    }

    /// Bundle identifiers where dispatching a blind `⌘Z` after an external drop is unsafe
    /// (Finder file moves, native & GPU-rendered terminals, and chat/messaging apps with upload modals).
    private static let undoUnsafeBundleIDs: Set<String> = [
        // File manager
        "com.apple.finder",
        // Native & GPU-rendered terminals
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "dev.warp.Warp",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        // Messaging & chat apps (Cmd+Z can erase prior drafts or collide with file-send modals)
        "com.tinyspeck.slackmacgap",
        "ru.keepcoder.Telegram",
        "org.telegram.desktop",
        "net.whatsapp.WhatsApp",
        "desktop.WhatsApp",
        "com.hnc.Discord",
        "com.apple.MobileSMS",
        "org.whispersystems.signal-desktop"
    ]

    /// Web browsers whose `<input type="file">` dropzones may ignore synthetic `⌘V` on external drags.
    private static let webBrowserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi"
    ]

    /// Returns true if sending a blind `⌘Z` to `bundleIdentifier` to undo an external native drop is unsafe.
    public static func isUndoUnsafe(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        return undoUnsafeBundleIDs.contains(bundleIdentifier)
    }

    /// Returns true if `bundleIdentifier` is a web browser.
    public static func isWebBrowser(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        return webBrowserBundleIDs.contains(bundleIdentifier)
    }

    /// Brings the inactive target window under `appKitPoint` to the front, focuses verified text inputs,
    /// and pastes the active clipboard payload using event-driven activation and 5-tier app timing.
    public static func handleDrop(
        at appKitPoint: CGPoint,
        forcePaste: Bool = false,
        undoStaleNativeDrop: Bool = false,
        preparePasteboard: @escaping @MainActor () -> Void,
        onResult: (@MainActor (DropActivationResult) -> Void)? = nil
    ) {
        #if DIRECT_DISTRIBUTION
        guard AXIsProcessTrusted() else {
            if forcePaste {
                preparePasteboard()
                onResult?(.missingAccessibilityPermission)
            } else {
                onResult?(.delegatedToNativeDrop)
            }
            return
        }
        guard let quartzPoint = appKitToQuartz(appKitPoint) else {
            onResult?(.targetUnavailable)
            return
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        let resolvedInfo = resolveTopWindow(at: appKitPoint, excludingPID: ownPID)
        let isTargetInactive = resolvedInfo.map { $0.pid != frontPID } ?? false

        // Inspect the AX element under the cursor (role + focus state)
        let axInspection = inspectElement(atQuartzPoint: quartzPoint)
        let isUnfocusedTextInput = axInspection.isTextInput && !axInspection.isFocused

        guard forcePaste || isTargetInactive || isUnfocusedTextInput else {
            // Target window & text box were already active and native drop carries the payload cleanly
            onResult?(.delegatedToNativeDrop)
            return
        }

        guard let topWin = resolvedInfo,
              let targetApp = NSRunningApplication(processIdentifier: topWin.pid),
              !targetApp.isTerminated else {
            // Bare macOS Desktop fallback: when no regular app window sits under the drop point
            // (because `resolveTopWindow` excludes desktop elements) and `forcePaste` is requested
            // (e.g. dropping a morphed .zip / .md / .pdf onto Desktop), activate Finder, focus Desktop
            // at the drop coordinate, and dispatch Cmd+V cleanly.
            if forcePaste,
               let finderApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
               !finderApp.isTerminated {
                preparePasteboard()
                if DirectStampDispatcher.isSecureInputEnabled {
                    onResult?(.blockedBySecureInput)
                    return
                }
                let finderPID = finderApp.processIdentifier
                let finderTiming = AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.apple.finder")
                Task { @MainActor in
                    if NSApplication.shared.isActive {
                        NSApplication.shared.yieldActivation(to: finderApp)
                    }
                    finderApp.activate()
                    _ = await FocusActivationWaiter.waitForActivation(of: finderPID, timeoutMs: 450)
                    await synthesizeClickAsync(atQuartzPoint: quartzPoint)
                    try? await Task.sleep(for: .milliseconds(max(160, finderTiming.settleDelayMs)))
                    let commitResult = await DirectStampDispatcher.triggerPasteAsync(
                        targetPID: finderPID,
                        keyHoldMs: finderTiming.keyHoldMs
                    )
                    switch commitResult {
                    case .stampedDirectly:
                        onResult?(.pastedIntoTarget(appName: "Desktop"))
                    case .blockedBySecureInput:
                        onResult?(.blockedBySecureInput)
                    case .copiedToClipboard:
                        onResult?(.missingAccessibilityPermission)
                    }
                }
                return
            }
            onResult?(.targetUnavailable)
            return
        }

        // Ensure the latest (or morphed!) payload is on NSPasteboard.general before focusing & pasting
        preparePasteboard()

        // Respect macOS Secure Event Input (password fields, Terminal Secure Keyboard Entry)
        if DirectStampDispatcher.isSecureInputEnabled {
            onResult?(.blockedBySecureInput)
            return
        }

        let targetPID = topWin.pid
        let targetAppName = targetApp.localizedName ?? topWin.appName
        let timingProfile = AppCompatibilityDefaults.pasteTimingProfile(forBundleID: targetApp.bundleIdentifier)

        Task { @MainActor in
            // 1. Bring target app & specific window to the surface (450ms event-driven cap covers macOS Space animations
            // while fast local activations still resume immediately upon `didActivateApplicationNotification`).
            if isTargetInactive {
                if NSApplication.shared.isActive {
                    NSApplication.shared.yieldActivation(to: targetApp)
                }
                targetApp.activate()
                raiseMatchingWindow(pid: targetPID, title: topWin.windowTitle, quartzFrame: topWin.frame)
                _ = await FocusActivationWaiter.waitForActivation(of: targetPID, timeoutMs: 450)
            }

            // 2. Apply app-adaptive settle delay (Finder needs ~160ms to wind down its drag-cancel spring-back)
            let targetBundle = targetApp.bundleIdentifier ?? ""
            let settleMs: Int
            if targetBundle == "com.apple.finder" {
                settleMs = max(160, timingProfile.settleDelayMs)
            } else {
                settleMs = isTargetInactive ? timingProfile.settleDelayMs : max(18, timingProfile.settleDelayMs / 2)
            }
            try? await Task.sleep(for: .milliseconds(settleMs))

            // 3. Undo stale native drop ONLY when an external drag was NOT pre-cancelled and landed
            // inside a verified editable text input (never fire blind Cmd+Z on non-text canvases or unsafe apps).
            let isUndoUnsafeApp = isUndoUnsafe(bundleIdentifier: targetBundle)
            if forcePaste && undoStaleNativeDrop && axInspection.isTextInput && !isUndoUnsafeApp {
                if isTargetInactive || isUnfocusedTextInput {
                    await synthesizeClickAsync(atQuartzPoint: quartzPoint)
                    try? await Task.sleep(for: .milliseconds(max(45, timingProfile.settleDelayMs)))
                } else {
                    try? await Task.sleep(for: .milliseconds(35))
                }
                _ = await DirectStampDispatcher.triggerUndoAsync(keyHoldMs: timingProfile.keyHoldMs)
                try? await Task.sleep(for: .milliseconds(max(45, timingProfile.settleDelayMs)))
            } else if isTargetInactive || isUnfocusedTextInput {
                // Only synthesize a focus click when the AX element is a verified text input (never blindly click buttons/links)
                if axInspection.isTextInput {
                    await synthesizeClickAsync(atQuartzPoint: quartzPoint)
                    try? await Task.sleep(for: .milliseconds(max(45, timingProfile.settleDelayMs)))
                }
            }

            // 4. Fire clean non-blocking layout-aware async Cmd+V with app-adaptive key-hold timing
            let commitResult = await DirectStampDispatcher.triggerPasteAsync(
                targetPID: targetPID,
                keyHoldMs: timingProfile.keyHoldMs
            )
            switch commitResult {
            case .stampedDirectly:
                onResult?(.pastedIntoTarget(appName: targetAppName))
            case .blockedBySecureInput:
                onResult?(.blockedBySecureInput)
            case .copiedToClipboard:
                onResult?(.missingAccessibilityPermission)
            }
        }
        #else
        if forcePaste {
            preparePasteboard()
        }
        onResult?(.delegatedToNativeDrop)
        #endif
    }

    #if DIRECT_DISTRIBUTION
    private struct AXDropElementInspection {
        let isTextInput: Bool
        let isFocused: Bool
    }

    private static func inspectElement(atQuartzPoint pt: CGPoint) -> AXDropElementInspection {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.15)
        var elementRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(pt.x), Float(pt.y), &elementRef) == .success,
              let leafElement = elementRef else {
            return AXDropElementInspection(isTextInput: false, isFocused: false)
        }

        // Walk up the Accessibility ancestor chain (up to 8 levels) because macOS Notes, Safari,
        // Chrome, Electron (VS Code, Slack, Notion), and Mail often return child `AXStaticText` /
        // `AXGroup` / `AXScrollArea` nodes under the drop point rather than the enclosing `AXTextArea` / `AXWebArea`.
        var current: AXUIElement? = leafElement
        var matchedTextElement: AXUIElement?
        for _ in 0..<8 {
            guard let node = current else { break }
            var roleRef: CFTypeRef?
            let role = (AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleRef) == .success)
                ? (roleRef as? String ?? "")
                : ""

            var isEditableNode = editableTextRoles.contains(role)
            if !isEditableNode {
                var editableRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(node, "AXEditable" as CFString, &editableRef) == .success,
                   let editable = editableRef as? Bool, editable {
                    isEditableNode = true
                }
            }
            if isEditableNode {
                matchedTextElement = node
                break
            }

            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = AXSafeCast.element(parentRef) else {
                break
            }
            current = parent
        }

        guard let targetTextElement = matchedTextElement else {
            return AXDropElementInspection(isTextInput: false, isFocused: false)
        }

        for candidate in [leafElement, targetTextElement] {
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(candidate, kAXFocusedAttribute as CFString, &focusedRef) == .success,
               let isFocused = focusedRef as? Bool, isFocused {
                return AXDropElementInspection(isTextInput: true, isFocused: true)
            }
        }
        return AXDropElementInspection(isTextInput: true, isFocused: false)
    }

    private static func raiseMatchingWindow(pid: pid_t, title: String?, quartzFrame: CGRect?) {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else {
            return
        }

        var bestWindow: AXUIElement?
        var bestScore: Int = -1
        for win in windows {
            var score = 0
            if let expectedTitle = title, !expectedTitle.isEmpty {
                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let winTitle = titleRef as? String,
                   winTitle == expectedTitle {
                    score += 4
                }
            }
            if let expectedFrame = quartzFrame {
                var posRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef) == .success,
                   let pos = AXSafeCast.point(posRef),
                   abs(pos.x - expectedFrame.origin.x) < 16,
                   abs(pos.y - expectedFrame.origin.y) < 16 {
                    score += 3
                }
                var sizeRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeRef) == .success,
                   let size = AXSafeCast.size(sizeRef),
                   abs(size.width - expectedFrame.size.width) < 16,
                   abs(size.height - expectedFrame.size.height) < 16 {
                    score += 2
                }
            }
            if score > bestScore {
                bestScore = score
                bestWindow = win
            }
        }

        let targetWin = (bestScore > 0 ? bestWindow : nil) ?? windows.first
        if let targetWin {
            AXUIElementPerformAction(targetWin, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(targetWin, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
    }

    private static func synthesizeClickAsync(atQuartzPoint pt: CGPoint) async {
        let source = CGEventSource(stateID: .privateState) ?? CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) else {
            return
        }
        down.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(12))
        up.post(tap: .cghidEventTap)
    }
    #endif

    private static func appKitToQuartz(_ appKitPoint: CGPoint) -> CGPoint? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        return CGPoint(x: appKitPoint.x, y: primaryHeight - appKitPoint.y)
    }
}
