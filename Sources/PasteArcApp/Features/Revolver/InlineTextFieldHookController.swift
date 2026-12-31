import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices

/// Non-activating borderless floating panel for the Gentlemanly Outer-Lip Inline Text-Box Micro-Notch.
/// Never steals focus or key status from the user's active text box.
private final class InlineTextHookPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Ensures single-click and right-click deliver immediately inside the background non-activating hook panel.
private final class InlineTextHookHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
@Observable
final class InlineTextHookViewModel {
    var clipCount: Int = 0
    var appName: String = ""
    var bundleID: String?
    var dockEdge: OuterLipPlacement.DockEdge = .bottomOuterLip
    var isRTL: Bool = false
    var isHovered: Bool = false
    var isAppeared: Bool = false
    var isSolid: Bool = false
}

/// Event-driven controller managing the Gentlemanly Outer-Lip Micro-Notch on active text boxes.
/// - 0% idle CPU (driven by `FocusedTextFieldDetector` AXObserver + workspace notifications).
/// - Strict security & exclusion filtering via `InlineTextHookPolicy`.
/// - Auto-fades during active typing or scrolling and stays suppressed until genuine inactivity.
/// - Magnetic hover bloom + direct 120Hz morph into Revolver with zero focus stealing.
@MainActor
public final class InlineTextFieldHookController: NSObject {
    private let detector = FocusedTextFieldDetector()
    private let viewModel = InlineTextHookViewModel()
    private var panel: InlineTextHookPanel?
    private var currentSnapshot: DetectedTextFieldSnapshot?
    private var activityFadeMonitor: ScopedEventMonitor?
    private var mouseMoveMonitor: ScopedEventMonitor?
    private var localMouseMoveMonitor: ScopedEventMonitor?
    private var isSuppressedByActivity: Bool = false
    private var lastFarMouseCheckAt: TimeInterval = 0
    private var lastClipCount: Int = 0
    private var visibilityGeneration: UInt64 = 0
    private var suppressResumeTask: Task<Void, Never>?
    private var surfaceResumeTask: Task<Void, Never>?
    private var surfaceResumeObserver: (any NSObjectProtocol)?
    private let accessibilityGrantObserver = AccessibilityGrantObserver()
    private var isStarted: Bool = false

    // Configuration & callbacks injected by PasteArcApp
    private var modeProvider: (() -> InlineTextHookMode)?
    private var privacyExcludedProvider: (() -> Set<String>)?
    private var hookMutedProvider: (() -> Set<String>)?
    private var clipCountProvider: (() -> Int)?
    private var isSolidProvider: (() -> Bool)?
    private var hideInScreenSharingProvider: (() -> Bool)?
    private var isAnySurfaceVisibleProvider: (() -> Bool)?
    private var onTriggerRevolver: ((NSRunningApplication?, RevolverHookAnchor) -> Void)?
    private var onMuteApp: ((String, String) -> Void)?
    private var onOpenSettings: (() -> Void)?
    private var onAccessibilityBecameGranted: (() -> Void)?

    /// Visible capsule bounding box used for outer-lip anchoring (expanded hover footprint).
    fileprivate static let visibleNotchSize = CGSize(width: 56, height: 22)
    /// Resting unhovered capsule footprint for pixel-tight hit-testing (zero invisible dead-zone around neighbors).
    fileprivate static let restingCapsuleSize = CGSize(width: 28, height: 18)
    /// Compact transparent breathing room around the capsule so hover shadows never clip.
    fileprivate static let shadowMarginX: CGFloat = 10
    fileprivate static let shadowMarginY: CGFloat = 10
    private static let panelCanvasSize = CGSize(
        width: visibleNotchSize.width + shadowMarginX * 2,
        height: visibleNotchSize.height + shadowMarginY * 2
    )

    public func start(
        modeProvider: @escaping @MainActor () -> InlineTextHookMode,
        privacyExcludedProvider: @escaping @MainActor () -> Set<String>,
        hookMutedProvider: @escaping @MainActor () -> Set<String>,
        clipCountProvider: @escaping @MainActor () -> Int,
        isSolidProvider: @escaping @MainActor () -> Bool = { false },
        hideInScreenSharingProvider: @escaping @MainActor () -> Bool,
        isAnySurfaceVisibleProvider: @escaping @MainActor () -> Bool,
        onTriggerRevolver: @escaping @MainActor (NSRunningApplication?, RevolverHookAnchor) -> Void,
        onMuteApp: @escaping @MainActor (String, String) -> Void,
        onOpenSettings: @escaping @MainActor () -> Void,
        onAccessibilityBecameGranted: (@MainActor () -> Void)? = nil
    ) {
        self.modeProvider = modeProvider
        self.privacyExcludedProvider = privacyExcludedProvider
        self.hookMutedProvider = hookMutedProvider
        self.clipCountProvider = clipCountProvider
        self.isSolidProvider = isSolidProvider
        self.hideInScreenSharingProvider = hideInScreenSharingProvider
        self.viewModel.isSolid = isSolidProvider()
        self.isAnySurfaceVisibleProvider = isAnySurfaceVisibleProvider
        self.onTriggerRevolver = onTriggerRevolver
        self.onMuteApp = onMuteApp
        self.onOpenSettings = onOpenSettings
        self.onAccessibilityBecameGranted = onAccessibilityBecameGranted

        lastClipCount = max(0, clipCountProvider())
        viewModel.clipCount = lastClipCount
        isStarted = true
        syncRunningState()
    }

    public func stop() {
        isStarted = false
        stopAccessibilityWatch()
        cancelPendingSurfaceResume()
        detector.stop()
        hideNotch(immediate: true)
    }

    /// Suspends AX observation and global mouse-up monitors while the Mac sleeps or locks.
    /// Keeps `isStarted = true` so `refreshConfiguration()` cleanly re-arms on wake.
    public func handleSystemSleepOrLock() {
        stopAccessibilityWatch()
        cancelPendingSurfaceResume()
        detector.stop()
        hideNotch(immediate: true)
    }

    public func updateScreenSharingProtection(_ hide: Bool) {
        panel?.sharingType = hide ? .none : .readOnly
    }

    public func updateDisplayEnvironment() {
        viewModel.isSolid = isSolidProvider?() ?? false
    }

    /// Keeps the hover badge clip count live when clips are copied or deleted.
    /// Automatically refreshes when history transitions from empty (0) to non-empty (>0).
    public func updateClipCount(_ count: Int) {
        let clamped = max(0, count)
        let becameNonEmpty = (lastClipCount == 0 && clamped > 0)
        lastClipCount = clamped
        viewModel.clipCount = clamped
        if clamped == 0 {
            hideNotch(immediate: false)
        } else if becameNonEmpty && isStarted && !isSuppressedByActivity && panel?.isVisible != true {
            refreshConfiguration()
        }
    }

    /// Re-evaluates mode/muted/surface changes immediately (e.g. when user toggles Settings or Accessibility is granted).
    public func refreshConfiguration() {
        syncRunningState()
        if isStarted, (modeProvider?() ?? .off) != .off {
            if isAnySurfaceVisibleProvider?() == true {
                hideNotch(immediate: true)
            } else {
                detector.refreshNow()
            }
        }
    }

    /// Immediately hides the notch when another PasteArc surface (Revolver, Main Stage, Shake Wheel) opens.
    public func dismissForActiveSurface() {
        cancelPendingSurfaceResume()
        hideNotch(immediate: true)
    }

    private func cancelPendingSurfaceResume() {
        surfaceResumeTask?.cancel()
        surfaceResumeTask = nil
        if let obs = surfaceResumeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            surfaceResumeObserver = nil
        }
    }

    /// Re-inspects the active external text box deterministically once focus returns to an external app
    /// after a PasteArc surface closes (event-driven, zero fixed sleep).
    public func scheduleRefreshAfterSurfaceDismiss() {
        cancelPendingSurfaceResume()
        guard isStarted else { return }
        let ownBundleID = Bundle.main.bundleIdentifier
        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if frontBundleID != ownBundleID {
            surfaceResumeTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled, let self, self.isStarted else { return }
                self.surfaceResumeTask = nil
                self.refreshConfiguration()
            }
            return
        }
        surfaceResumeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let activatedID = activated?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                guard activatedID != ownBundleID else { return }
                self.cancelPendingSurfaceResume()
                self.refreshConfiguration()
            }
        }
    }

    private func syncRunningState() {
        guard isStarted else {
            stopAccessibilityWatch()
            detector.stop()
            hideNotch(immediate: true)
            return
        }
        let mode = modeProvider?() ?? .off
        guard mode != .off, AccessibilityPermissionHelper.isDirectBuild else {
            stopAccessibilityWatch()
            detector.stop()
            hideNotch(immediate: true)
            return
        }
        guard AccessibilityPermissionHelper.isAccessibilityGranted else {
            detector.stop()
            hideNotch(immediate: true)
            startAccessibilityWatchIfNeeded()
            return
        }
        stopAccessibilityWatch()
        guard !detector.isActive else { return }
        detector.start { [weak self] snapshot, eventKind in
            self?.handleDetectedField(snapshot, eventKind: eventKind)
        }
    }

    /// Event-driven Accessibility permission watcher (0% idle CPU, zero polling timer).
    /// Listens to macOS TCC `com.apple.accessibility.api` distributed notifications and app activation,
    /// then tears down permanently the moment permission is granted.
    private func startAccessibilityWatchIfNeeded() {
        accessibilityGrantObserver.start { [weak self] in
            self?.evaluateAccessibilityGrant()
        }
    }

    private func evaluateAccessibilityGrant() {
        guard isStarted, (modeProvider?() ?? .off) != .off else {
            stopAccessibilityWatch()
            return
        }
        guard AccessibilityPermissionHelper.isAccessibilityGranted else { return }
        stopAccessibilityWatch()
        onAccessibilityBecameGranted?()
        syncRunningState()
    }

    private func stopAccessibilityWatch() {
        accessibilityGrantObserver.stop()
    }

    private func handleDetectedField(_ snapshot: DetectedTextFieldSnapshot?, eventKind: FocusedTextFieldDetector.EventKind) {
        let mode = modeProvider?() ?? .off
        let clipCount = max(0, clipCountProvider?() ?? 0)
        lastClipCount = clipCount
        let anySurfaceVisible = isAnySurfaceVisibleProvider?() ?? false

        guard let snapshot else {
            hideNotch(immediate: false)
            return
        }

        // In Empty Fields Only mode, hide immediately the moment text is entered
        if mode == .emptyFieldsOnly && snapshot.textLength > 0 {
            hideNotch(immediate: false)
            return
        }

        // Typing inside the field (`valueChanged`) gently suppresses the notch (and resets the inactivity timer)
        if eventKind == .valueChanged && panel?.isVisible == true && !viewModel.isHovered {
            suppressForUserActivity()
            return
        }

        let screenFrames = NSScreen.screens.map(\.frame)
        let context = InlineTextHookContext(
            bundleIdentifier: snapshot.bundleIdentifier,
            role: snapshot.role,
            subrole: snapshot.subrole,
            isEditable: snapshot.isEditable,
            isSecureInputEnabled: snapshot.isSecureInputEnabled,
            textLength: snapshot.textLength,
            elementFrame: snapshot.elementFrame,
            isRTL: snapshot.isRTL,
            screenFrames: screenFrames
        )

        let shouldShow = InlineTextHookPolicy.shouldShowHook(
            mode: mode,
            context: context,
            privacyExcludedBundleIDs: privacyExcludedProvider?() ?? [],
            hookMutedBundleIDs: hookMutedProvider?() ?? [],
            ownBundleID: Bundle.main.bundleIdentifier,
            hasClips: clipCount > 0,
            isAnyPasteArcSurfaceVisible: anySurfaceVisible
        )

        guard shouldShow else {
            hideNotch(immediate: false)
            return
        }

        if eventKind == .focusOrAppChanged {
            isSuppressedByActivity = false
            suppressResumeTask?.cancel()
            suppressResumeTask = nil
        } else if isSuppressedByActivity {
            return
        }

        currentSnapshot = snapshot
        viewModel.clipCount = clipCount
        viewModel.appName = snapshot.appName ?? snapshot.bundleIdentifier ?? "App"
        viewModel.bundleID = snapshot.bundleIdentifier
        viewModel.isRTL = snapshot.isRTL

        let visibleFrame = activeVisibleFrame(near: CGPoint(x: snapshot.elementFrame.midX, y: snapshot.elementFrame.midY))
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let placement = InlineTextHookPolicy.computeOuterLipPlacement(
            elementFrame: snapshot.elementFrame,
            isRTL: snapshot.isRTL,
            notchSize: Self.visibleNotchSize,
            visibleFrame: visibleFrame,
            horizontalInset: 10,
            verticalGap: 5,
            enclosingWindowFrame: snapshot.windowFrame
        )
        viewModel.dockEdge = placement.dockEdge

        let panelOrigin = CGPoint(
            x: placement.origin.x - Self.shadowMarginX,
            y: placement.origin.y - Self.shadowMarginY
        )
        showOrUpdatePanel(at: panelOrigin)
    }

    private func showOrUpdatePanel(at origin: CGPoint) {
        viewModel.isSolid = isSolidProvider?() ?? false
        let hud = panel ?? createPanel()
        hud.sharingType = (hideInScreenSharingProvider?() == true) ? .none : .readOnly
        let targetFrame = NSRect(origin: origin, size: Self.panelCanvasSize)

        visibilityGeneration &+= 1
        let gen = visibilityGeneration

        if !hud.isVisible {
            viewModel.isAppeared = false
            viewModel.isHovered = false
            hud.ignoresMouseEvents = true
            hud.alphaValue = 1.0
            hud.setFrame(targetFrame, display: true, animate: false)
            hud.orderFrontRegardless()
            installActivityFadeMonitors()
            syncCapsuleHitTesting(at: NSEvent.mouseLocation)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.visibilityGeneration == gen else { return }
                self.viewModel.isAppeared = true
            }
        } else {
            if abs(hud.frame.origin.x - origin.x) > 1.0 || abs(hud.frame.origin.y - origin.y) > 1.0 {
                hud.setFrame(targetFrame, display: true, animate: false)
            }
            if !viewModel.isAppeared {
                viewModel.isAppeared = true
            }
            if hud.alphaValue < 0.99 {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.16
                    hud.animator().alphaValue = 1.0
                }
            }
            if mouseMoveMonitor == nil || activityFadeMonitor == nil {
                installActivityFadeMonitors()
            }
            syncCapsuleHitTesting(at: NSEvent.mouseLocation)
        }
        self.panel = hud
    }

    private func hideNotch(immediate: Bool) {
        visibilityGeneration &+= 1
        let gen = visibilityGeneration
        isSuppressedByActivity = false
        suppressResumeTask?.cancel()
        suppressResumeTask = nil
        removeActivityFadeMonitors()
        currentSnapshot = nil
        viewModel.isHovered = false
        viewModel.isAppeared = false
        guard let hud = panel else { return }
        guard hud.isVisible else {
            hud.contentView = nil
            panel = nil
            return
        }
        if immediate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            hud.orderOut(nil)
            hud.alphaValue = 1.0
            hud.ignoresMouseEvents = false
            hud.contentView = nil
            panel = nil
        } else {
            hud.ignoresMouseEvents = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                hud.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.visibilityGeneration == gen else { return }
                    self.panel?.orderOut(nil)
                    self.panel?.alphaValue = 1.0
                    self.panel?.ignoresMouseEvents = false
                    self.panel?.contentView = nil
                    self.panel = nil
                }
            })
        }
    }

    private func suppressForUserActivity() {
        guard let hud = panel, hud.isVisible, !viewModel.isHovered else { return }
        let wasSuppressed = isSuppressedByActivity
        isSuppressedByActivity = true
        // Stop mouse-move monitors while faded (0% mouse CPU), but keep typing/scroll monitors alive
        // so continuous typing or scrolling resets the 2.2s inactivity timer instead of flashing back in.
        removeMouseMoveMonitors()
        if !wasSuppressed || hud.alphaValue > 0.01 {
            hud.ignoresMouseEvents = true
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                hud.animator().alphaValue = 0.0
            }
        }
        suppressResumeTask?.cancel()
        suppressResumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, let self, self.isStarted, self.isSuppressedByActivity else { return }
            self.isSuppressedByActivity = false
            self.detector.refreshNow()
        }
    }

    /// Computes the exact screen-space rect of the visible capsule (excluding all transparent shadow padding)
    /// so neighboring UI buttons right next to the hook remain 100% clickable.
    private func visibleCapsuleScreenRect(in panelFrame: CGRect) -> CGRect {
        let capSize = viewModel.isHovered ? Self.visibleNotchSize : Self.restingCapsuleSize
        let contentRect = panelFrame.insetBy(dx: Self.shadowMarginX, dy: Self.shadowMarginY)
        let x: CGFloat = viewModel.isRTL ? contentRect.minX : (contentRect.maxX - capSize.width)
        let y: CGFloat = (viewModel.dockEdge == .bottomOuterLip)
            ? (contentRect.maxY - capSize.height)
            : contentRect.minY
        return CGRect(x: x, y: y, width: capSize.width, height: capSize.height)
    }

    private func syncCapsuleHitTesting(at mouseLocation: NSPoint) {
        guard let hud = panel, hud.isVisible, !isSuppressedByActivity else { return }
        let hysteresis: CGFloat = viewModel.isHovered ? -4 : -3
        let hitRect = visibleCapsuleScreenRect(in: hud.frame).insetBy(dx: hysteresis, dy: hysteresis)
        let isInsideCapsule = hitRect.contains(mouseLocation)
        let hasContextMenu: Bool = if isInsideCapsule || viewModel.isHovered || NSApp.isActive {
            NSApp.windows.contains { win in
                win !== hud && win.isVisible && win.level.rawValue >= NSWindow.Level.popUpMenu.rawValue
            }
        } else {
            false
        }
        let shouldIgnore = !(isInsideCapsule || hasContextMenu)
        if hud.ignoresMouseEvents != shouldIgnore {
            hud.ignoresMouseEvents = shouldIgnore
        }
        let nextHovered = isInsideCapsule && !hasContextMenu
        if viewModel.isHovered != nextHovered {
            if nextHovered {
                HapticDetentEngine.scrubTick()
            }
            viewModel.isHovered = nextHovered
        }
    }

    private func installActivityFadeMonitors() {
        removeActivityFadeMonitors()
        // Active ONLY while the Micro-Notch is visible (0% CPU when hidden).
        // Coalesced keyDown + scrollWheel global monitor stays alive during activity suppression
        // so continuous typing/scrolling resets the 2.2s resume timer while mouseMove monitors sleep.
        activityFadeMonitor = ScopedEventMonitor.global(matching: [.keyDown, .scrollWheel]) { [weak self] _ in
            self?.suppressForUserActivity()
        }
        mouseMoveMonitor = ScopedEventMonitor.global(matching: .mouseMoved) { [weak self] _ in
            guard let self, let hud = self.panel, hud.isVisible, !self.isSuppressedByActivity else { return }
            let loc = NSEvent.mouseLocation
            let nearRect = hud.frame.insetBy(dx: -48, dy: -48)
            if !self.viewModel.isHovered && !nearRect.contains(loc) {
                let now = ProcessInfo.processInfo.systemUptime
                guard (now - self.lastFarMouseCheckAt) >= 0.04 else { return }
                self.lastFarMouseCheckAt = now
                if !hud.ignoresMouseEvents {
                    hud.ignoresMouseEvents = true
                }
                return
            }
            self.syncCapsuleHitTesting(at: loc)
        }
        localMouseMoveMonitor = ScopedEventMonitor.local(matching: .mouseMoved) { [weak self] event in
            self?.syncCapsuleHitTesting(at: NSEvent.mouseLocation)
            return event
        }
    }

    private func removeMouseMoveMonitors() {
        mouseMoveMonitor?.invalidate(); mouseMoveMonitor = nil
        localMouseMoveMonitor?.invalidate(); localMouseMoveMonitor = nil
    }

    private func removeActivityFadeMonitors() {
        activityFadeMonitor?.invalidate(); activityFadeMonitor = nil
        removeMouseMoveMonitors()
    }

    private func triggerRevolverFromNotch() {
        guard let snapshot = currentSnapshot else { return }
        let targetApp = NSRunningApplication(processIdentifier: snapshot.pid)
        let hookRect: CGRect
        if let hud = panel {
            hookRect = visibleCapsuleScreenRect(in: hud.frame)
        } else {
            hookRect = snapshot.elementFrame
        }
        let hookAnchor = RevolverHookAnchor(
            textBoxFrame: snapshot.elementFrame,
            hookFrame: hookRect,
            hookDockEdge: viewModel.dockEdge,
            isRTL: viewModel.isRTL
        )
        HapticDetentEngine.revolverDetent()

        hideNotch(immediate: true)
        onTriggerRevolver?(targetApp, hookAnchor)
    }

    private func createPanel() -> InlineTextHookPanel {
        let hud = InlineTextHookPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelCanvasSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hud.isFloatingPanel = true
        hud.level = .statusBar
        hud.isMovable = false
        hud.isMovableByWindowBackground = false
        hud.backgroundColor = .clear
        hud.isOpaque = false
        hud.hasShadow = false
        hud.acceptsMouseMovedEvents = true
        hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hud.hidesOnDeactivate = false

        let hosting = InlineTextHookHostingView(rootView: InlineTextFieldHookView(
            model: viewModel,
            onTriggerRevolver: { [weak self] in
                self?.triggerRevolverFromNotch()
            },
            onMuteCurrentApp: { [weak self] in
                guard let self, let bid = self.viewModel.bundleID, !bid.isEmpty else { return }
                let name = self.viewModel.appName
                self.hideNotch(immediate: true)
                self.onMuteApp?(bid, name)
            },
            onOpenSettings: { [weak self] in
                self?.hideNotch(immediate: true)
                self?.onOpenSettings?()
            }
        ))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.autoresizingMask = [.width, .height]
        hud.contentView = hosting
        PasteArcWindowRegistry.shared.register(hud, role: .transientOverlay)
        return hud
    }

    private func activeVisibleFrame(near point: CGPoint) -> CGRect? {
        DisplayGeometry.activeVisibleFrame(near: point)
    }
}

/// Gentlemanly Outer-Lip Micro-Notch SwiftUI view.
/// Rests as a whisper-quiet translucent capsule on the text box's outer lip,
/// blooms magnetically on hover at 120Hz, and morphs directly into Revolver on click.
private struct InlineTextFieldHookView: View {
    @Bindable var model: InlineTextHookViewModel
    let onTriggerRevolver: () -> Void
    let onMuteCurrentApp: () -> Void
    let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var useSolid: Bool { model.isSolid || reduceTransparency }

    private var notchAlignment: Alignment {
        switch (model.dockEdge, model.isRTL) {
        case (.bottomOuterLip, false): return .topTrailing
        case (.bottomOuterLip, true):  return .topLeading
        case (.topOuterLip, false):    return .bottomTrailing
        case (.topOuterLip, true):     return .bottomLeading
        }
    }

    private var formattedClipBadge: String {
        model.clipCount > 99 ? "99+" : "\(model.clipCount)"
    }

    var body: some View {
        ZStack(alignment: notchAlignment) {
            Button(action: onTriggerRevolver) {
                HStack(spacing: model.isHovered ? 5 : 0) {
                    // Minimalist 3-bar PasteArc emblem
                    VStack(alignment: .leading, spacing: 1.6) {
                        Capsule().frame(width: 9, height: 1.5)
                        Capsule().frame(width: 9, height: 1.5)
                        Capsule().frame(width: 5.5, height: 1.5)
                    }
                    .foregroundStyle(model.isHovered ? ColorTokens.accent : Color.primary.opacity(0.75))

                    if model.isHovered {
                        Text(formattedClipBadge)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(Color.primary.opacity(0.85))
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }
                }
                .padding(.horizontal, model.isHovered ? 9 : 8)
                .frame(height: model.isHovered ? 22 : 16)
                .background {
                    if useSolid {
                        Capsule(style: .continuous)
                            .fill(Color(nsColor: .windowBackgroundColor))
                    } else {
                        Capsule(style: .continuous)
                            .fill(.ultraThinMaterial)
                            .overlay(
                                Capsule(style: .continuous)
                                    .fill(
                                        colorScheme == .dark
                                            ? Color.white.opacity(model.isHovered ? 0.10 : 0.05)
                                            : Color.white.opacity(model.isHovered ? 0.72 : 0.48)
                                    )
                            )
                    }
                }
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            model.isHovered
                                ? ColorTokens.accent.opacity(0.48)
                                : Color.primary.opacity(useSolid ? (colorScheme == .dark ? 0.22 : 0.16) : (colorScheme == .dark ? 0.18 : 0.12)),
                            lineWidth: 0.8
                        )
                )
                .shadow(
                    color: Color.black.opacity(model.isHovered ? 0.18 : 0.09),
                    radius: model.isHovered ? 6 : 3,
                    y: model.dockEdge == .bottomOuterLip ? 2 : -1
                )
            }
            .buttonStyle(TactilePressButtonStyle())
            .accessibilityLabel("PasteArc Quick Paste Hook")
            .opacity(model.isAppeared ? (model.isHovered ? 1.0 : 0.68) : 0.0)
            .scaleEffect(model.isAppeared ? (model.isHovered ? 1.04 : 0.96) : 0.84)
            .animation(
                reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78),
                value: model.isHovered
            )
            .animation(
                reduceMotion ? nil : .spring(response: 0.20, dampingFraction: 0.82),
                value: model.isAppeared
            )
            .nativeContextMenu {
                var entries: [NativeMenuEntry] = [
                    .item(title: "Open Revolver", systemImage: "dial.medium", action: onTriggerRevolver)
                ]
                if let bid = model.bundleID, !bid.isEmpty {
                    entries.append(.item(title: "Mute in \(model.appName)", systemImage: "bell.slash", action: onMuteCurrentApp))
                }
                entries.append(.separator)
                entries.append(.item(title: "Revolver Settings…", systemImage: "gearshape", action: onOpenSettings))
                return entries
            }
            .help("Open PasteArc Revolver (\(model.clipCount) clips) — Right-click to mute in \(model.appName)")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: notchAlignment)
        .padding(.vertical, InlineTextFieldHookController.shadowMarginY)
        .padding(.horizontal, InlineTextFieldHookController.shadowMarginX)
        .environment(\.layoutDirection, .leftToRight)
    }
}
