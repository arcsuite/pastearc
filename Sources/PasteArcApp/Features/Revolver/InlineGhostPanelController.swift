import AppKit
import CoreGraphics
import SwiftUI
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices


/// Non-activating borderless panel for Revolver.
/// Keeps the user's active text box focused while supporting single-click paste, calm scrolling, and scoped event-tap navigation.
/// When Accessibility (`CGEventTap`) is unavailable, `allowKeyFallback` enables local keyboard navigation cleanly.
final class RevolverPanel: NSPanel {
    var allowKeyFallback: Bool = false
    override var canBecomeKey: Bool { allowKeyFallback }
    override var canBecomeMain: Bool { false }
}

/// Exact screen-space geometry captured when the user clicks the Inline Text-Box Hook.
public struct RevolverHookAnchor: Sendable {
    public let textBoxFrame: CGRect
    public let hookFrame: CGRect
    public let hookDockEdge: OuterLipPlacement.DockEdge
    public let isRTL: Bool

    public init(
        textBoxFrame: CGRect,
        hookFrame: CGRect,
        hookDockEdge: OuterLipPlacement.DockEdge,
        isRTL: Bool
    ) {
        self.textBoxFrame = textBoxFrame
        self.hookFrame = hookFrame
        self.hookDockEdge = hookDockEdge
        self.isRTL = isRTL
    }
}

@MainActor
@Observable
public final class InlineGhostSessionState {
    public enum DockEdge: Sendable, Equatable {
        /// Revolver sits below the active text box -> directional pointer sits on TOP edge facing up.
        case top
        /// Revolver sits above the active text box -> directional pointer sits on BOTTOM edge facing down.
        case bottom
    }

    public var items: [ClipItem] = []
    public var activeIndex: Int = 0
    public var scrollFraction: CGFloat = 0
    public var isAppeared: Bool = false
    public var isStamping: Bool = false
    public var isPinnedFilterActive: Bool = false
    /// Edge facing the active text box (drives entrance animation anchor).
    public var dockEdge: DockEdge = .top

    // Inline ⌘⌫ Delete Confirmation + Undo State
    public var pendingDeleteClipID: UUID? = nil
    public var dissolvingClipID: UUID? = nil
    public var dissolveStartedAt: Date? = nil
    public var reassemblingClipID: UUID? = nil
    public var reassembleStartedAt: Date? = nil
    public var deletedUndoStack: [(item: ClipItem, index: Int)] = []

    public var activeItem: ClipItem? {
        guard activeIndex >= 0 && activeIndex < items.count else { return nil }
        return items[activeIndex]
    }

    public func step(by delta: Int, isMomentum: Bool = false, allowBoundaryFeedback: Bool = true) -> Bool {
        guard isAppeared, !isStamping, !items.isEmpty, dissolvingClipID == nil else { return false }
        pendingDeleteClipID = nil
        let next = min(max(activeIndex + delta, 0), items.count - 1)
        guard next != activeIndex else {
            if allowBoundaryFeedback {
                HapticDetentEngine.boundaryStop()
                RevolverSoundEngine.shared.playBoundaryStop()
            }
            return false
        }
        activeIndex = next
        scrollFraction = 0
        HapticDetentEngine.revolverDetent()
        RevolverSoundEngine.shared.playDetentTick(stepIndex: next, isMomentum: isMomentum)
        return true
    }

    public func jump(to index: Int, silent: Bool = false) {
        guard isAppeared, !isStamping, index >= 0 && index < items.count, dissolvingClipID == nil else { return }
        guard index != activeIndex else { return }
        pendingDeleteClipID = nil
        activeIndex = index
        scrollFraction = 0
        if !silent {
            HapticDetentEngine.revolverDetent()
            RevolverSoundEngine.shared.playDetentTick(stepIndex: index)
        }
    }

    public func cycleForward() {
        guard isAppeared, !isStamping, !items.isEmpty, dissolvingClipID == nil else { return }
        pendingDeleteClipID = nil
        activeIndex = (activeIndex + 1) % items.count
        scrollFraction = 0
        HapticDetentEngine.revolverDetent()
        RevolverSoundEngine.shared.playDetentTick(stepIndex: activeIndex)
    }
}

/// Caret/cursor-anchored Revolver Quick-Paste Palette controller with rock-solid focus handoff,
/// single-click pasting, calm scroll physics, and zero surprise auto-paste on ⌘ release.
@MainActor
public final class InlineGhostPanelController: NSObject {
    var stateMachine = RevolverStateMachine()
    var panel: RevolverPanel?
    var sessionTargetApp: NSRunningApplication?
    var scrollMonitor: ScopedEventMonitor?
    var globalScrollMonitor: ScopedEventMonitor?
    var outsideClickMonitor: ScopedEventMonitor?
    var localOutsideClickMonitor: ScopedEventMonitor?
    var workspaceActivationObserver: (any NSObjectProtocol)?
    var hideTask: Task<Void, Never>?
    let caretAXObserver = LiveCaretAXObserver()
    var lastCaretUpdateAt: TimeInterval = 0
    var lastShownAt: Date = .distantPast
    var scrollAccumulator: CGFloat = 0
    var hasFiredBoundaryThisGesture: Bool = false
    var lastScrollWasPrecise: Bool? = nil
    var lastHandledScrollTimestamp: TimeInterval = -1
    var lastScrollFractionCommitTime: TimeInterval = 0
    var scrollSettleTask: Task<Void, Never>?
    var commitHandler: ((Bool) -> Void)?
    var openFullStageHandler: (() -> Void)?
    var pinToAirHandler: ((ClipItem, NSPoint?) -> Void)?
    var togglePinHandler: ((ClipItem) -> Void)?
    var deleteItemHandler: ((ClipItem) -> Void)?
    var undoDeleteItemHandler: ((ClipItem) -> Void)?
    var allUnfilteredItems: [ClipItem] = []
    var isPinnedFilterActive: Bool {
        get { session.isPinnedFilterActive }
        set { session.isPinnedFilterActive = newValue }
    }

    // Strictly scoped CGEventTap active ONLY while Revolver is visible (0% idle overhead),
    // with an automatic local key-monitor fallback when Accessibility permission is unavailable.
    var keyEventTap: CFMachPort?
    var keyEventTapSource: CFRunLoopSource?
    var escapeFallbackScope: EscapeCancellationScope?
    static weak var activeInstance: InlineGhostPanelController?

    public let session = InlineGhostSessionState()

    public override init() {
        super.init()
        TargetAppTracker.shared.captureCurrentIfExternal()
    }

    public var isVisible: Bool {
        stateMachine.isPresentingOrVisible && (panel?.isVisible ?? false)
    }

    public func updateScreenSharingProtection(_ hide: Bool) {
        panel?.sharingType = hide ? .none : .readOnly
    }

    public func toggle<Content: View>(
        items: [ClipItem],
        hideInScreenSharing: Bool,
        fallbackTargetApp: NSRunningApplication? = nil,
        fallbackAnchorFrame: NSRect? = nil,
        fallbackAnchorIsTextBox: Bool = false,
        hookAnchor: RevolverHookAnchor? = nil,
        onOpenFullStage: (() -> Void)? = nil,
        onPinToAir: ((ClipItem, NSPoint?) -> Void)? = nil,
        onTogglePin: ((ClipItem) -> Void)? = nil,
        onDeleteItem: ((ClipItem) -> Void)? = nil,
        onUndoDeleteItem: ((ClipItem) -> Void)? = nil,
        onAutoCommit: @escaping (Bool) -> Void,
        @ViewBuilder content: () -> Content
    ) {
        if stateMachine.isPresentingOrVisible, panel?.isVisible == true {
            hide(restoreFocus: true)
            return
        }
        show(
            items: items,
            hideInScreenSharing: hideInScreenSharing,
            fallbackTargetApp: fallbackTargetApp,
            fallbackAnchorFrame: fallbackAnchorFrame,
            fallbackAnchorIsTextBox: fallbackAnchorIsTextBox,
            hookAnchor: hookAnchor,
            onOpenFullStage: onOpenFullStage,
            onPinToAir: onPinToAir,
            onTogglePin: onTogglePin,
            onDeleteItem: onDeleteItem,
            onUndoDeleteItem: onUndoDeleteItem,
            onAutoCommit: onAutoCommit,
            content: content
        )
    }

    public func show<Content: View>(
        items: [ClipItem],
        hideInScreenSharing: Bool,
        fallbackTargetApp: NSRunningApplication? = nil,
        fallbackAnchorFrame: NSRect? = nil,
        fallbackAnchorIsTextBox: Bool = false,
        hookAnchor: RevolverHookAnchor? = nil,
        onOpenFullStage: (() -> Void)? = nil,
        onPinToAir: ((ClipItem, NSPoint?) -> Void)? = nil,
        onTogglePin: ((ClipItem) -> Void)? = nil,
        onDeleteItem: ((ClipItem) -> Void)? = nil,
        onUndoDeleteItem: ((ClipItem) -> Void)? = nil,
        onAutoCommit: @escaping (Bool) -> Void,
        @ViewBuilder content: () -> Content
    ) {
        let recent = Array(items.prefix(12))
        guard !recent.isEmpty else { return }

        hideTask?.cancel()
        hideTask = nil
        cancelScrollSettle()
        scrollAccumulator = 0
        hasFiredBoundaryThisGesture = false
        lastScrollWasPrecise = nil
        lastHandledScrollTimestamp = -1
        let gen = stateMachine.beginShow()

        sessionTargetApp = TargetAppTracker.shared.resolvedTargetApp(fallback: fallbackTargetApp)

        allUnfilteredItems = recent
        isPinnedFilterActive = false
        session.items = recent
        session.activeIndex = 0
        session.scrollFraction = 0
        session.isAppeared = false
        session.isStamping = false
        session.pendingDeleteClipID = nil
        session.dissolvingClipID = nil
        session.dissolveStartedAt = nil
        session.reassemblingClipID = nil
        session.reassembleStartedAt = nil
        session.deletedUndoStack.removeAll()
        lastShownAt = Date()
        commitHandler = onAutoCommit
        openFullStageHandler = onOpenFullStage
        pinToAirHandler = onPinToAir
        togglePinHandler = onTogglePin
        deleteItemHandler = onDeleteItem
        undoDeleteItemHandler = onUndoDeleteItem

        SurfaceArbitrator.shared.willPresent(.revolver)
        let hud = panel ?? createRevolverPanel()
        hud.appearance = nil
        hud.sharingType = hideInScreenSharing ? .none : .readOnly

        if let existingHosting = hud.contentView as? NSHostingView<Content> {
            existingHosting.rootView = content()
        } else {
            let hosting = NSHostingView(rootView: content())
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            hosting.autoresizingMask = [.width, .height]
            hud.contentView = hosting
        }

        let panelSize: CGSize
        let placement: SmartRevolverPlacement
        if let hookAnchor {
            let anchorPoint = CGPoint(x: hookAnchor.hookFrame.midX, y: hookAnchor.hookFrame.midY)
            let visibleFrame = activeVisibleFrame(near: anchorPoint) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            panelSize = Self.preferredPanelSize(forItemCount: recent.count, visibleFrame: visibleFrame)
            placement = hookAnchoredPlacement(for: hookAnchor, panelSize: panelSize, visibleFrame: visibleFrame)
        } else {
            let targetPID = sessionTargetApp?.processIdentifier
            var anchor = CaretAnchorResolver.resolveAnchor(forTargetPID: targetPID)
            if anchor.source == .mouseCursor, fallbackAnchorIsTextBox, let fallbackFrame = fallbackAnchorFrame {
                let center = CGPoint(x: fallbackFrame.midX, y: fallbackFrame.midY)
                anchor = CaretAnchorResult(
                    anchorPoint: center,
                    anchorRect: fallbackFrame,
                    focusedElementRect: fallbackFrame,
                    isRTLTextBox: false,
                    source: .accessibilityFocusedElement
                )
            }
            let visibleFrame = activeVisibleFrame(near: anchor.anchorPoint) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            panelSize = Self.preferredPanelSize(forItemCount: recent.count, visibleFrame: visibleFrame)
            placement = clampedSmartPlacement(
                for: anchor,
                panelSize: panelSize,
                visibleFrame: visibleFrame
            )
        }
        session.dockEdge = placement.dockEdge
        let targetFrame = NSRect(origin: placement.origin, size: panelSize)

        self.panel = hud
        hud.ignoresMouseEvents = false
        hud.alphaValue = 1.0
        hud.setFrame(targetFrame, display: true, animate: false)
        hud.orderFrontRegardless()

        installEventMonitors()
        registerTemporaryNavigationHotKeys()

        DispatchQueue.main.async { [weak self] in
            guard let self, self.stateMachine.markAppeared(generation: gen) else { return }
            self.session.isAppeared = true
        }

        startWindowGeometryTracking()
        HapticDetentEngine.scrubTick()
    }

    public func commitStamp(
        asPlainText: Bool,
        autoPasteEnabled: Bool = true,
        onResult: ((DirectStampCommitResult) -> Void)? = nil,
        performCopy: @escaping (ClipItem, Bool) async -> Void
    ) {
        guard let chosen = session.activeItem, !stateMachine.isStamping else {
            if !stateMachine.isStamping { hide(restoreFocus: true) }
            return
        }
        let stampGen = stateMachine.beginStamp()
        removeEventMonitors()
        unregisterTemporaryNavigationHotKeys()
        stopWindowGeometryTracking()
        session.scrollFraction = 0
        session.isStamping = true
        HapticDetentEngine.stampConfirm()

        let targetApp = sessionTargetApp ?? TargetAppTracker.shared.resolvedTargetApp()
        Task { @MainActor [weak self] in
            await performCopy(chosen, asPlainText)
            try? await Task.sleep(for: .milliseconds(28))
            guard let self,
                  self.stateMachine.sessionGeneration == stampGen,
                  self.stateMachine.isStamping else {
                return
            }
            let alreadyFrontmost = (targetApp != nil
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == targetApp?.processIdentifier
                && !NSApplication.shared.isActive)
            self.hide(restoreFocus: !alreadyFrontmost)

            guard autoPasteEnabled else {
                onResult?(.copiedToClipboard)
                return
            }
            let result = await FocusHandoffEngine.waitAndTriggerPaste(
                for: targetApp,
                alreadyFrontmost: alreadyFrontmost
            )
            onResult?(result)
        }
    }



    public func hide(restoreFocus: Bool = false, animated: Bool = true) {
        SurfaceArbitrator.shared.didDismiss(.revolver)
        hideTask?.cancel()
        hideTask = nil
        cancelScrollSettle()
        scrollAccumulator = 0
        hasFiredBoundaryThisGesture = false
        lastScrollWasPrecise = nil
        lastHandledScrollTimestamp = -1
        removeEventMonitors()
        unregisterTemporaryNavigationHotKeys()
        stopWindowGeometryTracking()
        commitHandler = nil
        pinToAirHandler = nil
        togglePinHandler = nil
        deleteItemHandler = nil
        undoDeleteItemHandler = nil
        allUnfilteredItems.removeAll()
        session.isPinnedFilterActive = false

        let shouldAnimate = animated && (panel?.isVisible == true) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let hideGen = stateMachine.beginHide(animated: shouldAnimate)
        session.isAppeared = false
        session.pendingDeleteClipID = nil

        let completePanelOrderOut: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.panel?.ignoresMouseEvents = false
            self.panel?.orderOut(nil)
            // Detach NSHostingView cleanly on close so any mid-drag SwiftUI DragGesture
            // inside the non-activating NSPanel is torn down and can never stay latched to the cursor.
            self.panel?.contentView = nil
            self.session.items.removeAll()
            self.session.isStamping = false
            self.session.dissolvingClipID = nil
            self.session.dissolveStartedAt = nil
            self.session.reassemblingClipID = nil
            self.session.reassembleStartedAt = nil
            self.session.scrollFraction = 0
        }

        if shouldAnimate {
            panel?.ignoresMouseEvents = true
            hideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(130))
                guard !Task.isCancelled, let self, self.stateMachine.finalizeHide(generation: hideGen) else { return }
                completePanelOrderOut()
                self.hideTask = nil
            }
        } else {
            completePanelOrderOut()
        }

        if restoreFocus {
            TargetAppTracker.shared.restoreFocus(to: sessionTargetApp)
        }
    }

}
