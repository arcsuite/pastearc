import AppKit
import ApplicationServices
import Carbon
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices

/// Non-activating click-through floating panel for the whisper-quiet Finder Cut Liquid Glass pill.
private final class FinderCutHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Observable
final class FinderCutHUDViewModel {
    var title: String = ""
    var subtitle: String = "⌘V to Move · Esc to Cancel"
    var compactLabel: String = ""
    var isMovedState: Bool = false
    var isInfoNotice: Bool = false
    var isStickyMini: Bool = false
    var hudSize: FinderCutHUDSize = .standard
    var hudPosition: FinderCutHUDPosition = .bottomCenter
    var isSolid: Bool = false
    var fontScale: CGFloat = 1.0
    var isVisible: Bool = false
}

/// Native macOS Finder Cut (`⌘X` → `⌘V` Move) controller.
/// - 0% idle CPU outside Finder: CGEventTap & pasteboard watcher are active ONLY while `com.apple.finder` is frontmost.
/// - Zero text-editing or auxiliary window conflict: bypasses `AXTextField`/`AXTextArea`/`AXSearchField`/`AXComboBox`
///   AND Finder dialogs/sheets/Quick Look/Get Info windows.
/// - Zero filesystem hacks: translates `⌘X` → `⌘C` and `⌘V` → `⌥⌘V` (Finder's native Move Item Here)
///   using `.privateState` isolated event sources so held physical modifiers never leak or stick.
/// - Full edge-case resilience: autorepeat suppression, rapid `⌘X`→`⌘V` synchronous promotion, same-folder guard,
///   read-only volume (DMG) fallback, deleted-source detection, and active Finder window multi-monitor anchoring.
@MainActor
public final class FinderCutController {
    /// Shared `eventSourceUserData` tag (`"PARC"`) so FinderCut ignores all PasteArc synthetic keystrokes.
    public nonisolated static let syntheticEventTag: Int64 = PasteArcSyntheticEvent.tag

    private static let keyCodeC: Int64 = FinderCutPolicy.keyCodeC
    private static let keyCodeV: Int64 = FinderCutPolicy.keyCodeV

    private var stateMachine = FinderCutSessionStateMachine()
    private var cutFileURLs: [URL] = []
    private var lastMoveTriggeredAt: Date = .distantPast

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var appActivateObserver: (any NSObjectProtocol)?
    private let accessibilityGrantObserver = AccessibilityGrantObserver()

    private var pasteboardWatchTimer: Timer?
    private var capturePollTask: Task<Void, Never>?
    private var hudAutoDismissTask: Task<Void, Never>?
    private var hudVisibilityGeneration: UInt64 = 0
    private var hudPanel: FinderCutHUDPanel?
    private let hudViewModel = FinderCutHUDViewModel()

    private var isStarted: Bool = false
    private var isFinderFrontmost: Bool = false

    // Configuration providers injected by PasteArcApp
    private var isEnabledProvider: (() -> Bool)?
    private var showHUDProvider: (() -> Bool)?
    private var stickyMiniPillProvider: (() -> Bool)?
    private var hudPositionProvider: (() -> FinderCutHUDPosition)?
    private var hudSizeProvider: (() -> FinderCutHUDSize)?
    private var hapticEnabledProvider: (() -> Bool)?
    private var soundEnabledProvider: (() -> Bool)?
    private var cancelOnEscapeProvider: (() -> Bool)?
    private var skipHistoryProvider: (() -> Bool)?
    private var isSolidProvider: (() -> Bool)?
    private var fontScaleProvider: (() -> CGFloat)?
    private var hideInScreenSharingProvider: (() -> Bool)?
    private var isAnySurfaceVisibleProvider: (() -> Bool)?
    private var isPasteSequenceHijackingProvider: (() -> Bool)?
    private var onActiveCutStateChanged: ((String?, Int) -> Void)?
    private var onAccessibilityBecameGranted: (() -> Void)?

    public init() {}

    public func start(
        isEnabledProvider: @escaping @MainActor () -> Bool,
        showHUDProvider: @escaping @MainActor () -> Bool,
        stickyMiniPillProvider: @escaping @MainActor () -> Bool,
        hudPositionProvider: @escaping @MainActor () -> FinderCutHUDPosition,
        hudSizeProvider: @escaping @MainActor () -> FinderCutHUDSize,
        hapticEnabledProvider: @escaping @MainActor () -> Bool,
        soundEnabledProvider: @escaping @MainActor () -> Bool = { true },
        cancelOnEscapeProvider: @escaping @MainActor () -> Bool,
        skipHistoryProvider: @escaping @MainActor () -> Bool,
        isSolidProvider: @escaping @MainActor () -> Bool,
        fontScaleProvider: @escaping @MainActor () -> CGFloat,
        hideInScreenSharingProvider: @escaping @MainActor () -> Bool,
        isAnySurfaceVisibleProvider: @escaping @MainActor () -> Bool,
        isPasteSequenceHijackingProvider: @escaping @MainActor () -> Bool,
        onActiveCutStateChanged: (@MainActor (String?, Int) -> Void)? = nil,
        onAccessibilityBecameGranted: (@MainActor () -> Void)? = nil
    ) {
        self.isEnabledProvider = isEnabledProvider
        self.showHUDProvider = showHUDProvider
        self.stickyMiniPillProvider = stickyMiniPillProvider
        self.hudPositionProvider = hudPositionProvider
        self.hudSizeProvider = hudSizeProvider
        self.hapticEnabledProvider = hapticEnabledProvider
        self.soundEnabledProvider = soundEnabledProvider
        self.cancelOnEscapeProvider = cancelOnEscapeProvider
        self.skipHistoryProvider = skipHistoryProvider
        self.isSolidProvider = isSolidProvider
        self.fontScaleProvider = fontScaleProvider
        self.hideInScreenSharingProvider = hideInScreenSharingProvider
        self.isAnySurfaceVisibleProvider = isAnySurfaceVisibleProvider
        self.isPasteSequenceHijackingProvider = isPasteSequenceHijackingProvider
        self.onActiveCutStateChanged = onActiveCutStateChanged
        self.onAccessibilityBecameGranted = onAccessibilityBecameGranted

        isStarted = true
        isFinderFrontmost = FinderCutPolicy.isFinderBundleID(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        installWorkspaceObserver()
        syncRunningState()
    }

    public func stop() {
        isStarted = false
        removeWorkspaceObserver()
        accessibilityGrantObserver.stop()
        teardownEventTap()
        cancelCutSession(hideHUD: true)
    }

    public func refreshConfiguration() {
        syncRunningState()
        if !(showHUDProvider?() ?? true) {
            hideHUD(immediate: true)
        } else if stateMachine.hasActiveCut && isFinderFrontmost {
            repositionHUDIfVisible()
        }
    }

    public func updateScreenSharingProtection(_ hide: Bool) {
        hudPanel?.sharingType = hide ? .none : .readOnly
    }

    public func updateDisplayEnvironment() {
        hudViewModel.isSolid = isSolidProvider?() ?? false
        hudViewModel.fontScale = fontScaleProvider?() ?? 1.0
        hudViewModel.hudSize = hudSizeProvider?() ?? .standard
        repositionHUDIfVisible()
    }

    /// Re-clamps or repositions any visible capsule cleanly when monitors are connected, unplugged, or resized.
    public func reclampForScreenParametersChanged() {
        repositionHUDIfVisible()
    }

    /// Disarms any pending Cut session when the Mac sleeps or locks so stale cuts never fire unexpectedly later.
    public func handleSystemSleepOrLock() {
        cancelCutSession(hideHUD: true)
    }

    /// Disarms the active Cut session from UI controls (e.g. Menu Bar popover "Keep Copy").
    public func cancelActiveCutFromUI() {
        cancelCutSession(hideHUD: true)
    }

    /// Temporarily tucks the Finder Cut HUD away while another PasteArc surface (Revolver, Shake Wheel, Menu Bar) is visible.
    public func dismissHUDForActiveSurface() {
        hideHUD(immediate: true)
    }

    /// Restores the sticky mini-pill if a Cut session is still armed in Finder after another PasteArc surface dismisses.
    public func restoreHUDIfActiveAfterSurfaceDismiss() {
        guard isFinderFrontmost, stateMachine.hasActiveCut,
              (showHUDProvider?() ?? true), (stickyMiniPillProvider?() ?? true),
              let label = stateMachine.activeCutLabel else {
            return
        }
        let cancelHint = (cancelOnEscapeProvider?() ?? true) ? "⌘V to Move · Esc to Cancel" : "⌘V in Finder to Move"
        showHUD(
            title: "Cut · \(label)",
            subtitle: cancelHint,
            compactLabel: label,
            isMovedState: false,
            isInfoNotice: false,
            isStickyMini: true,
            autoHideAfter: nil,
            morphToStickyAfterDelay: false
        )
    }

    /// Shows a brief live preview of the Finder Cut capsule at the user's chosen screen position & size.
    public func previewHUD() {
        guard showHUDProvider?() ?? true else { return }
        let cancelHint = (cancelOnEscapeProvider?() ?? true) ? "⌘V to Move · Esc to Cancel" : "⌘V in Finder to Move"
        showHUD(
            title: "Cut · Presentation.pdf",
            subtitle: cancelHint,
            compactLabel: "Presentation.pdf",
            isMovedState: false,
            isInfoNotice: false,
            isStickyMini: false,
            autoHideAfter: 2.0,
            morphToStickyAfterDelay: false
        )
    }

    /// Queried by `PasteboardMonitor` before reading pasteboard payloads so temporary Cut-only copies
    /// don't clutter PasteArc's clipboard history with soon-to-be-stale file paths.
    public func shouldSuppressClipboardCapture(changeCount: Int) -> Bool {
        let skip = skipHistoryProvider?() ?? true
        return stateMachine.shouldSuppressHistoryCapture(changeCount: changeCount, skipHistoryEnabled: skip)
    }

    // MARK: - Lifecycle & Zero-CPU Scoping

    private func installWorkspaceObserver() {
        removeWorkspaceObserver()
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                let nowFinder = FinderCutPolicy.isFinderBundleID(bundleID)
                self.isFinderFrontmost = nowFinder
                self.syncTapEnabledState()

                if !nowFinder {
                    // 0.00% background CPU outside Finder: pause watcher & gently tuck HUD away
                    self.stopPasteboardWatcher()
                    self.hideHUD(immediate: false)
                } else if self.stateMachine.hasActiveCut {
                    // Single instant validation upon returning to Finder (pasteboard + TTL + source existence)
                    let changed = self.stateMachine.invalidateIfPasteboardChanged(currentChangeCount: NSPasteboard.general.changeCount)
                    let expired = self.stateMachine.invalidateIfExpired()
                    let sourcesMissing = !self.anyCutSourceStillExists()
                    if changed || expired || sourcesMissing {
                        self.cancelCutSession(hideHUD: true)
                    } else {
                        self.startPasteboardWatcher()
                        if (self.showHUDProvider?() ?? true) && (self.stickyMiniPillProvider?() ?? true),
                           let label = self.stateMachine.activeCutLabel {
                            let cancelHint = (self.cancelOnEscapeProvider?() ?? true) ? "⌘V to Move · Esc to Cancel" : "⌘V in Finder to Move"
                            self.showHUD(
                                title: "Cut · \(label)",
                                subtitle: cancelHint,
                                compactLabel: label,
                                isMovedState: false,
                                isInfoNotice: false,
                                isStickyMini: true,
                                autoHideAfter: nil,
                                morphToStickyAfterDelay: false
                            )
                        }
                    }
                }
            }
        }
    }

    private func removeWorkspaceObserver() {
        if let obs = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appActivateObserver = nil
        }
    }

    private func syncRunningState() {
        guard isStarted else {
            accessibilityGrantObserver.stop()
            teardownEventTap()
            cancelCutSession(hideHUD: true)
            return
        }
        let enabled = isEnabledProvider?() ?? false
        guard enabled, AccessibilityPermissionHelper.isDirectBuild else {
            accessibilityGrantObserver.stop()
            teardownEventTap()
            cancelCutSession(hideHUD: true)
            return
        }
        guard AccessibilityPermissionHelper.isAccessibilityGranted else {
            teardownEventTap()
            cancelCutSession(hideHUD: true)
            accessibilityGrantObserver.start { [weak self] in
                guard let self, AccessibilityPermissionHelper.isAccessibilityGranted else { return }
                self.accessibilityGrantObserver.stop()
                self.onAccessibilityBecameGranted?()
                self.syncRunningState()
            }
            return
        }
        accessibilityGrantObserver.stop()
        syncTapEnabledState()
    }

    private var shouldEventTapBeActive: Bool {
        isStarted
            && (isEnabledProvider?() ?? false)
            && AccessibilityPermissionHelper.isDirectBuild
            && isFinderFrontmost
            && AccessibilityPermissionHelper.isAccessibilityGranted
    }

    private func installEventTapIfNeeded() {
        guard eventTap == nil else { return }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<FinderCutController>.fromOpaque(userInfo).takeUnretainedValue()
                let typeRaw = type.rawValue
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let flagsRaw = event.flags.rawValue
                let userData = event.getIntegerValueField(.eventSourceUserData)
                let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                var unicodeBuf: [UniChar] = [0, 0, 0, 0]
                var actualLen: Int = 0
                event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &actualLen, unicodeString: &unicodeBuf)
                let firstUnit: UInt16 = actualLen > 0 ? unicodeBuf[0] : 0
                let shouldSwallow = MainActor.assumeIsolated {
                    controller.handleTapEvent(
                        typeRaw: typeRaw,
                        keyCode: keyCode,
                        flagsRaw: flagsRaw,
                        userData: userData,
                        isAutorepeat: isAutorepeat,
                        firstUnicodeUnit: firstUnit
                    )
                }
                return shouldSwallow ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        eventTap = tap
        runLoopSource = source
    }

    private func teardownEventTap() {
        let tap = eventTap
        let source = runLoopSource
        eventTap = nil
        runLoopSource = nil
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }

    private func syncTapEnabledState() {
        if shouldEventTapBeActive {
            installEventTapIfNeeded()
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        } else {
            teardownEventTap()
        }
    }

    // MARK: - Key Interception (Finder Only)

    /// Returns `true` if the event should be swallowed (`nil`), or `false` to pass through untouched.
    private func handleTapEvent(
        typeRaw: UInt32,
        keyCode: Int64,
        flagsRaw: UInt64,
        userData: Int64,
        isAutorepeat: Bool,
        firstUnicodeUnit: UInt16
    ) -> Bool {
        if typeRaw == CGEventType.tapDisabledByTimeout.rawValue {
            if let tap = eventTap, shouldEventTapBeActive {
                CGEvent.tapEnable(tap: tap, enable: true)
            } else {
                teardownEventTap()
            }
            return false
        }
        if typeRaw == CGEventType.tapDisabledByUserInput.rawValue {
            // Never call CGEvent.tapEnable(..., enable: false) here: SkyLight delivers
            // tapDisabledByUserInput in response to tapEnable(enable: false), causing a 60%+ CPU spin loop.
            return false
        }
        guard typeRaw == CGEventType.keyDown.rawValue else {
            return false
        }

        let isSynthetic = (userData == Self.syntheticEventTag)
        if isSynthetic {
            return false
        }

        let flags = CGEventFlags(rawValue: flagsRaw).intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        let isEnabled = isEnabledProvider?() ?? false
        let surfaceVisible = isAnySurfaceVisibleProvider?() ?? false

        let lowerChar: Character? = {
            guard firstUnicodeUnit > 0, let scalar = UnicodeScalar(firstUnicodeUnit) else { return nil }
            return Character(scalar).lowercased().first
        }()
        let intent = FinderCutPolicy.resolveKeyIntent(keyCode: keyCode, lowercaseLatinChar: lowerChar)

        // 1. Escape in Finder -> cancel active Cut session cleanly (pass Esc through to Finder)
        if intent == .escape && flags.isEmpty {
            let isEditing = isFocusedElementTextEditable()
            if FinderCutPolicy.shouldCancelOnEscape(
                isEnabled: isEnabled,
                cancelOnEscapeEnabled: cancelOnEscapeProvider?() ?? true,
                isFinderFrontmost: isFinderFrontmost,
                isEditingText: isEditing,
                isAnyPasteArcSurfaceVisible: surfaceVisible,
                hasActiveCut: stateMachine.hasActiveCut
            ) {
                cancelCutSession(hideHUD: true)
                if hapticEnabledProvider?() ?? true {
                    HapticDetentEngine.deleteSnap()
                }
            }
            return false
        }

        // Only pure Cmd+X, Cmd+C, or Cmd+V (no Shift, Option, or Control)
        guard flags == .maskCommand else {
            return false
        }

        // 2. Cmd+C in Finder -> 0ms instant disarm of any pending Cut (pass Cmd+C untouched to Finder)
        if intent == .copy {
            let isEditing = isFocusedElementTextEditable()
            if FinderCutPolicy.shouldCancelOnCopy(
                isEnabled: isEnabled,
                isFinderFrontmost: isFinderFrontmost,
                isEditingText: isEditing,
                isAnyPasteArcSurfaceVisible: surfaceVisible,
                hasActiveCut: stateMachine.hasActiveCut
            ) {
                cancelCutSession(hideHUD: true)
            }
            return false
        }

        // 3. Cmd+X in Finder -> synthesize native Cmd+C and arm Cut session
        if intent == .cut {
            let isEditing = isFocusedElementTextEditable()
            let isBypassedWindow = isFocusedFinderWindowBypassed()
            guard FinderCutPolicy.shouldInterceptCut(
                isEnabled: isEnabled,
                isFinderFrontmost: isFinderFrontmost,
                isEditingText: isEditing,
                isBypassedWindow: isBypassedWindow,
                isSyntheticEvent: isSynthetic,
                isAnyPasteArcSurfaceVisible: surfaceVisible
            ) else {
                return false
            }
            // Key-repeat storm guard: holding Cmd+X must not re-fire Cmd+C / haptics repeatedly
            if isAutorepeat {
                return true
            }
            // Fast AX pre-check: avoid synthesizing Cmd+C when selection is definitively empty
            if hasDefinitivelyEmptyFinderSelection() {
                return true // Silently ignore Cmd+X on empty space without error beep
            }
            triggerFinderCutCopy()
            return true // Swallow Cmd+X so Finder does not emit an error beep
        }

        // 4. Cmd+V in Finder -> translate to native Cmd+Option+V (Move Item Here) if Cut is active & fresh
        if intent == .paste {
            let isEditing = isFocusedElementTextEditable()
            let isBypassedWindow = isFocusedFinderWindowBypassed()

            // Key-repeat storm guard: holding Cmd+V immediately after a move must NOT leak a plain Cmd+V Copy/Duplicate!
            if isAutorepeat && !isEditing && !isBypassedWindow {
                if stateMachine.hasActiveCut || stateMachine.isAwaitingCapture || Date().timeIntervalSince(lastMoveTriggeredAt) < 0.8 {
                    return true
                }
            }

            let currentCount = NSPasteboard.general.changeCount

            // Synchronous promotion guard: eliminate race if user hits Cmd+X then Cmd+V within < 30ms
            if stateMachine.isAwaitingCapture,
               let baseline = stateMachine.awaitingBaselineChangeCount,
               currentCount != baseline {
                let urls = readFinderFileURLsFromPasteboard()
                if !urls.isEmpty && !areAllURLsOnReadOnlyVolume(urls) {
                    if stateMachine.confirmCutCaptured(
                        changeCount: currentCount,
                        itemCount: urls.count,
                        firstItemName: urls.first?.lastPathComponent,
                        skipHistory: skipHistoryProvider?() ?? true
                    ) {
                        cutFileURLs = urls
                        capturePollTask?.cancel()
                        capturePollTask = nil
                    }
                }
            }

            let invalidatedByCopy = stateMachine.invalidateIfPasteboardChanged(currentChangeCount: currentCount)
            let invalidatedByTTL = stateMachine.invalidateIfExpired()
            if invalidatedByCopy || invalidatedByTTL {
                cutFileURLs = []
                notifyCutStateChanged()
                hideHUD(immediate: true)
            }

            let seqHijacking = isPasteSequenceHijackingProvider?() ?? false
            guard FinderCutPolicy.shouldInterceptPaste(
                isEnabled: isEnabled,
                isFinderFrontmost: isFinderFrontmost,
                isEditingText: isEditing,
                isBypassedWindow: isBypassedWindow,
                isSyntheticEvent: isSynthetic,
                isAnyPasteArcSurfaceVisible: surfaceVisible,
                isPasteSequenceHijacking: seqHijacking,
                hasActiveCut: stateMachine.hasActiveCut,
                currentChangeCount: currentCount,
                cutChangeCount: stateMachine.activeCutChangeCount
            ) else {
                return false
            }

            // Source existence guard: if user deleted or manually moved all cut files before Cmd+V, disarm cleanly
            if !anyCutSourceStillExists() {
                cancelCutSession(hideHUD: true)
                return false
            }

            // Same-folder paste guard: if pasting in the exact same folder, keep Cut armed & inform gently
            if let destFolder = focusedFinderWindowDocumentURL(),
               FinderCutPolicy.isSameDestinationFolder(sourceURLs: cutFileURLs, destinationFolderURL: destFolder) {
                if hapticEnabledProvider?() ?? true {
                    HapticDetentEngine.boundaryStop()
                }
                if showHUDProvider?() ?? true, let label = stateMachine.activeCutLabel {
                    showHUD(
                        title: "Already in this folder",
                        subtitle: "Open destination folder & press ⌘V",
                        compactLabel: label,
                        isMovedState: false,
                        isInfoNotice: true,
                        isStickyMini: false,
                        autoHideAfter: 2.2,
                        morphToStickyAfterDelay: stickyMiniPillProvider?() ?? true
                    )
                }
                return true // Swallow no-op same-folder Cmd+V while preserving the armed Cut!
            }

            let movedLabel = stateMachine.activeCutLabel ?? "Items"
            if stateMachine.consumeForMove(currentChangeCount: currentCount) {
                lastMoveTriggeredAt = Date()
                cutFileURLs = []
                stopPasteboardWatcher()
                notifyCutStateChanged()
                if hapticEnabledProvider?() ?? true {
                    HapticDetentEngine.stampConfirm()
                }
                FeedbackSoundPlayer.playCopyCue(enabled: soundEnabledProvider?() ?? false)
                if showHUDProvider?() ?? true {
                    showHUD(
                        title: "Moving \(movedLabel)…",
                        subtitle: "⌘Z in Finder to Undo",
                        compactLabel: "Moving \(movedLabel)…",
                        isMovedState: true,
                        isInfoNotice: false,
                        isStickyMini: false,
                        autoHideAfter: 1.5,
                        morphToStickyAfterDelay: false
                    )
                } else {
                    hideHUD(immediate: true)
                }
                synthesizeFinderMove()
                return true // Swallow plain Cmd+V; Finder executes native Cmd+Option+V Move!
            }
        }

        return false
    }

    // MARK: - AX Context, Window, Selection & Filesystem Guards

    private func castAXElement(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: AXUIElement.self)
    }

    private func castAXValue(_ ref: CFTypeRef?) -> AXValue? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: AXValue.self)
    }

    private func isFocusedElementTextEditable() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let element = castAXElement(focusedRef) else {
            return false
        }
        var roleRef: CFTypeRef?
        var subroleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef)
        let role = roleRef as? String
        let subrole = subroleRef as? String
        return FinderCutPolicy.isTextEditingRole(role, subrole: subrole)
    }

    private func focusedFinderWindowElement() -> AXUIElement? {
        guard let finderApp = NSWorkspace.shared.frontmostApplication,
              FinderCutPolicy.isFinderBundleID(finderApp.bundleIdentifier) else {
            return nil
        }
        let appElement = AXUIElementCreateApplication(finderApp.processIdentifier)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let window = castAXElement(winRef) else {
            return nil
        }
        return window
    }

    /// Returns `true` when the focused Finder window is an auxiliary dialog/sheet/Get Info/Quick Look panel.
    private func isFocusedFinderWindowBypassed() -> Bool {
        guard let window = focusedFinderWindowElement() else { return false }
        var roleRef: CFTypeRef?
        var subroleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef)
        AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subroleRef)
        return FinderCutPolicy.isBypassedFinderWindow(role: roleRef as? String, subrole: subroleRef as? String)
    }

    /// Returns the file URL of the currently focused Finder window's folder via `kAXDocumentAttribute` (nil on Desktop/Recents).
    private func focusedFinderWindowDocumentURL() -> URL? {
        guard let window = focusedFinderWindowElement() else { return nil }
        var docRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXDocumentAttribute as CFString, &docRef) == .success,
              let docString = docRef as? String,
              let url = URL(string: docString),
              url.isFileURL else {
            return nil
        }
        return url
    }

    /// Resolves the visible frame of the display containing the active Finder window (keyboard-navigation safe across monitors).
    private func activeFinderScreenVisibleFrame() -> CGRect {
        if let window = focusedFinderWindowElement() {
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
               AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
               let posVal = castAXValue(posRef),
               let sizeVal = castAXValue(sizeRef) {
                var axOrigin = CGPoint.zero
                var axSize = CGSize.zero
                if AXValueGetValue(posVal, .cgPoint, &axOrigin),
                   AXValueGetValue(sizeVal, .cgSize, &axSize),
                   axSize.width > 100 && axSize.height > 100 {
                    // Convert Quartz top-left coordinates to AppKit bottom-left coordinates using primary display height
                    let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
                    let centerX = axOrigin.x + axSize.width / 2.0
                    let centerYAppKit = primaryHeight - (axOrigin.y + axSize.height / 2.0)
                    let centerPoint = NSPoint(x: centerX, y: centerYAppKit)
                    if let frame = DisplayGeometry.activeVisibleFrame(near: centerPoint) {
                        return frame
                    }
                }
            }
        }
        let mousePoint = NSEvent.mouseLocation
        return DisplayGeometry.activeVisibleFrame(near: mousePoint)
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// Fails open (`false`) unless AX explicitly confirms an empty selection inside a known Finder container view.
    private func hasDefinitivelyEmptyFinderSelection() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let element = castAXElement(focusedRef) else {
            return false
        }
        var roleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
        guard let role = roleRef as? String,
              FinderCutPolicy.selectableContainerRoles.contains(role) else {
            return false
        }
        var observedAnySelectionAttr = false
        var selectedRowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedRowsAttribute as CFString, &selectedRowsRef) == .success,
           let rows = selectedRowsRef as? [AnyObject] {
            observedAnySelectionAttr = true
            if !rows.isEmpty { return false }
        }
        var selectedChildrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedChildrenAttribute as CFString, &selectedChildrenRef) == .success,
           let children = selectedChildrenRef as? [AnyObject] {
            observedAnySelectionAttr = true
            if !children.isEmpty { return false }
        }
        return observedAnySelectionAttr
    }

    /// Returns `true` if every cut URL resides on a read-only volume (e.g., mounted `.dmg`) where Finder cannot Move.
    private func areAllURLsOnReadOnlyVolume(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        return urls.allSatisfy { url in
            if let values = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
               values.volumeIsReadOnly == true {
                return true
            }
            return false
        }
    }

    /// Verifies at least one cut source URL still exists on disk before firing native Move.
    private func anyCutSourceStillExists() -> Bool {
        guard !cutFileURLs.isEmpty else { return true }
        return cutFileURLs.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Native Finder Key Synthesis

    private func triggerFinderCutCopy() {
        capturePollTask?.cancel()
        stopPasteboardWatcher()

        let baseline = NSPasteboard.general.changeCount
        let skipHistory = skipHistoryProvider?() ?? true
        stateMachine.beginCut(baselineChangeCount: baseline, skipHistory: skipHistory)

        postTaggedKey(virtualKey: CGKeyCode(Self.keyCodeC), flags: .maskCommand)

        capturePollTask = Task { @MainActor [weak self] in
            // Fast initial cadence (~10ms) with ~600ms total window for heavy Finder / iCloud / network selections
            for delayMs in [10, 15, 25, 40, 60, 100, 150, 200] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self else { return }
                let currentCount = NSPasteboard.general.changeCount
                guard currentCount != baseline else { continue }

                let urls = self.readFinderFileURLsFromPasteboard()
                if !urls.isEmpty {
                    // Read-only volume guard (e.g. mounted .dmg): do not arm a fake Cut; inform cleanly as Copy
                    if self.areAllURLsOnReadOnlyVolume(urls) {
                        self.stateMachine.finishAwaitingWithoutCapture()
                        self.cutFileURLs = []
                        self.notifyCutStateChanged()
                        if self.hapticEnabledProvider?() ?? true {
                            HapticDetentEngine.boundaryStop()
                        }
                        if self.showHUDProvider?() ?? true {
                            self.showHUD(
                                title: "Read-Only Volume",
                                subtitle: "Copied instead — ⌘V will copy",
                                compactLabel: "Copied (Read-Only)",
                                isMovedState: false,
                                isInfoNotice: true,
                                isStickyMini: false,
                                autoHideAfter: 2.2,
                                morphToStickyAfterDelay: false
                            )
                        }
                        return
                    }

                    let firstName = urls.first?.lastPathComponent
                    if self.stateMachine.confirmCutCaptured(
                        changeCount: currentCount,
                        itemCount: urls.count,
                        firstItemName: firstName,
                        skipHistory: self.skipHistoryProvider?() ?? true
                    ) {
                        self.cutFileURLs = urls
                        self.notifyCutStateChanged()
                        if self.hapticEnabledProvider?() ?? true {
                            HapticDetentEngine.stampConfirm()
                        }
                        FeedbackSoundPlayer.playPinCue(enabled: self.soundEnabledProvider?() ?? false)
                        if self.showHUDProvider?() ?? true, let label = self.stateMachine.activeCutLabel {
                            let cancelHint = (self.cancelOnEscapeProvider?() ?? true) ? "⌘V to Move · Esc to Cancel" : "⌘V in Finder to Move"
                            let sticky = self.stickyMiniPillProvider?() ?? true
                            self.showHUD(
                                title: "Cut · \(label)",
                                subtitle: cancelHint,
                                compactLabel: label,
                                isMovedState: false,
                                isInfoNotice: false,
                                isStickyMini: false,
                                autoHideAfter: sticky ? 2.8 : 3.0,
                                morphToStickyAfterDelay: sticky
                            )
                        }
                        if self.isFinderFrontmost {
                            self.startPasteboardWatcher()
                        }
                    }
                    return
                } else {
                    self.stateMachine.finishAwaitingWithoutCapture()
                    self.cutFileURLs = []
                    self.notifyCutStateChanged()
                    return
                }
            }
            self?.stateMachine.finishAwaitingWithoutCapture()
            self?.cutFileURLs = []
            self?.notifyCutStateChanged()
        }
    }

    private func synthesizeFinderMove() {
        postTaggedKey(virtualKey: CGKeyCode(Self.keyCodeV), flags: [.maskCommand, .maskAlternate])
    }

    /// Uses `.privateState` isolated event source and delivers directly to Finder's PID when active so
    /// global Carbon hotkeys (e.g. a user-bound `⌥⌘V`) never hijack synthesized Finder Move events.
    private func postTaggedKey(virtualKey: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           FinderCutPolicy.isFinderBundleID(frontApp.bundleIdentifier) {
            let pid = frontApp.processIdentifier
            down.postToPid(pid)
            up.postToPid(pid)
        } else {
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
        }
    }

    private func readFinderFileURLsFromPasteboard() -> [URL] {
        guard let objects = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            return []
        }
        return objects
    }

    // MARK: - Finder-Only Active Pasteboard Watcher (0% Idle CPU)

    private func startPasteboardWatcher() {
        stopPasteboardWatcher()
        guard isFinderFrontmost && stateMachine.hasActiveCut else { return }
        let timer = Timer(timeInterval: 0.45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let changed = self.stateMachine.invalidateIfPasteboardChanged(currentChangeCount: NSPasteboard.general.changeCount)
                let expired = self.stateMachine.invalidateIfExpired()
                if changed || expired {
                    self.cutFileURLs = []
                    self.stopPasteboardWatcher()
                    self.notifyCutStateChanged()
                    self.hideHUD(immediate: false)
                }
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        pasteboardWatchTimer = timer
    }

    private func stopPasteboardWatcher() {
        pasteboardWatchTimer?.invalidate()
        pasteboardWatchTimer = nil
    }

    private func cancelCutSession(hideHUD shouldHide: Bool) {
        capturePollTask?.cancel()
        capturePollTask = nil
        stopPasteboardWatcher()
        let wasActive = stateMachine.hasActiveCut
        stateMachine.cancel()
        cutFileURLs = []
        if wasActive {
            notifyCutStateChanged()
        }
        if shouldHide {
            hideHUD(immediate: false)
        }
    }

    private func notifyCutStateChanged() {
        onActiveCutStateChanged?(stateMachine.activeCutLabel, stateMachine.activeCutItemCount)
    }

    // MARK: - Whisper-Quiet Liquid Glass Micro-HUD (6 Positions × 3 Sizes + Sticky Mini-Pill)

    /// Fixed transparent stage size per HUD preset so morphing full pill → sticky mini-pill
    /// animates purely inside SwiftUI without abrupt AppKit `NSPanel` frame jumps or shadow clipping.
    private func stageDimensions(size: FinderCutHUDSize) -> CGSize {
        switch size {
        case .micro: return CGSize(width: 280, height: 66)
        case .compact: return CGSize(width: 320, height: 76)
        case .standard: return CGSize(width: 372, height: 86)
        }
    }

    private func repositionHUDIfVisible() {
        guard let panel = hudPanel, panel.isVisible else { return }
        let size = hudSizeProvider?() ?? .standard
        let position = hudPositionProvider?() ?? .bottomCenter
        hudViewModel.hudSize = size
        hudViewModel.hudPosition = position
        let stageSize = stageDimensions(size: size)
        let screenFrame = activeFinderScreenVisibleFrame()
        let origin = FinderCutHUDLayout.origin(in: screenFrame, panelSize: stageSize, position: position)
        panel.setFrame(NSRect(origin: origin, size: stageSize), display: true, animate: false)
    }

    private func showHUD(
        title: String,
        subtitle: String,
        compactLabel: String,
        isMovedState: Bool,
        isInfoNotice: Bool,
        isStickyMini: Bool,
        autoHideAfter seconds: Double?,
        morphToStickyAfterDelay: Bool
    ) {
        hudAutoDismissTask?.cancel()
        hudVisibilityGeneration &+= 1
        let size = hudSizeProvider?() ?? .standard
        let position = hudPositionProvider?() ?? .bottomCenter

        hudViewModel.title = title
        hudViewModel.subtitle = subtitle
        hudViewModel.compactLabel = compactLabel
        hudViewModel.isMovedState = isMovedState
        hudViewModel.isInfoNotice = isInfoNotice
        hudViewModel.isStickyMini = isStickyMini
        hudViewModel.hudSize = size
        hudViewModel.hudPosition = position
        hudViewModel.isSolid = isSolidProvider?() ?? false
        hudViewModel.fontScale = fontScaleProvider?() ?? 1.0

        let panel = hudPanel ?? createHUDPanel()
        panel.sharingType = (hideInScreenSharingProvider?() == true) ? .none : .readOnly

        let screenFrame = activeFinderScreenVisibleFrame()
        let stageSize = stageDimensions(size: size)
        let origin = FinderCutHUDLayout.origin(in: screenFrame, panelSize: stageSize, position: position)

        panel.setFrame(NSRect(origin: origin, size: stageSize), display: true, animate: false)
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
        hudViewModel.isVisible = true
        self.hudPanel = panel

        if let seconds {
            hudAutoDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self else { return }
                if morphToStickyAfterDelay && self.stateMachine.hasActiveCut && self.isFinderFrontmost && (self.stickyMiniPillProvider?() ?? true) {
                    self.hudViewModel.isInfoNotice = false
                    self.hudViewModel.isStickyMini = true
                } else {
                    self.hideHUD(immediate: false)
                }
            }
        }
    }

    private func hideHUD(immediate: Bool) {
        hudAutoDismissTask?.cancel()
        hudAutoDismissTask = nil
        hudVisibilityGeneration &+= 1
        let gen = hudVisibilityGeneration
        hudViewModel.isVisible = false
        guard let panel = hudPanel else { return }
        guard panel.isVisible else {
            panel.contentView = nil
            hudPanel = nil
            return
        }
        if immediate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            panel.alphaValue = 1.0
            panel.contentView = nil
            hudPanel = nil
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.hudVisibilityGeneration == gen else { return }
                    self.hudPanel?.orderOut(nil)
                    self.hudPanel?.alphaValue = 1.0
                    self.hudPanel?.contentView = nil
                    self.hudPanel = nil
                }
            })
        }
    }

    private func createHUDPanel() -> FinderCutHUDPanel {
        let panel = FinderCutHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 372, height: 86),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isMovable = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: FinderCutMicroHUDView(model: hudViewModel))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        PasteArcWindowRegistry.shared.register(panel, role: .ambientFloating)
        return panel
    }
}

/// Whisper-quiet Liquid Glass / Solid micro-pill supporting 3 sizes (`micro`, `compact`, `standard`)
/// and seamless morphing into a sticky mini-chip while a Cut session remains armed in Finder.
private struct FinderCutMicroHUDView: View {
    @Bindable var model: FinderCutHUDViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var useSolid: Bool { model.isSolid || reduceTransparency }

    private var isSingleLineCompact: Bool {
        model.isStickyMini || model.hudSize == .micro
    }

    private var accentColor: Color {
        if model.isMovedState { return Color(nsColor: .systemGreen) }
        if model.isInfoNotice { return Color(nsColor: .systemBlue) }
        return Color(nsColor: .systemOrange)
    }

    private var symbolName: String {
        if model.isMovedState { return "checkmark.circle.fill" }
        if model.isInfoNotice { return "info.circle.fill" }
        return "scissors"
    }

    private var stageAlignment: Alignment {
        switch model.hudPosition {
        case .topLeft: return .topLeading
        case .topCenter: return .top
        case .topRight: return .topTrailing
        case .bottomLeft: return .bottomLeading
        case .bottomCenter: return .bottom
        case .bottomRight: return .bottomTrailing
        }
    }

    var body: some View {
        let scale = min(max(model.fontScale, 0.92), 1.12)
        let accent = accentColor
        let iconCircle: CGFloat = isSingleLineCompact ? 20 : (model.hudSize == .compact ? 24 : 28)
        let iconFont: CGFloat = isSingleLineCompact ? 10 : (model.hudSize == .compact ? 11.5 : 13)
        let hPad: CGFloat = isSingleLineCompact ? 10 : (model.hudSize == .compact ? 12 : 14)
        let vPad: CGFloat = isSingleLineCompact ? 6 : (model.hudSize == .compact ? 7.5 : 9)

        HStack(spacing: isSingleLineCompact ? 7 : 10) {
            ZStack {
                Circle()
                    .fill(accent.opacity(colorScheme == .dark ? 0.24 : 0.16))
                    .frame(width: iconCircle, height: iconCircle)
                Image(systemName: symbolName)
                    .font(.system(size: iconFont, weight: .semibold))
                    .foregroundStyle(accent)
                    .contentTransition(.symbolEffect(.replace))
            }

            if isSingleLineCompact {
                HStack(spacing: 5) {
                    Text(model.isStickyMini ? model.compactLabel : model.title)
                        .font(.system(size: 11 * scale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .contentTransition(.interpolate)
                    if !model.isMovedState && !model.isInfoNotice {
                        Text("· Esc")
                            .font(.system(size: 10 * scale, weight: .medium))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .lineLimit(1)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(model.title)
                        .font(.system(size: (model.hudSize == .compact ? 11.2 : 12) * scale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .contentTransition(.interpolate)
                    Text(model.subtitle)
                        .font(.system(size: (model.hudSize == .compact ? 9.6 : 10.2) * scale, weight: .medium))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .lineLimit(1)
                        .contentTransition(.interpolate)
                }
            }
        }
        .padding(.horizontal, hPad)
        .padding(.vertical, vPad)
        .modifier(FinderCutPillSurfaceModifier(useSolid: useSolid, colorScheme: colorScheme))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            accent.opacity(model.isStickyMini ? 0.42 : 0.58),
                            colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.13), radius: isSingleLineCompact ? 8 : 12, y: 3)
        .fixedSize(horizontal: true, vertical: true)
        .scaleEffect(model.isVisible ? 1.0 : 0.90)
        .opacity(model.isVisible ? (model.isStickyMini ? 0.92 : 1.0) : 0.0)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.80), value: model.isVisible)
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 0.82), value: model.isStickyMini)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.82), value: model.isMovedState)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.82), value: model.isInfoNotice)
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: stageAlignment)
    }
}

private struct FinderCutPillSurfaceModifier: ViewModifier {
    let useSolid: Bool
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if useSolid {
            content
                .background(Capsule(style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
                .clipShape(Capsule(style: .continuous))
        } else if #available(macOS 26.0, *) {
            let tint = colorScheme == .dark
                ? Color(nsColor: .windowBackgroundColor).opacity(0.66)
                : Color.white.opacity(0.76)
            content
                .clipShape(Capsule(style: .continuous))
                .glassEffect(.regular.tint(tint), in: Capsule(style: .continuous))
        } else {
            content
                .background(
                    Capsule(style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            Capsule(style: .continuous)
                                .fill(colorScheme == .dark ? Color.black.opacity(0.28) : Color.white.opacity(0.45))
                        )
                )
                .clipShape(Capsule(style: .continuous))
        }
    }
}
