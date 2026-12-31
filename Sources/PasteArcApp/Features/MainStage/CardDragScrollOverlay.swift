import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices

/// Per-card isolated `@Observable` lift/drag state so holding or dragging one card
/// never invalidates sibling cards or `PasteArcRootView`.
@MainActor
@Observable
final class CardLiftVisualState {
    var isHoldLifted: Bool = false
    var isDragging: Bool = false
}

/// Snapshot metadata used to render the translucent Liquid-Glass Card-to-Pill morph token during drag.
struct CardDragTokenMetadata {
    let title: String
    let subtitle: String
    let symbolName: String
    let accentNSColor: NSColor
    let thumbnail: NSImage?
    let sourceAppIcon: NSImage?
    let swatchNSColor: NSColor?
    let isSecret: Bool
    let isDark: Bool
}

/// Single, exclusive AppKit router for the clipboard stage enabling **Hybrid Smart-Axis + 240ms Brief Hold**
/// directly over clip cards AND empty scroll gaps — with zero overlap against `ScrollViewPanBridge`,
/// floating overlays, SwiftUI buttons, taps, double-clicks, or context menus:
/// - Dragging along the scroll axis (L/R in Horizontal Grid, U/D in Vertical List) -> smooth 120Hz incremental grab-scroll.
/// - Dragging perpendicular to the scroll axis (e.g. pulling a card UP out of the dock) -> instant drag-and-drop lift.
/// - Holding for 240ms -> gentle `.alignment` haptic + subtle card lift -> drag in ANY direction.
/// - Releasing after a 240ms hold without dragging -> cancels cleanly without firing an accidental tap/copy.
@MainActor
final class CardDragScrollRouter {
    static let shared = CardDragScrollRouter()

    private struct WeakBridge {
        weak var view: CardDragBridgeNSView?
    }

    private enum Mode {
        case idle
        case pendingCard
        case pendingEmptySpace
        case scrolling
    }

    private var bridges: [WeakBridge] = []
    private var liftStatesByClipID: [UUID: CardLiftVisualState] = [:]
    private var eventMonitor: ScopedEventMonitor?
    private var resignKeyObserver: (any NSObjectProtocol)?
    private var resignActiveObserver: (any NSObjectProtocol)?

    private var mode: Mode = .idle
    private weak var activeBridge: CardDragBridgeNSView?
    private weak var activeScrollView: NSScrollView?
    private var activeAxis: ScrollPanAxis = .horizontal
    private var isHoldLifted: Bool = false
    private var isClosedHandCursorPushed: Bool = false
    private var startScreenPoint: NSPoint = .zero
    private var holdTimer: Timer?
    private let physics = TrackpadScrollPhysicsEngine()

    private static let dragThresholdPoints: CGFloat = 5.0
    private static let holdLiftDuration: TimeInterval = 0.24
    private static let perpendicularBias: CGFloat = 1.15

    private init() {}

    func liftState(for clipID: UUID) -> CardLiftVisualState {
        if let existing = liftStatesByClipID[clipID] {
            return existing
        }
        let fresh = CardLiftVisualState()
        liftStatesByClipID[clipID] = fresh
        return fresh
    }

    func register(_ bridge: CardDragBridgeNSView) {
        bridges.removeAll { $0.view == nil || $0.view === bridge }
        bridges.append(WeakBridge(view: bridge))
        installMonitorsIfNeeded()
    }

    func unregister(_ bridge: CardDragBridgeNSView) {
        bridges.removeAll { $0.view == nil || $0.view === bridge }
        if activeBridge === bridge {
            resetAllState()
        }
        if bridges.isEmpty {
            removeMonitors()
            liftStatesByClipID.removeAll()
        }
    }

    func stopMomentum() {
        physics.stopAllAnimations()
    }

    private func installMonitorsIfNeeded() {
        if eventMonitor == nil {
            let mask: NSEvent.EventTypeMask = [
                .leftMouseDown,
                .leftMouseDragged,
                .leftMouseUp,
                .rightMouseDown,
                .otherMouseDown,
                .scrollWheel
            ]
            eventMonitor = ScopedEventMonitor.local(matching: mask) { [weak self] event in
                guard let self else { return event }
                return self.handleEvent(event) ? nil : event
            }
        }

        if resignKeyObserver == nil {
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resetAllState()
                }
            }
        }

        if resignActiveObserver == nil {
            resignActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resetAllState()
                }
            }
        }
    }

    private func removeMonitors() {
        eventMonitor?.invalidate()
        eventMonitor = nil
        if let obs = resignKeyObserver {
            NotificationCenter.default.removeObserver(obs)
            resignKeyObserver = nil
        }
        if let obs = resignActiveObserver {
            NotificationCenter.default.removeObserver(obs)
            resignActiveObserver = nil
        }
        resetAllState()
    }

    private func setClosedHandCursor(_ active: Bool) {
        if active && !isClosedHandCursorPushed {
            NSCursor.closedHand.push()
            isClosedHandCursorPushed = true
        } else if !active && isClosedHandCursorPushed {
            NSCursor.pop()
            isClosedHandCursorPushed = false
        }
    }

    private func resetAllState() {
        stopMomentum()
        cancelPendingState()
        setClosedHandCursor(false)
    }

    /// Returns `true` to swallow the event, `false` to pass it through.
    private func handleEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .scrollWheel:
            if mode == .scrolling {
                resetAllState()
            } else {
                stopMomentum()
            }
            return false
        case .rightMouseDown, .otherMouseDown:
            resetAllState()
            return false
        case .leftMouseDown:
            return handleMouseDown(event)
        case .leftMouseDragged:
            return handleMouseDragged(event)
        case .leftMouseUp:
            return handleMouseUp(event)
        default:
            return false
        }
    }

    private func handleMouseDown(_ event: NSEvent) -> Bool {
        stopMomentum()
        cancelPendingState()
        setClosedHandCursor(false)

        guard let win = event.window else { return false }
        // Let double-clicks and modifier clicks (⌘ multi-select, ⇧ range, ⌥ sequence) pass straight through
        guard event.clickCount == 1 else { return false }
        let mods = event.modifierFlags.intersection([.command, .shift, .control])
        guard mods.isEmpty else { return false }

        // Resolve the actual top-most view under the cursor so overlays (toast, lightbox, inspector, search bar, buttons)
        // are NEVER hijacked by cards underneath them.
        guard let hitView = win.contentView?.hitTest(event.locationInWindow) else {
            return false
        }
        if hitView is NSControl || hitView is NSTextView {
            return false
        }

        // 1. Check if the click landed on a visible, unclipped clip card inside its scroll viewport
        if let (bridge, scrollView) = findBridge(at: event.locationInWindow, in: win, topHitView: hitView) {
            let localPt = bridge.convert(event.locationInWindow, from: nil)
            if bridge.isPointInExcludedControlZone(localPt) {
                return false
            }

            activeBridge = bridge
            activeAxis = bridge.scrollAxis
            activeScrollView = scrollView
            mode = .pendingCard
            isHoldLifted = false
            startScreenPoint = NSEvent.mouseLocation

            let timer = Timer(timeInterval: Self.holdLiftDuration, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.mode == .pendingCard, let b = self.activeBridge else { return }
                    let nowPt = NSEvent.mouseLocation
                    guard hypot(nowPt.x - self.startScreenPoint.x, nowPt.y - self.startScreenPoint.y) < Self.dragThresholdPoints else {
                        return
                    }
                    self.isHoldLifted = true
                    HapticDetentEngine.dragLift()
                    b.liftState.isHoldLifted = true
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            holdTimer = timer
            return false
        }

        // 2. Otherwise, check if the click landed on empty space / gaps / headers inside a clip list ScrollView
        if let (scrollView, axis) = findRegisteredScrollView(at: event.locationInWindow, in: win, topHitView: hitView),
           canEnclosingScrollViewScroll(scrollView, axis: axis) {
            activeBridge = nil
            activeAxis = axis
            activeScrollView = scrollView
            mode = .pendingEmptySpace
            isHoldLifted = false
            startScreenPoint = NSEvent.mouseLocation
            return false
        }

        return false
    }

    private func handleMouseDragged(_ event: NSEvent) -> Bool {
        guard mode != .idle else { return false }
        guard (NSEvent.pressedMouseButtons & 1) != 0 else {
            resetAllState()
            return false
        }

        let nowPoint = NSEvent.mouseLocation
        let totalDX = nowPoint.x - startScreenPoint.x
        let totalDY = nowPoint.y - startScreenPoint.y
        let dist = hypot(totalDX, totalDY)

        if mode == .scrolling {
            physics.updateDrag(screenPoint: nowPoint)
            return true
        }

        guard dist >= Self.dragThresholdPoints else {
            return false
        }

        if mode == .pendingEmptySpace {
            guard let sv = activeScrollView else {
                cancelPendingState()
                return false
            }
            mode = .scrolling
            physics.beginDrag(scrollView: sv, axis: activeAxis, screenPoint: nowPoint)
            setClosedHandCursor(true)
            return true
        }

        guard mode == .pendingCard, let bridge = activeBridge else {
            cancelPendingState()
            return false
        }

        let canScroll = canEnclosingScrollViewScroll(activeScrollView, axis: activeAxis)
        let isPerpendicular: Bool
        switch activeAxis {
        case .horizontal:
            isPerpendicular = abs(totalDY) > abs(totalDX) * Self.perpendicularBias
        case .vertical:
            isPerpendicular = abs(totalDX) > abs(totalDY) * Self.perpendicularBias
        case .both:
            isPerpendicular = false
        }

        if isHoldLifted || !canScroll || isPerpendicular {
            let alreadyFiredHaptic = isHoldLifted
            cancelPendingState()
            setClosedHandCursor(false)
            if !alreadyFiredHaptic {
                HapticDetentEngine.dragLift()
            }
            bridge.startNativeDrag(with: event)
            return true
        }

        // Enter smooth Trackpad-physics grab-to-scroll panning directly over the card
        holdTimer?.invalidate()
        holdTimer = nil
        bridge.liftState.isHoldLifted = false
        guard let sv = activeScrollView else {
            cancelPendingState()
            return false
        }
        mode = .scrolling
        physics.beginDrag(scrollView: sv, axis: activeAxis, screenPoint: nowPoint)
        setClosedHandCursor(true)
        return true
    }

    private func handleMouseUp(_ event: NSEvent) -> Bool {
        let wasScrolling = (mode == .scrolling)
        let wasHoldLifted = isHoldLifted

        cancelPendingState()
        setClosedHandCursor(false)

        if wasScrolling {
            physics.endDrag()
            // Swallow mouseUp so releasing a grab-scroll never accidentally triggers tap/singleClickToCopy
            return true
        }

        if wasHoldLifted {
            // User held 240ms to lift the card, then changed their mind and released without dragging:
            // swallow mouseUp so it doesn't accidentally fire .onTapGesture (copy/paste/select).
            return true
        }

        return false
    }

    private func cancelPendingState() {
        holdTimer?.invalidate()
        holdTimer = nil
        activeBridge?.liftState.isHoldLifted = false
        activeBridge = nil
        activeScrollView = nil
        isHoldLifted = false
        mode = .idle
    }

    private func isView(_ candidate: NSView, descendantOf ancestor: NSView) -> Bool {
        var cursor: NSView? = candidate
        while let current = cursor {
            if current === ancestor {
                return true
            }
            cursor = current.superview
        }
        return false
    }

    private func findBridge(
        at windowPoint: NSPoint,
        in window: NSWindow,
        topHitView: NSView
    ) -> (CardDragBridgeNSView, NSScrollView)? {
        bridges.removeAll { $0.view == nil }
        for entry in bridges.reversed() {
            guard let view = entry.view,
                  view.window === window,
                  !view.isHiddenOrHasHiddenAncestor,
                  let scrollView = view.enclosingScrollView() else {
                continue
            }

            // Must be strictly inside the ScrollView's visible viewport (protects against .scrollClipDisabled())
            let pointInScroll = scrollView.convert(windowPoint, from: nil)
            guard scrollView.bounds.contains(pointInScroll) else {
                continue
            }

            // Must NOT be covered by a floating overlay (Toast, Lightbox, Action Bar, Inspector, etc.)
            guard isView(topHitView, descendantOf: scrollView) else {
                continue
            }

            let localPt = view.convert(windowPoint, from: nil)
            if view.bounds.contains(localPt) {
                return (view, scrollView)
            }
        }
        return nil
    }

    private func findRegisteredScrollView(
        at windowPoint: NSPoint,
        in window: NSWindow,
        topHitView: NSView
    ) -> (NSScrollView, ScrollPanAxis)? {
        bridges.removeAll { $0.view == nil }
        var seen: [ObjectIdentifier] = []
        for entry in bridges.reversed() {
            guard let view = entry.view,
                  view.window === window,
                  !view.isHiddenOrHasHiddenAncestor,
                  let scrollView = view.enclosingScrollView() else {
                continue
            }
            let svID = ObjectIdentifier(scrollView)
            if seen.contains(svID) { continue }
            seen.append(svID)

            let pointInScroll = scrollView.convert(windowPoint, from: nil)
            guard scrollView.bounds.contains(pointInScroll),
                  isView(topHitView, descendantOf: scrollView) else {
                continue
            }
            return (scrollView, view.scrollAxis)
        }
        return nil
    }

    private func canEnclosingScrollViewScroll(_ scrollView: NSScrollView?, axis: ScrollPanAxis) -> Bool {
        guard let sv = scrollView, let docView = sv.documentView else { return false }
        let clipView = sv.contentView
        switch axis {
        case .horizontal:
            return (docView.bounds.width - clipView.bounds.width) > 1.0
        case .vertical:
            return (docView.bounds.height - clipView.bounds.height) > 1.0
        case .both:
            return (docView.bounds.width - clipView.bounds.width) > 1.0
                || (docView.bounds.height - clipView.bounds.height) > 1.0
        }
    }


}

/// Zero-hit-test AppKit bridge embedded in each `ClipCardView` to anchor native `NSDraggingSession`s
/// and translucent Liquid-Glass Card-to-Pill drag previews.
struct CardDragSourceBridge: NSViewRepresentable {
    let scrollAxis: ScrollPanAxis
    let liftState: CardLiftVisualState
    let hasBottomRightButtons: Bool
    var hasTrailingRowButtons: Bool = false
    let hasLeadingCheckbox: Bool
    let tokenMetadata: CardDragTokenMetadata
    let dragCountProvider: () -> Int
    let onDragStart: () -> Void
    let tearOffEnabled: Bool
    let onTearOffAtPoint: ((NSPoint) -> Void)?
    let pasteboardItemsProvider: () -> [NSPasteboardItem]

    func makeNSView(context: Context) -> CardDragBridgeNSView {
        CardDragBridgeNSView(
            scrollAxis: scrollAxis,
            liftState: liftState,
            hasBottomRightButtons: hasBottomRightButtons,
            hasTrailingRowButtons: hasTrailingRowButtons,
            hasLeadingCheckbox: hasLeadingCheckbox,
            tokenMetadata: tokenMetadata,
            dragCountProvider: dragCountProvider,
            onDragStart: onDragStart,
            tearOffEnabled: tearOffEnabled,
            onTearOffAtPoint: onTearOffAtPoint,
            pasteboardItemsProvider: pasteboardItemsProvider
        )
    }

    func updateNSView(_ nsView: CardDragBridgeNSView, context: Context) {
        nsView.scrollAxis = scrollAxis
        nsView.liftState = liftState
        nsView.hasBottomRightButtons = hasBottomRightButtons
        nsView.hasTrailingRowButtons = hasTrailingRowButtons
        nsView.hasLeadingCheckbox = hasLeadingCheckbox
        nsView.tokenMetadata = tokenMetadata
        nsView.dragCountProvider = dragCountProvider
        nsView.onDragStart = onDragStart
        nsView.tearOffEnabled = tearOffEnabled
        nsView.onTearOffAtPoint = onTearOffAtPoint
        nsView.pasteboardItemsProvider = pasteboardItemsProvider
    }
}

final class CardDragBridgeNSView: NSView, NSDraggingSource {
    var scrollAxis: ScrollPanAxis
    var liftState: CardLiftVisualState
    var hasBottomRightButtons: Bool
    var hasTrailingRowButtons: Bool
    var hasLeadingCheckbox: Bool
    var tokenMetadata: CardDragTokenMetadata
    var dragCountProvider: () -> Int
    var onDragStart: () -> Void
    var tearOffEnabled: Bool
    var onTearOffAtPoint: ((NSPoint) -> Void)?
    var pasteboardItemsProvider: () -> [NSPasteboardItem]
    private var dragStartWindowFrame: NSRect?

    init(
        scrollAxis: ScrollPanAxis,
        liftState: CardLiftVisualState,
        hasBottomRightButtons: Bool,
        hasTrailingRowButtons: Bool,
        hasLeadingCheckbox: Bool,
        tokenMetadata: CardDragTokenMetadata,
        dragCountProvider: @escaping () -> Int,
        onDragStart: @escaping () -> Void,
        tearOffEnabled: Bool,
        onTearOffAtPoint: ((NSPoint) -> Void)?,
        pasteboardItemsProvider: @escaping () -> [NSPasteboardItem]
    ) {
        self.scrollAxis = scrollAxis
        self.liftState = liftState
        self.hasBottomRightButtons = hasBottomRightButtons
        self.hasTrailingRowButtons = hasTrailingRowButtons
        self.hasLeadingCheckbox = hasLeadingCheckbox
        self.tokenMetadata = tokenMetadata
        self.dragCountProvider = dragCountProvider
        self.onDragStart = onDragStart
        self.tearOffEnabled = tearOffEnabled
        self.onTearOffAtPoint = onTearOffAtPoint
        self.pasteboardItemsProvider = pasteboardItemsProvider
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    /// Never intercept SwiftUI hits so buttons, `.onTapGesture`, and `.contextMenu` stay 100% native.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            CardDragScrollRouter.shared.register(self)
        } else {
            CardDragScrollRouter.shared.unregister(self)
        }
    }

    func isPointInExcludedControlZone(_ localPoint: NSPoint) -> Bool {
        // Horizontal grid card bottom-right action pills (Copy / Paste / Plain / Lens / Restore / Trash)
        if hasBottomRightButtons {
            let isNearBottom = isFlipped ? (localPoint.y >= bounds.height - 42) : (localPoint.y <= 42)
            if isNearBottom && localPoint.x >= max(0, bounds.width - 160) {
                return true
            }
        }
        // Spotlight list row trailing hover action pills (Paste / Plain / Lens / Restore / Trash)
        if hasTrailingRowButtons && localPoint.x >= max(0, bounds.width - 144) {
            return true
        }
        // Leading multi-select checkbox column
        if hasLeadingCheckbox && localPoint.x <= 34 {
            return true
        }
        return false
    }

    func enclosingScrollView() -> NSScrollView? {
        var cursor: NSView? = superview
        while let current = cursor {
            if let sv = current as? NSScrollView {
                return sv
            }
            cursor = current.superview
        }
        return nil
    }

    func startNativeDrag(with event: NSEvent) {
        let pbItems = pasteboardItemsProvider()
        guard !pbItems.isEmpty else {
            liftState.isHoldLifted = false
            return
        }

        liftState.isHoldLifted = false
        liftState.isDragging = true
        onDragStart()

        let count = max(1, dragCountProvider())
        let tokenImage = DragMorphTokenRenderer.renderToken(metadata: tokenMetadata, count: count)
        let localPt = convert(event.locationInWindow, from: nil)
        let tokenFrame = NSRect(
            x: localPt.x - tokenImage.size.width / 2,
            y: localPt.y - tokenImage.size.height / 2,
            width: tokenImage.size.width,
            height: tokenImage.size.height
        )

        var draggingItems: [NSDraggingItem] = []
        for (idx, pbItem) in pbItems.enumerated() {
            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            if idx == 0 {
                dragItem.setDraggingFrame(tokenFrame, contents: tokenImage)
            } else {
                dragItem.setDraggingFrame(tokenFrame, contents: nil)
            }
            draggingItems.append(dragItem)
        }

        dragStartWindowFrame = window?.frame
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        session.draggingFormation = .none
        session.animatesToStartingPositionsOnCancelOrFail = !(tearOffEnabled && count <= 1)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        liftState.isDragging = false
        liftState.isHoldLifted = false
        let startFrame = dragStartWindowFrame
        dragStartWindowFrame = nil
        if let onTearOffAtPoint {
            let wasCancelledByEscape = CGEventSource.keyState(.combinedSessionState, key: 0x35)
            let outsideStage = startFrame.map { !$0.insetBy(dx: -12, dy: -12).contains(screenPoint) } ?? true
            if GlobalInputArbiter.shouldAllowTearOffToAir(
                operationIsEmpty: operation == [],
                tearOffEnabled: tearOffEnabled,
                dragCount: dragCountProvider(),
                outsideStage: outsideStage,
                escapeKeyPressed: wasCancelledByEscape,
                internalDropHandled: false,
                usedShakeWheel: false
            ) {
                onTearOffAtPoint(screenPoint)
            }
        }
    }
}

/// Renders a refined, slightly translucent Liquid-Glass Card-to-Pill floating token at 2x Retina scale.
private enum DragMorphTokenRenderer {
    static func renderToken(metadata: CardDragTokenMetadata, count: Int) -> NSImage {
        let isStack = count > 1
        let width: CGFloat = isStack ? 236 : 228
        let height: CGFloat = isStack ? 56 : 52
        let size = NSSize(width: width, height: height)

        return NSImage(size: size, flipped: false) { bounds in
            let insetX: CGFloat = 6
            let insetY: CGFloat = 6
            let cardRect = NSRect(
                x: insetX,
                y: insetY + (isStack ? 3 : 0),
                width: bounds.width - insetX * 2 - (isStack ? 4 : 0),
                height: bounds.height - insetY * 2 - (isStack ? 3 : 0)
            )
            let radius: CGFloat = cardRect.height / 2

            // Stacked ghost card behind primary token for multi-select drags
            if isStack {
                let backRect = cardRect.offsetBy(dx: 4, dy: -3).insetBy(dx: 4, dy: 1)
                let backPath = NSBezierPath(roundedRect: backRect, xRadius: backRect.height / 2, yRadius: backRect.height / 2)
                let backFill = metadata.isDark
                    ? NSColor(white: 0.16, alpha: 0.62)
                    : NSColor(white: 0.96, alpha: 0.68)
                backFill.setFill()
                backPath.fill()
                metadata.accentNSColor.withAlphaComponent(0.32).setStroke()
                backPath.lineWidth = 0.8
                backPath.stroke()
            }

            // Soft elevation shadow
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(metadata.isDark ? 0.36 : 0.18)
            shadow.shadowBlurRadius = 8
            shadow.shadowOffset = NSSize(width: 0, height: -2.5)
            shadow.set()

            let pillPath = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)
            let fillColor = metadata.isDark
                ? NSColor(white: 0.14, alpha: 0.82)
                : NSColor(white: 0.98, alpha: 0.86)
            fillColor.setFill()
            pillPath.fill()
            NSGraphicsContext.restoreGraphicsState()

            // Subtle accent wash + crisp rim
            metadata.accentNSColor.withAlphaComponent(metadata.isDark ? 0.12 : 0.08).setFill()
            pillPath.fill()

            metadata.accentNSColor.withAlphaComponent(0.55).setStroke()
            pillPath.lineWidth = 1.0
            pillPath.stroke()

            // Inner specular top highlight
            let innerPath = NSBezierPath(roundedRect: cardRect.insetBy(dx: 1, dy: 1), xRadius: max(1, radius - 1), yRadius: max(1, radius - 1))
            NSColor.white.withAlphaComponent(metadata.isDark ? 0.14 : 0.45).setStroke()
            innerPath.lineWidth = 0.6
            innerPath.stroke()

            // Leading 26x26 visual badge (thumbnail / swatch / source app icon / SF symbol)
            let badgeSize: CGFloat = 26
            let badgeRect = NSRect(
                x: cardRect.minX + 7,
                y: cardRect.midY - badgeSize / 2,
                width: badgeSize,
                height: badgeSize
            )
            let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 8, yRadius: 8)
            if let thumb = metadata.thumbnail, !metadata.isSecret && !isStack {
                NSGraphicsContext.saveGraphicsState()
                badgePath.addClip()
                thumb.draw(in: badgeRect, from: .zero, operation: .sourceOver, fraction: 0.96)
                NSGraphicsContext.restoreGraphicsState()
            } else if let swatch = metadata.swatchNSColor, !metadata.isSecret && !isStack {
                swatch.setFill()
                badgePath.fill()
                NSColor.white.withAlphaComponent(0.4).setStroke()
                badgePath.lineWidth = 0.8
                badgePath.stroke()
            } else if let appIcon = metadata.sourceAppIcon, !metadata.isSecret && !isStack {
                appIcon.draw(in: badgeRect, from: .zero, operation: .sourceOver, fraction: 0.95)
            } else {
                metadata.accentNSColor.withAlphaComponent(0.20).setFill()
                badgePath.fill()
                let symName = isStack ? "rectangle.stack.fill" : (metadata.isSecret ? "lock.shield.fill" : metadata.symbolName)
                if let sym = NSImage(systemSymbolName: symName, accessibilityDescription: nil) {
                    let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
                        .applying(.init(paletteColors: [metadata.accentNSColor]))
                    let rendered = sym.withSymbolConfiguration(cfg) ?? sym
                    let symRect = badgeRect.insetBy(dx: 5, dy: 5)
                    rendered.draw(in: symRect)
                }
            }

            // Trailing count pill for multi-select drags
            var trailingReserved: CGFloat = 10
            if isStack {
                let countStr = "\(count)" as NSString
                let countAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold),
                    .foregroundColor: NSColor.white
                ]
                let countSize = countStr.size(withAttributes: countAttrs)
                let pillW = max(20, countSize.width + 10)
                let pillH: CGFloat = 18
                let countRect = NSRect(
                    x: cardRect.maxX - pillW - 9,
                    y: cardRect.midY - pillH / 2,
                    width: pillW,
                    height: pillH
                )
                let countPath = NSBezierPath(roundedRect: countRect, xRadius: pillH / 2, yRadius: pillH / 2)
                metadata.accentNSColor.setFill()
                countPath.fill()
                countStr.draw(
                    in: NSRect(
                        x: countRect.midX - countSize.width / 2,
                        y: countRect.midY - countSize.height / 2 + 0.5,
                        width: countSize.width,
                        height: countSize.height
                    ),
                    withAttributes: countAttrs
                )
                trailingReserved = pillW + 16
            }

            // Title & compact subtitle
            let textX = badgeRect.maxX + 8
            let textW = max(40, cardRect.maxX - trailingReserved - textX)
            let primaryTitle = isStack ? "\(count) clips" : (metadata.isSecret ? "Protected Secret" : metadata.title)
            let subTitle = isStack ? "Dragging selection" : metadata.subtitle

            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: metadata.isDark ? NSColor.white.withAlphaComponent(0.95) : NSColor.black.withAlphaComponent(0.88),
                .paragraphStyle: para
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9.5, weight: .medium),
                .foregroundColor: metadata.isDark ? NSColor.white.withAlphaComponent(0.58) : NSColor.black.withAlphaComponent(0.52),
                .paragraphStyle: para
            ]

            let titleRect = NSRect(x: textX, y: cardRect.midY - 1, width: textW, height: 15)
            (primaryTitle as NSString).draw(in: titleRect, withAttributes: titleAttrs)

            let subRect = NSRect(x: textX, y: cardRect.midY - 14, width: textW, height: 13)
            (subTitle as NSString).draw(in: subRect, withAttributes: subAttrs)

            return true
        }
    }
}
