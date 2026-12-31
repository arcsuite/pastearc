import AppKit
import CoreGraphics
import Foundation
import CoreModels
#if DIRECT_DISTRIBUTION
import ApplicationServices
import Carbon.HIToolbox
#endif

/// Snapshot of a currently focused editable text field in an external macOS application.
public struct DetectedTextFieldSnapshot: Equatable, Sendable {
    public let pid: pid_t
    public let bundleIdentifier: String?
    public let appName: String?
    public let role: String?
    public let subrole: String?
    public let isEditable: Bool
    public let isSecureInputEnabled: Bool
    public let textLength: Int
    public let elementFrame: CGRect
    public let isRTL: Bool
    public let windowFrame: CGRect?

    public init(
        pid: pid_t,
        bundleIdentifier: String?,
        appName: String?,
        role: String?,
        subrole: String?,
        isEditable: Bool,
        isSecureInputEnabled: Bool,
        textLength: Int,
        elementFrame: CGRect,
        isRTL: Bool,
        windowFrame: CGRect? = nil
    ) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.role = role
        self.subrole = subrole
        self.isEditable = isEditable
        self.isSecureInputEnabled = isSecureInputEnabled
        self.textLength = textLength
        self.elementFrame = elementFrame
        self.isRTL = isRTL
        self.windowFrame = windowFrame
    }
}

/// Event-driven, 0%-idle-CPU detector for focused text boxes across native macOS, WebKit, Chromium, and Electron apps.
/// Subscribes to workspace lifecycle notifications, an `AXObserver` on the active external app,
/// and a passive mouse-up fallback for Chromium/WebView inputs and menus/popovers.
@MainActor
public final class FocusedTextFieldDetector {
    public enum EventKind: Equatable, Sendable {
        case focusOrAppChanged
        case windowGeometryChanged
        case valueChanged

        fileprivate var priority: Int {
            switch self {
            case .focusOrAppChanged: 3
            case .windowGeometryChanged: 2
            case .valueChanged: 1
            }
        }
    }

    #if DIRECT_DISTRIBUTION
    private struct AXTeardownPayload: @unchecked Sendable {
        let observer: AXObserver
        let appElement: AXUIElement?
    }
    #endif

    private struct ObserverTeardownPayload: @unchecked Sendable {
        let observers: [any NSObjectProtocol]
        let mouseToken: Any?
    }

    private final class ResourceStorage: @unchecked Sendable {
        var workspaceObserver: (any NSObjectProtocol)?
        var hideAppObserver: (any NSObjectProtocol)?
        var terminateAppObserver: (any NSObjectProtocol)?
        var spaceChangeObserver: (any NSObjectProtocol)?
        var mouseUpToken: Any?
        var debounceTask: Task<Void, Never>?
        var webAccessibilityFollowUpTask: Task<Void, Never>?
        #if DIRECT_DISTRIBUTION
        var axObserver: AXObserver?
        var observedAppElement: AXUIElement?
        var observedPID: pid_t = 0
        #endif

        func teardownAX() {
            webAccessibilityFollowUpTask?.cancel()
            webAccessibilityFollowUpTask = nil
            #if DIRECT_DISTRIBUTION
            guard let obs = axObserver else {
                observedAppElement = nil
                observedPID = 0
                return
            }
            let payload = AXTeardownPayload(observer: obs, appElement: observedAppElement)
            axObserver = nil
            observedAppElement = nil
            observedPID = 0
            let cleanup: @Sendable () -> Void = {
                if let appElem = payload.appElement {
                    for notif in FocusedTextFieldDetector.observedNotifications {
                        _ = AXObserverRemoveNotification(payload.observer, appElem, notif as CFString)
                    }
                }
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(payload.observer), .commonModes)
            }
            if Thread.isMainThread {
                cleanup()
            } else {
                DispatchQueue.main.async(execute: cleanup)
            }
            #endif
        }

        func teardownAll() {
            debounceTask?.cancel()
            debounceTask = nil
            let payload = ObserverTeardownPayload(
                observers: [workspaceObserver, hideAppObserver, terminateAppObserver, spaceChangeObserver].compactMap { $0 },
                mouseToken: mouseUpToken
            )
            workspaceObserver = nil
            hideAppObserver = nil
            terminateAppObserver = nil
            spaceChangeObserver = nil
            mouseUpToken = nil
            teardownAX()
            guard !payload.observers.isEmpty || payload.mouseToken != nil else { return }
            let cleanup: @Sendable () -> Void = {
                let nc = NSWorkspace.shared.notificationCenter
                for obs in payload.observers { nc.removeObserver(obs) }
                if let mouseToken = payload.mouseToken { NSEvent.removeMonitor(mouseToken) }
            }
            if Thread.isMainThread {
                cleanup()
            } else {
                DispatchQueue.main.async(execute: cleanup)
            }
        }

        deinit {
            teardownAll()
        }
    }

    private let resources = ResourceStorage()
    private var pendingEventKind: EventKind?
    private var isRunning: Bool = false
    private var inspectGeneration: UInt64 = 0
    private var onUpdate: ((DetectedTextFieldSnapshot?, EventKind) -> Void)?
    private nonisolated static let inspectQueue = DispatchQueue(label: "com.pastearc.ax-inspect", qos: .userInitiated)

    #if DIRECT_DISTRIBUTION
    private enum WebAXEnableMode: Sendable {
        case none
        case manualOnly
        case enhancedAndManual
    }

    /// Maps PID -> process launch timestamp so terminated/reused PIDs never leak or skip web-AX enablement.
    private static var enabledWebAccessibilityPIDs: [pid_t: TimeInterval] = [:]

    /// Interactive non-text controls that MUST NEVER walk up ancestors to match an enclosing editable container
    /// (prevents false triggers inside Chrome Extensions menus, toolbars, popovers, dialogs, and rich-text toolbars).
    private nonisolated static let nonTextControlRoles: Set<String> = [
        "AXMenu",
        "AXMenuItem",
        "AXMenuBar",
        "AXMenuBarItem",
        "AXMenuButton",
        "AXPopUpButton",
        "AXButton",
        "AXCheckBox",
        "AXRadioButton",
        "AXSwitch",
        "AXSlider",
        "AXIncrementor",
        "AXColorWell",
        "AXDisclosureTriangle",
        "AXTab",
        "AXTabGroup",
        "AXToolbar",
        "AXScrollBar",
        "AXSplitter",
        "AXImage",
        "AXProgressIndicator",
        "AXBusyIndicator",
        "AXPopover",
        "AXSheet"
    ]

    /// Known Chromium, Electron, Gecko, and WebKit browser/app bundle identifiers that require
    /// `AXEnhancedUserInterface` and/or `AXManualAccessibility` before exposing web text boxes.
    private static let webAccessibilityBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "company.thebrowser.Browser", // Arc
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi",
        "org.chromium.Chromium",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "app.zen-browser.zen",
        "com.kagi.kagimacOS", // Orion
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
        "com.microsoft.teams2",
        "us.zoom.xos",
        "notion.id",
        "md.obsidian",
        "com.figma.Desktop",
        "com.linear",
        "net.whatsapp.WhatsApp",
        "ru.keepcoder.Telegram",
        "com.openai.chat",
        "com.anthropic.claudefordesktop"
    ]

    private nonisolated static let observedNotifications: [String] = [
        kAXFocusedUIElementChangedNotification,
        kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification
    ]
    #endif

    public init() {}

    public var isActive: Bool { isRunning }

    public func start(onUpdate: @escaping @MainActor (DetectedTextFieldSnapshot?, EventKind) -> Void) {
        stop()
        #if DIRECT_DISTRIBUTION
        guard AXIsProcessTrusted() else { return }
        self.isRunning = true
        self.onUpdate = onUpdate

        let nc = NSWorkspace.shared.notificationCenter
        resources.workspaceObserver = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.attachToFrontmostExternalApp()
                self?.scheduleInspect(eventKind: .focusOrAppChanged, delayMs: 45)
            }
        }

        resources.hideAppObserver = nc.addObserver(
            forName: NSWorkspace.didHideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let hiddenApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let hiddenPID = hiddenApp?.processIdentifier ?? 0
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                if hiddenPID == self.resources.observedPID {
                    self.onUpdate?(nil, .focusOrAppChanged)
                }
                self.scheduleInspect(eventKind: .focusOrAppChanged, delayMs: 60)
            }
        }

        resources.terminateAppObserver = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let termApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let termPID = termApp?.processIdentifier ?? 0
            Task { @MainActor [weak self] in
                if termPID > 0 {
                    Self.enabledWebAccessibilityPIDs.removeValue(forKey: termPID)
                }
                guard let self, self.isRunning else { return }
                if termPID == self.resources.observedPID {
                    self.stopAXObserver()
                    self.onUpdate?(nil, .focusOrAppChanged)
                }
                self.scheduleInspect(eventKind: .focusOrAppChanged, delayMs: 60)
            }
        }

        resources.spaceChangeObserver = nc.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.onUpdate?(nil, .focusOrAppChanged)
                self.attachToFrontmostExternalApp()
                self.scheduleInspect(eventKind: .focusOrAppChanged, delayMs: 120)
            }
        }

        // Passive mouse-up check (0% idle CPU) catches clicks inside Chromium/Electron/WebView composers
        // AND detects newly opened popovers/context menus immediately.
        resources.mouseUpToken = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleInspect(eventKind: .focusOrAppChanged, delayMs: 60)
            }
        }

        attachToFrontmostExternalApp()
        scheduleInspect(eventKind: .focusOrAppChanged, delayMs: 80)
        #endif
    }

    public func stop() {
        isRunning = false
        inspectGeneration &+= 1
        pendingEventKind = nil
        resources.teardownAll()
        onUpdate = nil
    }

    /// Triggers an immediate on-demand inspection of the current frontmost external app.
    public func refreshNow() {
        guard isRunning else { return }
        resources.debounceTask?.cancel()
        resources.debounceTask = nil
        pendingEventKind = nil
        attachToFrontmostExternalApp()
        performInspect(eventKind: .focusOrAppChanged)
    }

    private func scheduleInspect(eventKind: EventKind, delayMs: Int) {
        guard isRunning else { return }
        // Never allow a lower-priority notification (e.g., valueChanged) to downgrade an in-flight focus change.
        let effectiveKind: EventKind
        if let pending = pendingEventKind, pending.priority > eventKind.priority {
            effectiveKind = pending
        } else {
            effectiveKind = eventKind
        }
        pendingEventKind = effectiveKind
        resources.debounceTask?.cancel()
        resources.debounceTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.isRunning else { return }
            let resolvedKind = self.pendingEventKind ?? effectiveKind
            self.pendingEventKind = nil
            self.performInspect(eventKind: resolvedKind)
        }
    }

    private func performInspect(eventKind: EventKind) {
        guard isRunning else { return }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              !frontApp.isHidden,
              frontApp.bundleIdentifier != Bundle.main.bundleIdentifier else {
            inspectGeneration &+= 1
            onUpdate?(nil, eventKind)
            return
        }
        #if DIRECT_DISTRIBUTION
        let pid = frontApp.processIdentifier
        let bundleID = frontApp.bundleIdentifier
        let appName = frontApp.localizedName
        let launchTS = frontApp.launchDate?.timeIntervalSince1970 ?? 0
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else {
            onUpdate?(nil, eventKind)
            return
        }
        let screenFrames = screens.map(\.frame)
        let secureActive = IsSecureEventInputEnabled()
        let webAXMode = Self.claimWebAccessibilityEnablement(pid: pid, bundleID: bundleID, launchTimestamp: launchTS)
        inspectGeneration &+= 1
        let gen = inspectGeneration
        Self.inspectQueue.async { [weak self] in
            let snapshot = Self.inspectFocusedTextFieldCore(
                forPID: pid,
                bundleID: bundleID,
                appName: appName,
                screenFrames: screenFrames,
                primaryHeight: primaryHeight,
                secureActive: secureActive,
                webAXMode: webAXMode
            )
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.inspectGeneration == gen else { return }
                self.onUpdate?(snapshot, eventKind)
            }
        }
        #else
        onUpdate?(nil, eventKind)
        #endif
    }

    private func attachToFrontmostExternalApp() {
        #if DIRECT_DISTRIBUTION
        guard isRunning, AXIsProcessTrusted() else {
            stopAXObserver()
            return
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              !frontApp.isHidden,
              frontApp.bundleIdentifier != Bundle.main.bundleIdentifier else {
            stopAXObserver()
            return
        }
        let pid = frontApp.processIdentifier
        guard pid > 0, pid != resources.observedPID || resources.axObserver == nil else { return }
        stopAXObserver()

        var newObserver: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let detector = Unmanaged<FocusedTextFieldDetector>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            let kind: EventKind
            if notifName == kAXWindowMovedNotification || notifName == kAXWindowResizedNotification {
                kind = .windowGeometryChanged
            } else if notifName == kAXValueChangedNotification {
                kind = .valueChanged
            } else {
                kind = .focusOrAppChanged
            }
            Task { @MainActor in
                let delay: Int = switch kind {
                case .windowGeometryChanged: 24
                case .valueChanged: 220
                case .focusOrAppChanged: 35
                }
                detector.scheduleInspect(eventKind: kind, delayMs: delay)
            }
        }
        guard AXObserverCreate(pid, callback, &newObserver) == .success, let newObserver else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        let launchTS = frontApp.launchDate?.timeIntervalSince1970 ?? 0
        let newlyEnabledWebAX = Self.enableWebAccessibilityIfNeeded(
            on: appElement,
            pid: pid,
            bundleID: frontApp.bundleIdentifier,
            launchTimestamp: launchTS
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        for notif in Self.observedNotifications {
            _ = AXObserverAddNotification(newObserver, appElement, notif as CFString, selfPtr)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
        resources.axObserver = newObserver
        resources.observedAppElement = appElement
        resources.observedPID = pid

        // Chromium/Electron build their accessibility tree asynchronously after AXEnhancedUserInterface is first set.
        if newlyEnabledWebAX {
            resources.webAccessibilityFollowUpTask?.cancel()
            resources.webAccessibilityFollowUpTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.isRunning, self.resources.observedPID == pid else { return }
                self.performInspect(eventKind: .focusOrAppChanged)
            }
        }
        #endif
    }

    private func stopAXObserver() {
        resources.teardownAX()
    }

    #if DIRECT_DISTRIBUTION
    private static func claimWebAccessibilityEnablement(
        pid: pid_t,
        bundleID: String?,
        launchTimestamp: TimeInterval
    ) -> WebAXEnableMode {
        if let recorded = enabledWebAccessibilityPIDs[pid], abs(recorded - launchTimestamp) < 1.0 {
            return .none
        }
        if enabledWebAccessibilityPIDs.count > 128 {
            let livePIDs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
            enabledWebAccessibilityPIDs = enabledWebAccessibilityPIDs.filter { livePIDs.contains($0.key) }
        }
        enabledWebAccessibilityPIDs[pid] = launchTimestamp
        if let bundleID, webAccessibilityBundleIDs.contains(bundleID) {
            return .enhancedAndManual
        }
        return .manualOnly
    }

    private nonisolated static func applyWebAccessibilityMode(_ mode: WebAXEnableMode, to appElement: AXUIElement) {
        switch mode {
        case .none:
            break
        case .manualOnly:
            _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        case .enhancedAndManual:
            _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    @discardableResult
    private static func enableWebAccessibilityIfNeeded(
        on appElement: AXUIElement,
        pid: pid_t,
        bundleID: String?,
        launchTimestamp: TimeInterval
    ) -> Bool {
        let mode = claimWebAccessibilityEnablement(pid: pid, bundleID: bundleID, launchTimestamp: launchTimestamp)
        applyWebAccessibilityMode(mode, to: appElement)
        return mode == .enhancedAndManual
    }

    /// Returns `true` when a generic container (`AXGroup` / `AXGenericElement`) actually exposes text-cursor
    /// or character-count semantics (contenteditable inputs) rather than being a plain UI menu/popover container.
    private nonisolated static func hasTextSelectionCapability(_ element: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &ref) == .success {
            return true
        }
        if AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &ref) == .success {
            return true
        }
        if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &ref) == .success {
            return true
        }
        return false
    }

    private nonisolated static func isElementEditable(_ element: AXUIElement, role: String?) -> Bool {
        // Never treat a full webpage/extension viewport (`AXWebArea`) or non-text control as a text box.
        if let role, role == "AXWebArea" || nonTextControlRoles.contains(role) {
            return false
        }

        // Reject explicitly disabled controls (e.g., disabled inputs or inactive fields).
        var enabledRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef) == .success,
           let isEnabled = enabledRef as? Bool, !isEnabled {
            return false
        }

        let isStandardTextRole = (role == kAXTextFieldRole as String)
            || (role == kAXTextAreaRole as String)
            || (role == kAXComboBoxRole as String)
            || (role == "AXSearchField")

        // Honor explicit AXEditable when exposed by AppKit, WebKit, or Chromium.
        var editableRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &editableRef) == .success,
           let flag = editableRef as? Bool {
            return flag
        }

        var valueSettable = DarwinBoolean(false)
        let valueSettableErr = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &valueSettable)

        if isStandardTextRole {
            // Reject read-only NSTextField / NSTextView (e.g., Mail viewer, selectable labels, consoles).
            // Chromium/Electron rich editors often expose AXValue as non-settable while AXSelectedText IS settable.
            if valueSettableErr == .success && !valueSettable.boolValue {
                var selSettable = DarwinBoolean(false)
                let selErr = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &selSettable)
                if selErr == .success && selSettable.boolValue {
                    return true
                }
                return false
            }
            return true
        }

        if valueSettableErr == .success,
           valueSettable.boolValue,
           (role == "AXGroup" || role == "AXGenericElement"),
           hasTextSelectionCapability(element) {
            return true
        }
        return false
    }

    private nonisolated static func copyAppKitFrame(
        of element: AXUIElement,
        screenFrames: [CGRect],
        primaryHeight: CGFloat,
        maxReasonableHeight: CGFloat = 1600
    ) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              let pos = AXSafeCast.point(posRef),
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let size = AXSafeCast.size(sizeRef),
              size.width > 0, size.height > 0 else {
            return nil
        }
        let appKitFrame = CGRect(
            x: pos.x,
            y: primaryHeight - (pos.y + size.height),
            width: size.width,
            height: size.height
        )
        guard CaretAnchorResolver.isAppKitRectOnAnyScreen(
            appKitFrame,
            screenFrames: screenFrames,
            maxReasonableHeight: maxReasonableHeight
        ) else {
            return nil
        }
        return appKitFrame
    }

    /// Resolves the enclosing AXWindow of the focused element and verifies it matches the app's
    /// active `kAXFocusedWindowAttribute` (blocking stale background text boxes while a Chrome Extensions
    /// bubble, Downloads popover, Sheet, or Dialog is open on top).
    private nonisolated static func resolveEnclosingWindowState(
        element: AXUIElement,
        appElement: AXUIElement,
        screenFrames: [CGRect],
        primaryHeight: CGFloat
    ) -> (isValidAndFocused: Bool, frame: CGRect?) {
        var elemWindow: AXUIElement?
        var elemWinRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &elemWinRef) == .success {
            elemWindow = AXSafeCast.element(elemWinRef)
        }

        var focusedWindow: AXUIElement?
        var focusedWinRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWinRef) == .success {
            focusedWindow = AXSafeCast.element(focusedWinRef)
        }

        let elemWinFrame = elemWindow.flatMap {
            copyAppKitFrame(of: $0, screenFrames: screenFrames, primaryHeight: primaryHeight, maxReasonableHeight: 4000)
        }
        let focusedWinFrame = focusedWindow.flatMap {
            copyAppKitFrame(of: $0, screenFrames: screenFrames, primaryHeight: primaryHeight, maxReasonableHeight: 4000)
        }

        // Compare window frames instead of strict CFEqual because Chromium/Electron can return
        // distinct AXUIElement wrappers for the same native window.
        // Allow embedded sub-frames contained inside focusedWinFrame, while blocking a background
        // main window when a smaller focused popover/dialog (e.g. Chrome Extensions bubble) is active.
        if let eFrame = elemWinFrame, let fFrame = focusedWinFrame {
            let sameWindow = abs(eFrame.origin.x - fFrame.origin.x) <= 48
                && abs(eFrame.origin.y - fFrame.origin.y) <= 48
                && abs(eFrame.width - fFrame.width) <= 48
                && abs(eFrame.height - fFrame.height) <= 48
            let isSubframeOfFocused = fFrame.insetBy(dx: -16, dy: -16).contains(eFrame)
            if !sameWindow && !isSubframeOfFocused {
                return (false, nil)
            }
        }

        guard let win = elemWindow ?? focusedWindow else { return (true, nil) }

        var minRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success,
           let minimized = minRef as? Bool, minimized {
            return (false, nil)
        }
        return (true, elemWinFrame ?? focusedWinFrame)
    }

    /// Zero-false-positive popup/context-menu check (~0.05ms, no Screen Recording required):
    /// checks strictly for an active popup/context menu (`layer >= 101`) owned by `targetPID`
    /// that overlaps the text box or its outer lip. Never inspects other apps' windows or
    /// transparent click-through compositor/utility overlays (`layer < 101`), since the hook
    /// already sits cleanly at `.floating` (level 3).
    private nonisolated static func hasOpenPopupMenuOverField(
        textBoxFrame: CGRect,
        targetPID: pid_t,
        primaryHeight: CGFloat
    ) -> Bool {
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        let hookLipProbe = textBoxFrame.insetBy(dx: -4, dy: -26)

        for info in windowList {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer < 101 { continue }

            let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            if ownerPID != targetPID { continue }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            if alpha <= 0.1 { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzRect = CGRect(dictionaryRepresentation: boundsDict),
                  quartzRect.width >= 60, quartzRect.height >= 30 else {
                continue
            }

            let appKitRect = CGRect(
                x: quartzRect.origin.x,
                y: primaryHeight - (quartzRect.origin.y + quartzRect.height),
                width: quartzRect.width,
                height: quartzRect.height
            )
            if appKitRect.intersects(hookLipProbe) {
                return true
            }
        }
        return false
    }

    private nonisolated static func inspectFocusedTextFieldCore(
        forPID pid: pid_t,
        bundleID: String?,
        appName: String?,
        screenFrames: [CGRect],
        primaryHeight: CGFloat,
        secureActive: Bool,
        webAXMode: WebAXEnableMode
    ) -> DetectedTextFieldSnapshot? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard AXIsProcessTrusted(), pid > 0, pid != ownPID else {
            return nil
        }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        applyWebAccessibilityMode(webAXMode, to: appElement)

        var focusedElement: AXUIElement?
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let element = AXSafeCast.element(focusedRef) {
            focusedElement = element
        } else {
            let systemWide = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(systemWide, 0.15)
            var sysRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &sysRef) == .success,
               let candidate = AXSafeCast.element(sysRef) {
                var candidatePID: pid_t = 0
                // Strictly require the system-wide focused element to belong to the active frontmost app.
                if AXUIElementGetPid(candidate, &candidatePID) == .success, candidatePID == pid {
                    focusedElement = candidate
                }
            }
        }
        guard let initialElement = focusedElement else { return nil }

        // Walk up at most 4 ancestors so web/Electron contenteditable child nodes (e.g. AXStaticText inside AXTextArea/AXGroup)
        // resolve cleanly to their enclosing editable text box container with a valid bounding frame.
        var candidate: AXUIElement = initialElement
        var resolvedElement: AXUIElement?
        var resolvedRole: String?
        var resolvedSubrole: String?
        var resolvedFrame: CGRect?

        for depth in 0..<5 {
            let role = copyStringAttribute(candidate, attribute: kAXRoleAttribute as CFString)
            let subrole = copyStringAttribute(candidate, attribute: kAXSubroleAttribute as CFString)

            // Immediately bail on password / secure text fields at any level
            if secureActive || subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField" {
                return DetectedTextFieldSnapshot(
                    pid: pid,
                    bundleIdentifier: bundleID,
                    appName: appName,
                    role: role,
                    subrole: subrole,
                    isEditable: false,
                    isSecureInputEnabled: true,
                    textLength: 0,
                    elementFrame: .zero,
                    isRTL: false
                )
            }

            // If the directly focused element is a non-text interactive control (menu item, button, tab, link, etc.),
            // bail immediately without walking up to an enclosing container.
            if depth == 0, let role, nonTextControlRoles.contains(role) {
                return nil
            }

            if isElementEditable(candidate, role: role),
               let frame = copyAppKitFrame(of: candidate, screenFrames: screenFrames, primaryHeight: primaryHeight),
               frame.width >= 90, frame.height >= 18 {
                resolvedElement = candidate
                resolvedRole = role
                resolvedSubrole = subrole
                resolvedFrame = frame
                break
            }

            // Stop walking if we reached a window, popover, menu, or application boundary
            if depth == 4
                || role == kAXWindowRole as String
                || role == kAXApplicationRole as String
                || role == "AXWebArea"
                || role == "AXPopover"
                || role == "AXSheet"
                || role == "AXMenu" {
                break
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(candidate, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = AXSafeCast.element(parentRef) else {
                break
            }
            candidate = parent
        }

        guard let element = resolvedElement, var appKitFrame = resolvedFrame else {
            return nil
        }

        // Reject minimized windows, background windows behind a focused popover/dialog,
        // or text inputs scrolled completely outside their enclosing window bounds.
        let windowState = resolveEnclosingWindowState(
            element: element,
            appElement: appElement,
            screenFrames: screenFrames,
            primaryHeight: primaryHeight
        )
        guard windowState.isValidAndFocused else {
            return nil
        }
        if let winFrame = windowState.frame {
            let clipped = appKitFrame.intersection(winFrame)
            guard !clipped.isNull, clipped.width >= 90, clipped.height >= 18 else {
                return nil
            }
            // Clamp tall scrolled containers to their visible window slice so the hook stays inside the window edge.
            appKitFrame = clipped
        }

        // Reject only if an active popup/context menu of the same app is overlapping the text box or its lip.
        if hasOpenPopupMenuOverField(
            textBoxFrame: appKitFrame,
            targetPID: pid,
            primaryHeight: primaryHeight
        ) {
            return nil
        }

        // Inspect text length & UAX #9 BiDi RTL directionality without copying massive editor documents over AX IPC.
        var textLength = 0
        var isRTL = false
        var numCharsRef: CFTypeRef?
        let fastCharCount: Int? = (AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &numCharsRef) == .success)
            ? (numCharsRef as? NSNumber)?.intValue
            : nil
        if let fastCharCount, fastCharCount > 2048 {
            textLength = fastCharCount
        } else if let valueStr = copyStringAttribute(element, attribute: kAXValueAttribute as CFString)
            ?? copyStringAttribute(initialElement, attribute: kAXValueAttribute as CFString) {
            textLength = fastCharCount ?? valueStr.count
            if !valueStr.isEmpty {
                isRTL = SearchTextNormalizer.prefersRightToLeft(String(valueStr.prefix(256)))
            }
        } else if let fastCharCount {
            textLength = fastCharCount
        }

        return DetectedTextFieldSnapshot(
            pid: pid,
            bundleIdentifier: bundleID,
            appName: appName,
            role: resolvedRole,
            subrole: resolvedSubrole,
            isEditable: true,
            isSecureInputEnabled: false,
            textLength: textLength,
            elementFrame: appKitFrame,
            isRTL: isRTL,
            windowFrame: windowState.frame
        )
    }
    #endif

    public static func inspectFocusedTextField(
        forPID pid: pid_t,
        bundleID: String?,
        appName: String?,
        launchTimestamp: TimeInterval = 0
    ) -> DetectedTextFieldSnapshot? {
        #if DIRECT_DISTRIBUTION
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return nil }
        let webAXMode = claimWebAccessibilityEnablement(pid: pid, bundleID: bundleID, launchTimestamp: launchTimestamp)
        return inspectFocusedTextFieldCore(
            forPID: pid,
            bundleID: bundleID,
            appName: appName,
            screenFrames: screens.map(\.frame),
            primaryHeight: primaryHeight,
            secureActive: IsSecureEventInputEnabled(),
            webAXMode: webAXMode
        )
        #else
        return nil
        #endif
    }

    #if DIRECT_DISTRIBUTION
    private nonisolated static func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success,
              let str = ref as? String else {
            return nil
        }
        return str
    }
    #endif
}
