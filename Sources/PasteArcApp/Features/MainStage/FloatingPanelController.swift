import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices

/// Child-driven layout specification used by FloatingPanelController.
/// Deliberately scoped ONLY to intentional structural modes (`viewMode` + `showTimeline` + `showSequenceRail`)
/// so switching tabs, Pinboards, searching, or scrubbing Timeline NEVER causes the window to jump or bounce.
public struct StageLayoutSpec: Equatable, Sendable {
    public let viewMode: ClipboardViewMode
    public let showTimeline: Bool
    public let showSequenceRail: Bool

    public init(
        viewMode: ClipboardViewMode,
        showTimeline: Bool,
        showSequenceRail: Bool = false
    ) {
        self.viewMode = viewMode
        self.showTimeline = showTimeline
        self.showSequenceRail = showSequenceRail
    }
}

/// Dynamic, zero-drift Spotlight floating panel controller with:
/// - Unified `TargetAppTracker.shared` focus tracking (zero duplicate workspace observers)
/// - Immutable `RestingStageAnchor` so opening/closing Timeline, Sequence Rail, or changing View Mode
///   NEVER causes vertical step-shifting or permanent horizontal drift
/// - Normalized screen-relative position memory that automatically stays centered across displays.
///
/// SRP extensions:
/// - `SpotlightPanel.swift` (visible-edge resize hit-testing, 120Hz center-snap drag, HUD panel)
/// - `FloatingPanelController+Geometry.swift` (stage frame math, display re-clamp, user drag/resize persistence)
/// - `FloatingPanelController+QueuePillAndMonitors.swift` (Sequence mini-HUD pill, aux-window & event monitors)
@MainActor
public final class FloatingPanelController: NSObject, NSWindowDelegate {
    typealias RestingStageAnchor = StageGeometryCore.RestingAnchor

    var mainPanel: SpotlightPanel?
    var queuePillPanel: NonActivatingHUDPanel?
    private var targetAppObserverToken: UUID?
    var shouldDismissOnResignKey: () -> Bool = { true }
    var keyDownHandler: ((NSEvent) -> Bool)?
    var keyMonitor: ScopedEventMonitor?
    var globalClickMonitor: ScopedEventMonitor?
    var lastShownAt: Date = .distantPast
    var isSettingFrameProgrammatically: Bool = false
    var hasInstalledContentView: Bool = false
    var hasInstalledQueuePillContentView: Bool = false
    var manualHeightOverride: CGFloat?
    var restingAnchor: RestingStageAnchor?
    var restingBaseWidth: CGFloat?
    var isSequenceRailOpen: Bool = false
    var allocatedTimelineSlot: Bool = false
    var allocatedSequenceSlot: Bool = false
    private var isHidingAnimated: Bool = false
    private var hideAnimationGeneration: UInt64 = 0
    var queuePillGeneration: UInt64 = 0
    public static let sequenceRailExtraWidth: CGFloat = StageGeometryCore.sequenceRailExtraWidth
    public static let timelineSlotExtraHeight: CGFloat = StageGeometryCore.timelineSlotExtraHeight
    public var onVisibilityChanged: ((Bool) -> Void)?
    public var onPreviousAppChanged: ((NSRunningApplication?) -> Void)?
    public var onSlotAllocationChanged: ((Bool, Bool) -> Void)?

    var currentViewMode: ClipboardViewMode = .horizontalGrid

    func publishSlotAllocation(timeline: Bool, sequence: Bool) {
        allocatedTimelineSlot = timeline
        allocatedSequenceSlot = sequence
        isSequenceRailOpen = sequence
        onSlotAllocationChanged?(timeline, sequence)
    }

    public override init() {
        super.init()
        targetAppObserverToken = TargetAppTracker.shared.addObserver { [weak self] app in
            self?.onPreviousAppChanged?(app)
        }
    }

    public var isVisible: Bool {
        mainPanel?.isVisible ?? false
    }

    public var currentPanelFrame: NSRect? {
        guard let panel = mainPanel, panel.isVisible else { return nil }
        return panel.frame
    }

    public var previousFrontmostAppRef: NSRunningApplication? {
        TargetAppTracker.shared.resolvedTargetApp()
    }

    public func toggle<Content: View>(
        hideInScreenSharing: Bool,
        layoutSpec: StageLayoutSpec,
        shouldDismissOnFocusLoss: @escaping () -> Bool = { true },
        onKeyDown: ((NSEvent) -> Bool)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        if let mainPanel, mainPanel.isVisible, !isHidingAnimated {
            hide()
            return
        }
        show(
            hideInScreenSharing: hideInScreenSharing,
            layoutSpec: layoutSpec,
            shouldDismissOnFocusLoss: shouldDismissOnFocusLoss,
            onKeyDown: onKeyDown,
            content: content
        )
    }

    public func show<Content: View>(
        hideInScreenSharing: Bool,
        activateOnShow: Bool = false,
        layoutSpec: StageLayoutSpec,
        shouldDismissOnFocusLoss: @escaping () -> Bool = { true },
        onKeyDown: ((NSEvent) -> Bool)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        SurfaceArbitrator.shared.willPresent(.mainStage)
        self.hideAnimationGeneration &+= 1
        self.isHidingAnimated = false
        self.shouldDismissOnResignKey = shouldDismissOnFocusLoss
        self.keyDownHandler = onKeyDown
        self.lastShownAt = Date()
        self.manualHeightOverride = nil
        installMonitors()

        TargetAppTracker.shared.captureCurrentIfExternal()

        let targetPanel = mainPanel ?? createMainPanel()
        targetPanel.delegate = self
        targetPanel.sharingType = hideInScreenSharing ? .none : .readOnly

        if !hasInstalledContentView {
            let hostingView = NSHostingView(rootView: content())
            hostingView.wantsLayer = true
            hostingView.layer?.backgroundColor = NSColor.clear.cgColor
            hostingView.autoresizingMask = [.width, .height]
            targetPanel.contentView = hostingView
            hasInstalledContentView = true
        }

        targetPanel.ignoresMouseEvents = false
        publishSlotAllocation(timeline: layoutSpec.showTimeline, sequence: layoutSpec.showSequenceRail)
        if let targetFrame = computeStageFrame(for: layoutSpec) {
            isSettingFrameProgrammatically = true
            targetPanel.alphaValue = 1.0
            targetPanel.setFrame(targetFrame, display: true, animate: false)
            isSettingFrameProgrammatically = false
        } else {
            targetPanel.alphaValue = 1.0
        }

        if activateOnShow {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        // SpotlightPanel is `.nonactivatingPanel` with `canBecomeKey = true`, so `orderFrontRegardless` +
        // `makeKeyAndOrderFront` floats directly over Full-Screen Spaces without switching Desktops.
        targetPanel.orderFrontRegardless()
        targetPanel.makeKeyAndOrderFront(nil)

        self.mainPanel = targetPanel
        self.currentViewMode = layoutSpec.viewMode
        onPreviousAppChanged?(TargetAppTracker.shared.resolvedTargetApp())
        onVisibilityChanged?(true)
    }

    public func updateScreenSharingProtection(_ hide: Bool) {
        let type: NSWindow.SharingType = hide ? .none : .readOnly
        mainPanel?.sharingType = type
        queuePillPanel?.sharingType = type
    }

    /// Detaches the main clipboard SwiftUI hosting hierarchy when the panel has been hidden at idle,
    /// releasing its Retina Liquid Glass compositor backing store until the user reopens PasteArc.
    public func releaseIdleContentViewIfHidden() {
        guard !isVisible, !isHidingAnimated, let panel = mainPanel, hasInstalledContentView else { return }
        panel.contentView = nil
        hasInstalledContentView = false
    }

    /// Reliably returns focus to the last external app (used by Main Stage auto-paste).
    public func restorePreviousAppFocus() {
        TargetAppTracker.shared.restoreFocus()
    }

    /// Hides panel and reliably returns focus to the previously active app on macOS 14+ so Direct Auto-Paste lands in it.
    public func hide(restoreFocus: Bool = true, animated: Bool = true) {
        NativeMenuPresenter.dismissFullScreenMenuIfOpen()
        removeMonitors()
        mainPanel?.resetResizeState()
        SurfaceArbitrator.shared.didDismiss(.mainStage)
        guard let panel = mainPanel, panel.isVisible else {
            onVisibilityChanged?(false)
            if restoreFocus { restorePreviousAppFocus() }
            return
        }
        hideAnimationGeneration &+= 1
        let gen = hideAnimationGeneration
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isHidingAnimated = false
            panel.ignoresMouseEvents = false
            panel.alphaValue = 1.0
            panel.orderOut(nil)
            onVisibilityChanged?(false)
            if restoreFocus { restorePreviousAppFocus() }
            return
        }
        isHidingAnimated = true
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.13
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, self.isHidingAnimated, self.hideAnimationGeneration == gen else { return }
                self.isHidingAnimated = false
                panel?.orderOut(nil)
                panel?.alphaValue = 1.0
                panel?.ignoresMouseEvents = false
                self.onVisibilityChanged?(false)
                if restoreFocus { self.restorePreviousAppFocus() }
            }
        })
    }

    /// Smoothly vanishes the clipboard panel when the user drags an item outside its bounds,
    /// without disrupting the active macOS drag-and-drop session.
    public func hideForExternalDrag() {
        NativeMenuPresenter.dismissFullScreenMenuIfOpen()
        SurfaceArbitrator.shared.didDismiss(.mainStage)
        guard let panel = mainPanel, panel.isVisible else { return }
        removeMonitors()
        panel.ignoresMouseEvents = true
        hideAnimationGeneration &+= 1
        let gen = hideAnimationGeneration
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isHidingAnimated = false
            panel.orderOut(nil)
            panel.alphaValue = 1.0
            panel.ignoresMouseEvents = false
            onVisibilityChanged?(false)
        } else {
            isHidingAnimated = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.11
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self, weak panel] in
                Task { @MainActor in
                    guard let self, self.isHidingAnimated, self.hideAnimationGeneration == gen else { return }
                    self.isHidingAnimated = false
                    panel?.orderOut(nil)
                    panel?.alphaValue = 1.0
                    panel?.ignoresMouseEvents = false
                    self.onVisibilityChanged?(false)
                }
            })
        }
    }

    public func activatePanelForSearch() {
        guard let panel = mainPanel, panel.isVisible else { return }
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        guard let panel = notification.object as? SpotlightPanel, panel === mainPanel else { return }
    }

    private func createMainPanel() -> SpotlightPanel {
        let panel = SpotlightPanel(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 480),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.minSize = NSSize(width: 680, height: 316)
        panel.maxSize = NSSize(width: 1760, height: 920)
        panel.acceptsMouseMovedEvents = true
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isMovable = true
        panel.isMovableByWindowBackground = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.onUserResizeCompleted = { [weak self] newFrame in
            guard let self else { return }
            self.manualHeightOverride = newFrame.height
            self.saveUserRestingGeometry(newFrame, in: panel.screen?.visibleFrame ?? self.activeVisibleFrame(), snappedToCenter: false)
        }
        panel.onUserMoveCompleted = { [weak self, weak panel] finalFrame, snappedToCenter in
            guard let self, let panel else { return }
            self.handleUserMoveCompleted(finalFrame, snappedToCenter: snappedToCenter, on: panel)
        }
        return panel
    }
}
