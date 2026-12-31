import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices


@MainActor
@Observable
public final class RadialMorphSessionState {
    public var draggedItem: ClipItem?
    public var actions: [RadialMorphAction] = []
    public var hoveredIndex: Int?
    public var confirmedIndex: Int?
    public var isAppeared: Bool = false
    public var isPreviewMode: Bool = false
    public var fontScale: CGFloat = 1.0

    // Hover-Dwell Arc Progress, Async Morph Barrier, Smart Morph Chain & Live Before→After Diff
    public var dwellSliceIndex: Int?
    public var dwellProgress: Double = 0.0
    public var isMorphProcessing: Bool = false
    public var didLastMorphFail: Bool = false
    public var appliedAction: RadialMorphAction?
    public var appliedActionChain: [RadialMorphAction] = []
    public var workingChainedItem: ClipItem?
    public var morphDeltaSummary: String?
    public var morphedPreviewSnippet: String?
    public var morphFlashTrigger: Int = 0
    public var isShowingMorphedPill: Bool = false

    // Level-2 Sub-menu Ring & Center-Hub Undo State
    public var activeSubmenuParentIndex: Int?
    public var activeSubmenuActions: [RadialMorphAction] = []
    public var hoveredSubmenuIndex: Int?
    public var confirmedSubmenuIndex: Int?
    public var isHoveringCenterUndo: Bool = false
    public var centerUndoProgress: Double = 0.0
    public var didJustUndoInHub: Bool = false

    public var hoveredAction: RadialMorphAction? {
        if let subIdx = hoveredSubmenuIndex, activeSubmenuActions.indices.contains(subIdx) {
            return activeSubmenuActions[subIdx]
        }
        guard let idx = hoveredIndex, actions.indices.contains(idx) else { return nil }
        return actions[idx]
    }
}

/// Manages the PasteArc Drag-and-Drop Intelligence Suite:
/// 1. Shake-to-Morph Radial Wheel (dual-axis velocity-gated shake or `⌥ Option` tap) with Hover-Dwell Arc Progress
/// 2. Async Completion Barrier guaranteeing clipboard + Lazy `NSItemProvider` updates complete before drop/paste
/// 3. Automatic activation & safe paste into inactive windows / unfocused text boxes via `DropTargetActivator`.
@MainActor
public final class RadialMorphPanelController: NSObject {
    public let session = RadialMorphSessionState()

    var stateMachine = ShakeWheelStateMachine()
    var panel: RadialOverlayPanel?
    var morphedPillPanel: RadialOverlayPanel?
    var airDragBadgePanel: RadialOverlayPanel?
    let airDragBadgeState = AirDragBadgeState()
    var isAirDragArmed: Bool = false
    var isPendingWheelPinToAir: Bool = false
    var didCancelExternalNativeDrag: Bool = false
    var activeAirConfig: AirClipConfiguration = AirClipConfiguration()
    var onPinToAirOnDrop: (@MainActor (ClipItem, NSPoint, Bool) -> Void)?
    var trackingTimer: Timer?
    var outsideClickMonitor: ScopedEventMonitor?
    var externalDragMonitor: ScopedEventMonitor?
    private var externalDragShouldBeActive: (@MainActor () -> Bool)?
    private var externalDragInstallAction: (@MainActor () -> Void)?
    private var isSystemAsleepForExternalDrag: Bool = false
    var escapeScope: EscapeCancellationScope?
    var activeMorphTask: Task<RadialMorphExecutionResult, Never>?
    var lastMorphPayload: DynamicDragPayload?
    var dragPayloadSessionIDProvider: (() -> UUID?)?
    var wasOptionHeldLastTick: Bool = false

    var resolvedDragPayloadSessionID: UUID? {
        dragPayloadSessionIDProvider?()
    }

    // Resilient external drag pasteboard tracking with promised-data retry window & 75ms throttle
    var lastObservedExternalDragChangeCount: Int = NSPasteboard(name: .drag).changeCount
    var pendingExternalDragChangeCount: Int?
    var pendingExternalDragFirstSeenAt: TimeInterval = 0
    var lastExternalDragPollUptime: TimeInterval = 0

    var detector = DragShakeDetector()
    var wheelCenterScreenPoint: CGPoint = .zero
    var activeConfig: RadialWheelConfiguration = RadialWheelConfiguration()
    var hideInScreenSharing: Bool = false
    var asyncExecuteHandler: (@MainActor (ClipItem, RadialMorphAction) async -> RadialMorphExecutionResult)?
    var prepareBasePayloadHandler: ((ClipItem) -> Void)?
    var dropActivationFeedbackHandler: (@MainActor (DropActivationResult) -> Void)?
    var mainPanelFrameProvider: (() -> NSRect?)?
    var onDragExitedMainPanel: (() -> Void)?
    var onWheelPresentedHandler: (() -> Void)?
    var onDragEndedHandler: (() -> Void)?
    var wasInternalDropHandled: (() -> Bool)?
    var viewBuilder: (() -> AnyView)?
    var dragStartedAt: TimeInterval = 0

    // Hover-Dwell, Level-2 Submenu & Center-Hub Undo Timers
    var hoverEnteredAt: TimeInterval = 0
    var submenuHoverEnteredAt: TimeInterval = 0
    var centerUndoEnteredAt: TimeInterval = 0
    var didFireDwellStartHaptic: Bool = false
    var didFireCenterUndoStartHaptic: Bool = false
    var dwellDismissCooldownUntil: TimeInterval = 0
    var postUndoCooldownUntil: TimeInterval = 0
    var cachedHoveredSubSliceKey: (Int, RadialMorphAction, UUID?)?
    var cachedHoveredSubSlices: [RadialMorphAction] = []

    static let panelSize = CGSize(width: 520, height: 520)
    static let morphedPillSize = CGSize(width: 316, height: 84)
    static let airDragBadgeSize = CGSize(width: 292, height: 84)
    static let sliceInnerHitRadius: CGFloat = 50.0
    static let sliceOuterHitRadius: CGFloat = 150.0
    static let submenuOuterHitRadius: CGFloat = 238.0
    static let submenuSliceSpanDegrees: Double = 35.0
    static let submenuAngularForgivenessDegrees: Double = 12.0
    static let submenuOpenDelay: TimeInterval = 0.12
    static let dwellGraceDelay: TimeInterval = 0.32
    static let dwellFillDuration: TimeInterval = 0.78
    static let centerUndoGraceDelay: TimeInterval = 0.16
    static let centerUndoFillDuration: TimeInterval = 0.56
    static let externalDragPollMinInterval: TimeInterval = 0.075
    static let externalDragPromiseRetryWindow: TimeInterval = 0.50
    static let stuckDragMaxSeconds: TimeInterval = 120.0

    public override init() {
        super.init()
    }

    /// Watches for system-wide drag-and-drop gestures (plain text, links, code, colors, or files from ANY website or app).
    /// Throttled to ~75ms with synchronous `MainActor.assumeIsolated` changeCount checks (zero per-event Task allocations)
    /// and retries promised/lazy drag pasteboard payloads for up to 500ms before marking a changeCount as ignored.
    public var isExternalDragMonitoringActive: Bool {
        externalDragMonitor != nil
    }

    public func startExternalDragMonitoring<Content: View>(
        extractClip: @escaping @MainActor (NSPasteboard) -> ClipItem?,
        configuration: @escaping @MainActor () -> RadialWheelConfiguration,
        airClipConfig: @escaping @MainActor () -> AirClipConfiguration = { AirClipConfiguration() },
        hideInScreenSharing: @escaping @MainActor () -> Bool,
        fontScale: @escaping @MainActor () -> CGFloat = { 1.0 },
        onPrepareBasePayload: @escaping @MainActor (ClipItem) -> Void,
        onExecuteAsync: @escaping @MainActor (ClipItem, RadialMorphAction) async -> RadialMorphExecutionResult,
        onDropActivationResult: (@MainActor (DropActivationResult) -> Void)? = nil,
        onPinToAirOnDrop: (@MainActor (ClipItem, NSPoint, Bool) -> Void)? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        externalDragShouldBeActive = {
            let radialEnabled = configuration().isEnabled
            let airCfg = airClipConfig()
            let airDragEnabled = airCfg.isEnabled && airCfg.dragHoldKey != .disabled
            return radialEnabled || airDragEnabled
        }
        externalDragInstallAction = { [weak self] in
            guard let self else { return }
            self.teardownExternalDragMonitorOnly()
            self.lastObservedExternalDragChangeCount = NSPasteboard(name: .drag).changeCount
            self.pendingExternalDragChangeCount = nil
            self.lastExternalDragPollUptime = 0
            self.externalDragMonitor = ScopedEventMonitor.global(matching: .leftMouseDragged) { [weak self] _ in
                guard let self, self.trackingTimer == nil, !self.stateMachine.isActive else { return }
                let now = ProcessInfo.processInfo.systemUptime
                guard (now - self.lastExternalDragPollUptime) >= Self.externalDragPollMinInterval else { return }
                self.lastExternalDragPollUptime = now

                let dragPB = NSPasteboard(name: .drag)
                let currentCount = dragPB.changeCount
                guard currentCount != self.lastObservedExternalDragChangeCount else { return }

                let radialCfg = configuration()
                let airCfg = airClipConfig()
                let airDragEnabled = airCfg.isEnabled && airCfg.dragHoldKey != .disabled
                guard radialCfg.isEnabled || airDragEnabled else {
                    self.lastObservedExternalDragChangeCount = currentCount
                    self.pendingExternalDragChangeCount = nil
                    return
                }

                if let externalClip = extractClip(dragPB) {
                    self.lastObservedExternalDragChangeCount = currentCount
                    self.pendingExternalDragChangeCount = nil
                    self.beginDragSession(
                        for: externalClip,
                        configuration: radialCfg,
                        airClipConfig: airCfg,
                        hideInScreenSharing: hideInScreenSharing(),
                        fontScale: fontScale(),
                        onPrepareBasePayload: onPrepareBasePayload,
                        onExecuteAsync: onExecuteAsync,
                        onDropActivationResult: onDropActivationResult,
                        onPinToAirOnDrop: onPinToAirOnDrop,
                        content: content
                    )
                } else {
                    // Lazy/promised drag types (Safari, Chrome, Finder, Figma) may populate slightly after drag start.
                    // Allow a bounded retry window before locking out this changeCount.
                    if self.pendingExternalDragChangeCount != currentCount {
                        self.pendingExternalDragChangeCount = currentCount
                        self.pendingExternalDragFirstSeenAt = now
                    } else if (now - self.pendingExternalDragFirstSeenAt) >= Self.externalDragPromiseRetryWindow {
                        self.lastObservedExternalDragChangeCount = currentCount
                        self.pendingExternalDragChangeCount = nil
                    }
                }
            }
        }
        syncExternalDragMonitoring()
    }

    /// Dynamically installs or tears down the global `.leftMouseDragged` monitor so PasteArc has 0% drag-monitor wakeups
    /// whenever both Shake Wheel and Air Drag Hold are disabled or while the Mac is asleep/locked.
    public func syncExternalDragMonitoring(isSystemAsleep: Bool? = nil) {
        if let isSystemAsleep {
            isSystemAsleepForExternalDrag = isSystemAsleep
        }
        let shouldRun = !isSystemAsleepForExternalDrag && (externalDragShouldBeActive?() ?? false)
        if shouldRun {
            if externalDragMonitor == nil {
                externalDragInstallAction?()
            }
        } else {
            teardownExternalDragMonitorOnly()
        }
    }

    private func teardownExternalDragMonitorOnly() {
        externalDragMonitor?.invalidate()
        externalDragMonitor = nil
        pendingExternalDragChangeCount = nil
    }

    public func stopExternalDragMonitoring() {
        teardownExternalDragMonitorOnly()
        externalDragShouldBeActive = nil
        externalDragInstallAction = nil
    }

    /// Starts watching an active drag session from PasteArc or an external app.
    public func beginDragSession<Content: View>(
        for item: ClipItem,
        configuration: RadialWheelConfiguration,
        airClipConfig: AirClipConfiguration = AirClipConfiguration(),
        hideInScreenSharing: Bool,
        fontScale: CGFloat = 1.0,
        dragPayloadSessionIDProvider: (() -> UUID?)? = nil,
        mainPanelFrameProvider: (() -> NSRect?)? = nil,
        onDragExitedMainPanel: (() -> Void)? = nil,
        onWheelPresented: (() -> Void)? = nil,
        wasInternalDropHandled: (() -> Bool)? = nil,
        onDragEnded: (() -> Void)? = nil,
        onPrepareBasePayload: @escaping (ClipItem) -> Void,
        onExecuteAsync: @escaping @MainActor (ClipItem, RadialMorphAction) async -> RadialMorphExecutionResult,
        onDropActivationResult: (@MainActor (DropActivationResult) -> Void)? = nil,
        onPinToAirOnDrop: (@MainActor (ClipItem, NSPoint, Bool) -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        stopSession(immediate: true)

        let isInternal = (mainPanelFrameProvider != nil)
        stateMachine.beginDrag(isInternal: isInternal)
        GlobalInputArbiter.shared.beginDragSession()

        self.activeConfig = configuration
        self.activeAirConfig = airClipConfig
        self.isAirDragArmed = false
        self.isPendingWheelPinToAir = false
        self.didCancelExternalNativeDrag = false
        self.hideInScreenSharing = hideInScreenSharing
        self.dragPayloadSessionIDProvider = dragPayloadSessionIDProvider
        self.mainPanelFrameProvider = mainPanelFrameProvider
        self.onDragExitedMainPanel = onDragExitedMainPanel
        self.onWheelPresentedHandler = onWheelPresented
        self.wasInternalDropHandled = wasInternalDropHandled
        self.onDragEndedHandler = onDragEnded
        self.prepareBasePayloadHandler = onPrepareBasePayload
        self.asyncExecuteHandler = onExecuteAsync
        self.dropActivationFeedbackHandler = onDropActivationResult
        self.onPinToAirOnDrop = onPinToAirOnDrop
        self.viewBuilder = { AnyView(content()) }
        self.detector.reset()
        self.dragStartedAt = ProcessInfo.processInfo.systemUptime
        self.dwellDismissCooldownUntil = 0
        self.postUndoCooldownUntil = 0
        self.cachedHoveredSubSliceKey = nil
        self.cachedHoveredSubSlices = []
        self.wasOptionHeldLastTick = NSEvent.modifierFlags.contains(.option)
        self.hoverEnteredAt = 0
        self.submenuHoverEnteredAt = 0
        self.centerUndoEnteredAt = 0
        self.didFireDwellStartHaptic = false
        self.didFireCenterUndoStartHaptic = false

        session.fontScale = fontScale
        session.draggedItem = item
        session.workingChainedItem = nil
        session.appliedActionChain = []
        session.morphDeltaSummary = nil
        session.morphedPreviewSnippet = nil
        session.actions = configuration.isEnabled ? configuration.resolvedSlices(for: item) : []
        session.hoveredIndex = nil
        session.confirmedIndex = nil
        session.dwellSliceIndex = nil
        session.dwellProgress = 0
        session.isMorphProcessing = false
        session.didLastMorphFail = false
        session.appliedAction = nil
        session.activeSubmenuParentIndex = nil
        session.activeSubmenuActions = []
        session.hoveredSubmenuIndex = nil
        session.confirmedSubmenuIndex = nil
        session.isHoveringCenterUndo = false
        session.centerUndoProgress = 0
        session.didJustUndoInHub = false
        session.isShowingMorphedPill = false
        session.isAppeared = false
        session.isPreviewMode = false

        // 120Hz ProMotion lightweight poll running synchronously in `.common` mode (works inside NSEventTrackingRunLoopMode during drag)
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleDragTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.trackingTimer = timer
    }

    /// Shows an interactive floating preview of the Radial Wheel (e.g. from Settings "Test Wheel").
    public func showInteractivePreview<Content: View>(
        for item: ClipItem,
        actions: [RadialMorphAction],
        hideInScreenSharing: Bool,
        onExecuteAsync: @escaping @MainActor (ClipItem, RadialMorphAction) async -> RadialMorphExecutionResult,
        @ViewBuilder content: @escaping () -> Content
    ) {
        guard !actions.isEmpty else { return }
        stopSession(immediate: true)

        self.hideInScreenSharing = hideInScreenSharing
        self.asyncExecuteHandler = onExecuteAsync
        self.viewBuilder = { AnyView(content()) }

        session.draggedItem = item
        session.actions = actions
        session.hoveredIndex = nil
        session.confirmedIndex = nil
        session.dwellSliceIndex = nil
        session.dwellProgress = 0
        session.isMorphProcessing = false
        session.appliedAction = nil
        session.isShowingMorphedPill = false
        session.isAppeared = false
        session.isPreviewMode = true

        presentWheel(at: NSEvent.mouseLocation, interactiveClicks: true)

        outsideClickMonitor = ScopedEventMonitor.global(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let frame = self.panel?.frame else { return }
            if !frame.contains(NSEvent.mouseLocation) {
                self.stopSession(immediate: false)
            }
        }
    }

    public func triggerPreviewAction(at index: Int) {
        guard let item = session.draggedItem, session.actions.indices.contains(index) else { return }
        let action = session.actions[index]
        session.confirmedIndex = index
        session.confirmedSubmenuIndex = nil
        HapticDetentEngine.stampConfirm()
        let handler = asyncExecuteHandler

        Task { @MainActor [weak self] in
            _ = await handler?(item, action)
            try? await Task.sleep(for: .milliseconds(220))
            self?.stopSession(immediate: false)
        }
    }

    public func triggerPreviewSubAction(at subIndex: Int) {
        guard let item = session.draggedItem, session.activeSubmenuActions.indices.contains(subIndex) else { return }
        let action = session.activeSubmenuActions[subIndex]
        session.confirmedIndex = nil
        session.confirmedSubmenuIndex = subIndex
        HapticDetentEngine.stampConfirm()
        let handler = asyncExecuteHandler

        Task { @MainActor [weak self] in
            _ = await handler?(item, action)
            try? await Task.sleep(for: .milliseconds(220))
            self?.stopSession(immediate: false)
        }
    }

    func cancelActiveSessionWithUndoIfNeeded() {
        if stateMachine.isInternalDrag,
           (stateMachine.didApplyMorph || activeMorphTask != nil),
           let item = session.draggedItem {
            activeMorphTask?.cancel()
            activeMorphTask = nil
            DynamicDragPayloadRegistry.shared.restoreInitialPayload(for: resolvedDragPayloadSessionID)
            prepareBasePayloadHandler?(item)
        }
        stopSession(immediate: false)
    }

    func installEscapeMonitors() {
        removeEscapeMonitors()
        escapeScope = EscapeCancellationScope.install(
            when: { [weak self] in
                self?.stateMachine.isWheelVisible == true
            },
            onEscape: { [weak self] in
                self?.cancelActiveSessionWithUndoIfNeeded()
            }
        )
    }

    func removeEscapeMonitors() {
        escapeScope?.invalidate()
        escapeScope = nil
    }

    /// Cleanly aborts an external app's live macOS CoreDrag session via synthetic `Escape` (`0x35`)
    /// while the mouse button is still held down, preventing the source app's stale unmorphed text/file/image
    /// from dropping into the target app alongside PasteArc's morphed payload or Air Clip.
    func cancelExternalNativeDragIfNeeded() {
        guard !stateMachine.isInternalDrag,
              !didCancelExternalNativeDrag,
              (NSEvent.pressedMouseButtons & 1) != 0,
              AccessibilityPermissionHelper.isAccessibilityGranted else {
            return
        }
        didCancelExternalNativeDrag = true
        let hadEscapeScope = (escapeScope != nil)
        if hadEscapeScope {
            removeEscapeMonitors()
        }
        Task { @MainActor [weak self] in
            _ = await DirectStampDispatcher.triggerKeystrokeAsync(keyCode: 0x35)
            try? await Task.sleep(for: .milliseconds(30))
            guard let self, hadEscapeScope, self.stateMachine.isWheelVisible else { return }
            self.installEscapeMonitors()
        }
    }

    public func stopSession(immediate: Bool = false) {
        GlobalInputArbiter.shared.endDragSession()
        SurfaceArbitrator.shared.didDismiss(.shakeWheel)
        let wasInternal = stateMachine.isInternalDrag
        stateMachine.reset()
        let gen = stateMachine.sessionGeneration

        trackingTimer?.invalidate()
        trackingTimer = nil
        if activeMorphTask != nil {
            activeMorphTask?.cancel()
            activeMorphTask = nil
            if let sid = resolvedDragPayloadSessionID {
                DynamicDragPayloadRegistry.shared.cancelMorphInFlight(for: sid)
            }
        }
        removeEscapeMonitors()
        outsideClickMonitor?.invalidate()
        outsideClickMonitor = nil
        detector.reset()
        lastMorphPayload = nil
        wasOptionHeldLastTick = false
        dragPayloadSessionIDProvider = nil

        // Re-sync drag pasteboard changeCount after internal drags so our own drag never false-triggers external monitoring
        if wasInternal {
            lastObservedExternalDragChangeCount = NSPasteboard(name: .drag).changeCount
            pendingExternalDragChangeCount = nil
        }

        let endCallback = onDragEndedHandler
        onDragEndedHandler = nil
        mainPanelFrameProvider = nil
        onDragExitedMainPanel = nil
        onWheelPresentedHandler = nil
        wasInternalDropHandled = nil
        onPinToAirOnDrop = nil
        isAirDragArmed = false
        isPendingWheelPinToAir = false
        didCancelExternalNativeDrag = false
        endCallback?()

        airDragBadgeState.isAppeared = false
        airDragBadgePanel?.orderOut(nil)
        airDragBadgePanel?.contentView = nil
        morphedPillPanel?.orderOut(nil)
        morphedPillPanel?.contentView = nil
        session.isShowingMorphedPill = false
        session.isMorphProcessing = false
        session.dwellSliceIndex = nil
        session.dwellProgress = 0
        session.activeSubmenuParentIndex = nil
        session.activeSubmenuActions = []
        session.hoveredSubmenuIndex = nil
        session.confirmedSubmenuIndex = nil
        session.isHoveringCenterUndo = false
        session.centerUndoProgress = 0
        session.didJustUndoInHub = false

        if immediate {
            panel?.orderOut(nil)
            panel?.contentView = nil
            session.isAppeared = false
            session.hoveredIndex = nil
            session.confirmedIndex = nil
            session.appliedAction = nil
            session.appliedActionChain = []
            session.workingChainedItem = nil
            session.morphDeltaSummary = nil
            session.morphedPreviewSnippet = nil
            session.draggedItem = nil
        } else {
            session.isAppeared = false
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard let self, self.stateMachine.sessionGeneration == gen, !self.stateMachine.isWheelVisible else { return }
                self.panel?.orderOut(nil)
                self.panel?.contentView = nil
                self.session.hoveredIndex = nil
                self.session.confirmedIndex = nil
                self.session.appliedAction = nil
                self.session.appliedActionChain = []
                self.session.workingChainedItem = nil
                self.session.morphDeltaSummary = nil
                self.session.morphedPreviewSnippet = nil
                self.session.draggedItem = nil
            }
        }
    }

}
