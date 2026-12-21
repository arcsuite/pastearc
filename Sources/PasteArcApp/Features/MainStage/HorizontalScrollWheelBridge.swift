import AppKit
import QuartzCore
import SwiftUI
import PlatformServices

enum ScrollPanAxis {
    case horizontal
    case vertical
    case both
}

/// Native macOS Trackpad-equivalent 120Hz scroll physics engine shared across BOTH
/// `CardDragScrollRouter` (all 3 clipboard stage views) and `ScrollViewPanBridge` (all secondary views):
/// - 75ms windowed velocity tracker (eliminates flick spikes and accidental drift after a pause)
/// - Apple-calibrated asymptotic rubber-band resistance past start (`0`) and end (`maxX`/`maxY`)
/// - True elastic overscroll via `NSClipView.setBoundsOrigin(_:)` + `reflectScrolledClipView(_:)`
/// - Authentic macOS exponential deceleration (`0.9978^ms`) + critically-damped spring bounce-back (`k = 210`)
/// - Wall-clock `CACurrentMediaTime()` frame delta integration for silky ProMotion 120Hz motion
@MainActor
final class TrackpadScrollPhysicsEngine {
    private struct PointerSample {
        let point: NSPoint
        let time: TimeInterval
    }

    private var samples: [PointerSample] = []
    private var lastDragPoint: NSPoint = .zero
    private var animationTimer: Timer?
    private var lastFrameTime: TimeInterval = 0

    private weak var activeScrollView: NSScrollView?
    private var activeAxis: ScrollPanAxis = .horizontal
    private var velocity: CGPoint = .zero

    // Smooth glide target for discrete (notched) mouse wheel clicks
    private var wheelGlideTargetX: CGFloat?
    private weak var wheelGlideScrollView: NSScrollView?

    private static let sampleWindowSeconds: TimeInterval = 0.075
    private static let pauseCutoffSeconds: TimeInterval = 0.065
    private static let maxLaunchSpeed: CGFloat = 3400.0
    private static let springStiffness: CGFloat = 210.0
    private static let springDamping: CGFloat = 2.0 * sqrt(210.0) // Critically damped (~28.98)

    func stopAllAnimations() {
        animationTimer?.invalidate()
        animationTimer = nil
        wheelGlideTargetX = nil
        wheelGlideScrollView = nil
        velocity = .zero
    }

    func beginDrag(scrollView: NSScrollView, axis: ScrollPanAxis, screenPoint: NSPoint) {
        stopAllAnimations()
        activeScrollView = scrollView
        activeAxis = axis
        lastDragPoint = screenPoint
        let now = CACurrentMediaTime()
        samples = [PointerSample(point: screenPoint, time: now)]
        if scrollView.hasHorizontalScroller || scrollView.hasVerticalScroller {
            scrollView.flashScrollers()
        }
    }

    func updateDrag(screenPoint: NSPoint) {
        guard let scrollView = activeScrollView, let docView = scrollView.documentView else { return }
        let now = CACurrentMediaTime()
        let stepDX = screenPoint.x - lastDragPoint.x
        let stepDY = screenPoint.y - lastDragPoint.y
        lastDragPoint = screenPoint

        samples.append(PointerSample(point: screenPoint, time: now))
        let cutoff = now - Self.sampleWindowSeconds
        while samples.count > 2, samples[0].time < cutoff {
            samples.removeFirst()
        }

        let clipView = scrollView.contentView
        let allowElastic = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var origin = clipView.bounds.origin

        if activeAxis == .horizontal || activeAxis == .both {
            let viewportW = max(clipView.bounds.width, 160)
            let maxX = max(0, docView.bounds.width - clipView.bounds.width)
            let rawDelta = -stepDX
            origin.x = applyIncrementalDrag(
                current: origin.x,
                delta: rawDelta,
                maxBound: maxX,
                viewportDim: viewportW,
                allowElastic: allowElastic
            )
        }

        if activeAxis == .vertical || activeAxis == .both {
            let viewportH = max(clipView.bounds.height, 160)
            let maxY = max(0, docView.bounds.height - clipView.bounds.height)
            let rawDelta = docView.isFlipped ? stepDY : -stepDY
            origin.y = applyIncrementalDrag(
                current: origin.y,
                delta: rawDelta,
                maxBound: maxY,
                viewportDim: viewportH,
                allowElastic: allowElastic
            )
        }

        clipView.setBoundsOrigin(origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    func endDrag() {
        guard let scrollView = activeScrollView, let docView = scrollView.documentView else {
            samples.removeAll()
            return
        }

        let screenVel = computeWindowedVelocity()
        samples.removeAll()

        let vx: CGFloat = (activeAxis == .horizontal || activeAxis == .both) ? -screenVel.x : 0
        let vy: CGFloat = (activeAxis == .vertical || activeAxis == .both)
            ? (docView.isFlipped ? screenVel.y : -screenVel.y)
            : 0

        velocity = CGPoint(
            x: min(max(vx, -Self.maxLaunchSpeed), Self.maxLaunchSpeed),
            y: min(max(vy, -Self.maxLaunchSpeed), Self.maxLaunchSpeed)
        )

        let clipView = scrollView.contentView
        let maxX = max(0, docView.bounds.width - clipView.bounds.width)
        let maxY = max(0, docView.bounds.height - clipView.bounds.height)
        let origin = clipView.bounds.origin
        let isOverscrolledX = (activeAxis == .horizontal || activeAxis == .both) && (origin.x < -0.25 || origin.x > maxX + 0.25)
        let isOverscrolledY = (activeAxis == .vertical || activeAxis == .both) && (origin.y < -0.25 || origin.y > maxY + 0.25)

        guard isOverscrolledX || isOverscrolledY || hypot(velocity.x, velocity.y) > 35 else {
            return
        }

        startPhysicsLoop(scrollView: scrollView, axis: activeAxis)
    }

    /// Smoothly glides horizontal scroll for stepped (notched) mouse wheels so it matches trackpad feel.
    func applyDiscreteWheelHorizontal(scrollView: NSScrollView, deltaX: CGFloat) {
        guard let docView = scrollView.documentView else { return }
        let clipView = scrollView.contentView
        let maxX = max(0, docView.bounds.width - clipView.bounds.width)
        guard maxX > 0.5 else { return }

        if wheelGlideScrollView !== scrollView {
            stopAllAnimations()
            wheelGlideScrollView = scrollView
            wheelGlideTargetX = clipView.bounds.origin.x
        }
        let base = wheelGlideTargetX ?? clipView.bounds.origin.x
        wheelGlideTargetX = min(max(base + deltaX, 0), maxX)
        activeScrollView = scrollView
        activeAxis = .horizontal

        if animationTimer == nil {
            lastFrameTime = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] t in
                let keepRunning = MainActor.assumeIsolated { () -> Bool in
                    guard let self else { return false }
                    return self.stepWheelGlide()
                }
                if !keepRunning {
                    t.invalidate()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            animationTimer = timer
        }
    }

    private func stepWheelGlide() -> Bool {
        guard let scrollView = wheelGlideScrollView,
              let targetX = wheelGlideTargetX,
              let docView = scrollView.documentView else {
            stopAllAnimations()
            return false
        }
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(max(now - lastFrameTime, 1.0 / 240.0), 1.0 / 30.0))
        lastFrameTime = now

        let clipView = scrollView.contentView
        let maxX = max(0, docView.bounds.width - clipView.bounds.width)
        let clampedTarget = min(max(targetX, 0), maxX)
        let current = clipView.bounds.origin
        let diff = clampedTarget - current.x

        if abs(diff) < 0.35 {
            clipView.setBoundsOrigin(NSPoint(x: clampedTarget, y: current.y))
            scrollView.reflectScrolledClipView(clipView)
            stopAllAnimations()
            return false
        }

        let alpha = 1.0 - exp(-15.0 * dt)
        let nextX = current.x + diff * alpha
        clipView.setBoundsOrigin(NSPoint(x: nextX, y: current.y))
        scrollView.reflectScrolledClipView(clipView)
        return true
    }

    private func applyIncrementalDrag(
        current: CGFloat,
        delta: CGFloat,
        maxBound: CGFloat,
        viewportDim: CGFloat,
        allowElastic: Bool
    ) -> CGFloat {
        let next = current + delta
        if !allowElastic {
            return min(max(next, 0), maxBound)
        }
        if next >= 0 && next <= maxBound {
            return next
        }
        // Overscrolled past start (< 0) or end (> maxBound)
        let isPullingFurtherOut = (next < 0 && delta < 0) || (next > maxBound && delta > 0)
        if !isPullingFurtherOut {
            // Pulling back toward the valid range tracks cleanly 1:1
            return next
        }
        let overscroll = next < 0 ? -current : max(0, current - maxBound)
        // Apple-style asymptotic rubber-band resistance: stiffens progressively the further you pull
        let factor = 0.55 / pow(1.0 + max(0, overscroll) / max(viewportDim * 0.45, 90), 1.35)
        let maxElasticStretch = min(viewportDim * 0.32, 140)
        let resisted = current + delta * factor
        return min(max(resisted, -maxElasticStretch), maxBound + maxElasticStretch)
    }

    private func computeWindowedVelocity() -> CGPoint {
        guard samples.count >= 2, let last = samples.last else { return .zero }
        let now = CACurrentMediaTime()
        if now - last.time > Self.pauseCutoffSeconds {
            return .zero
        }
        guard let first = samples.first else { return .zero }
        let dt = last.time - first.time
        guard dt > 0.004 else { return .zero }
        return CGPoint(
            x: (last.point.x - first.point.x) / CGFloat(dt),
            y: (last.point.y - first.point.y) / CGFloat(dt)
        )
    }

    private func startPhysicsLoop(scrollView: NSScrollView, axis: ScrollPanAxis) {
        animationTimer?.invalidate()
        animationTimer = nil
        wheelGlideTargetX = nil
        wheelGlideScrollView = nil
        activeScrollView = scrollView
        activeAxis = axis
        lastFrameTime = CACurrentMediaTime()

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] t in
            let keepRunning = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                return self.stepPhysicsFrame()
            }
            if !keepRunning {
                t.invalidate()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func stepPhysicsFrame() -> Bool {
        guard let scrollView = activeScrollView,
              let docView = scrollView.documentView else {
            stopAllAnimations()
            return false
        }

        let now = CACurrentMediaTime()
        let dt = CGFloat(min(max(now - lastFrameTime, 1.0 / 240.0), 1.0 / 30.0))
        lastFrameTime = now

        let clipView = scrollView.contentView
        let allowElastic = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let maxX = max(0, docView.bounds.width - clipView.bounds.width)
        let maxY = max(0, docView.bounds.height - clipView.bounds.height)

        var origin = clipView.bounds.origin
        var activeX = false
        var activeY = false

        if activeAxis == .horizontal || activeAxis == .both {
            (origin.x, velocity.x, activeX) = integrateAxis(
                pos: origin.x,
                vel: velocity.x,
                maxBound: maxX,
                viewportDim: max(clipView.bounds.width, 160),
                dt: dt,
                allowElastic: allowElastic
            )
        }

        if activeAxis == .vertical || activeAxis == .both {
            (origin.y, velocity.y, activeY) = integrateAxis(
                pos: origin.y,
                vel: velocity.y,
                maxBound: maxY,
                viewportDim: max(clipView.bounds.height, 160),
                dt: dt,
                allowElastic: allowElastic
            )
        }

        clipView.setBoundsOrigin(origin)
        scrollView.reflectScrolledClipView(clipView)

        if !activeX && !activeY {
            stopAllAnimations()
            return false
        }
        return true
    }

    private func integrateAxis(
        pos: CGFloat,
        vel: CGFloat,
        maxBound: CGFloat,
        viewportDim: CGFloat,
        dt: CGFloat,
        allowElastic: Bool
    ) -> (CGFloat, CGFloat, Bool) {
        var x = pos
        var v = vel

        let isOutLow = x < 0
        let isOutHigh = x > maxBound

        if !isOutLow && !isOutHigh {
            // Native macOS Trackpad deceleration: 0.9978^ms
            let decay = pow(0.9978, dt * 1000.0)
            v *= decay
            x += v * dt

            if !allowElastic {
                if x < 0 { x = 0; v = 0 }
                if x > maxBound { x = maxBound; v = 0 }
                return (x, v, abs(v) > 10.0)
            }

            // Entering overscroll with momentum: soften impact naturally like NSScrollView
            if x < 0 || x > maxBound {
                v *= 0.55
            }
            return (x, v, abs(v) > 10.0 || x < 0 || x > maxBound)
        }

        // Overscrolled: apply elastic braking if still moving outward + critically-damped spring back to edge
        let boundary: CGFloat = isOutLow ? 0 : maxBound
        let displacement = x - boundary
        let movingOutward = (displacement < 0 && v < 0) || (displacement > 0 && v > 0)
        if movingOutward {
            v *= pow(0.978, dt * 1000.0)
        }

        let accel = -Self.springStiffness * displacement - Self.springDamping * v
        v += accel * dt
        x += v * dt

        let maxStretch = min(viewportDim * 0.30, 130)
        if x < -maxStretch { x = -maxStretch; v = max(0, v) }
        if x > maxBound + maxStretch { x = maxBound + maxStretch; v = min(0, v) }

        if abs(x - boundary) < 0.35 && abs(v) < 8.0 {
            return (boundary, 0, false)
        }
        return (x, v, true)
    }
}

/// Backward-compatible alias for horizontal scroll containers:
/// converts vertical mouse-wheel scrolls to horizontal AND optionally supports grab-to-scroll mouse panning.
struct HorizontalScrollWheelBridge: View {
    var enableMousePan: Bool = true
    var showScrollbar: Bool = false
    var translateVerticalTrackpadToHorizontal: Bool = true

    var body: some View {
        ScrollViewPanBridge(
            axis: .horizontal,
            enableMousePan: enableMousePan,
            showScrollbar: showScrollbar,
            translateVerticalTrackpadToHorizontal: translateVerticalTrackpadToHorizontal
        )
    }
}

/// Zero-idle-CPU AppKit scroll bridge supporting:
/// 1) Smooth vertical mouse-wheel -> horizontal scroll translation (when `axis == .horizontal`),
///    including 120Hz smooth glide for discrete notched scroll wheels.
/// 2) Trackpad-physics grab-to-scroll mouse click-and-drag panning with rubber-band elasticity
///    on empty space/gaps inside non-card `ScrollView`s.
/// 3) Optional slim, non-aggressive native `.overlay` auto-fading scrollbars (`showScrollbar`).
struct ScrollViewPanBridge: NSViewRepresentable {
    let axis: ScrollPanAxis
    var enableMousePan: Bool = true
    var showScrollbar: Bool = false
    var translateVerticalTrackpadToHorizontal: Bool = true

    func makeNSView(context: Context) -> BridgeNSView {
        BridgeNSView(
            axis: axis,
            enableMousePan: enableMousePan,
            showScrollbar: showScrollbar,
            translateVerticalTrackpadToHorizontal: translateVerticalTrackpadToHorizontal
        )
    }

    func updateNSView(_ nsView: BridgeNSView, context: Context) {
        nsView.axis = axis
        nsView.enableMousePan = enableMousePan
        nsView.translateVerticalTrackpadToHorizontal = translateVerticalTrackpadToHorizontal
        if nsView.showScrollbar != showScrollbar {
            nsView.showScrollbar = showScrollbar
            nsView.applyScrollbarStyle(flashIfEnabled: true)
        } else {
            nsView.applyScrollbarStyle(flashIfEnabled: false)
        }
    }

    final class BridgeNSView: NSView {
        var axis: ScrollPanAxis
        var enableMousePan: Bool
        var showScrollbar: Bool
        var translateVerticalTrackpadToHorizontal: Bool
        private var scrollMonitor: ScopedEventMonitor?
        private var isPanning: Bool = false
        private var isCursorPushed: Bool = false
        private let physics = TrackpadScrollPhysicsEngine()

        init(axis: ScrollPanAxis, enableMousePan: Bool, showScrollbar: Bool, translateVerticalTrackpadToHorizontal: Bool = true) {
            self.axis = axis
            self.enableMousePan = enableMousePan
            self.showScrollbar = showScrollbar
            self.translateVerticalTrackpadToHorizontal = translateVerticalTrackpadToHorizontal
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var mouseDownCanMoveWindow: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            enableMousePan ? super.hitTest(point) : nil
        }

        func applyScrollbarStyle(flashIfEnabled: Bool) {
            guard let scrollView = enclosingScrollView() else { return }
            scrollView.scrollerStyle = .overlay
            scrollView.autohidesScrollers = true
            let wantH = showScrollbar && (axis == .horizontal || axis == .both)
            let wantV = showScrollbar && (axis == .vertical || axis == .both)
            if scrollView.hasHorizontalScroller != wantH {
                scrollView.hasHorizontalScroller = wantH
            }
            if scrollView.hasVerticalScroller != wantV {
                scrollView.hasVerticalScroller = wantV
            }
            if showScrollbar {
                scrollView.horizontalScroller?.controlSize = .small
                scrollView.verticalScroller?.controlSize = .small
                if flashIfEnabled {
                    scrollView.flashScrollers()
                }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            physics.stopAllAnimations()
            resetPanState()
            guard window != nil else { return }
            applyScrollbarStyle(flashIfEnabled: false)

            if axis == .horizontal {
                scrollMonitor = ScopedEventMonitor.local(matching: .scrollWheel) { [weak self] event in
                    let handled: Bool = {
                        guard let self,
                              let win = self.window,
                              event.window === win,
                              let scrollView = self.enclosingScrollView() else {
                            return false
                        }

                        let pointInScroll = scrollView.convert(event.locationInWindow, from: nil)
                        guard scrollView.bounds.contains(pointInScroll) else {
                            return false
                        }

                        CardDragScrollRouter.shared.stopMomentum()
                        if self.isPanning {
                            self.resetPanState()
                            self.physics.stopAllAnimations()
                        }

                        let dy = event.scrollingDeltaY
                        let dx = event.scrollingDeltaX

                        // Any trackpad gesture immediately cancels residual discrete mouse-wheel glide.
                        if event.hasPreciseScrollingDeltas {
                            self.physics.stopAllAnimations()
                        }

                        // Let native horizontal gestures (two-finger swipe left/right or Shift+Wheel) pass through untouched
                        guard abs(dy) > abs(dx), abs(dy) > 0.01 else {
                            self.physics.stopAllAnimations()
                            return false
                        }

                        guard let docView = scrollView.documentView else {
                            return false
                        }
                        let clipView = scrollView.contentView
                        let maxScrollX = max(0, docView.bounds.width - clipView.bounds.width)
                        guard maxScrollX > 0.5 else {
                            return false
                        }

                        if event.hasPreciseScrollingDeltas {
                            guard self.translateVerticalTrackpadToHorizontal else {
                                // Horizontal Cards view: vertical trackpad swipes never scroll cards sideways;
                                // only explicit horizontal trackpad gestures (handled natively above) scroll left/right.
                                return false
                            }
                            let currentOrigin = clipView.bounds.origin
                            let nextX = min(max(currentOrigin.x - dy, 0), maxScrollX)
                            if abs(nextX - currentOrigin.x) > 0.01 {
                                clipView.setBoundsOrigin(NSPoint(x: nextX, y: currentOrigin.y))
                                scrollView.reflectScrolledClipView(clipView)
                            }
                        } else {
                            // Stepped mouse wheel: smooth 120Hz glide matching trackpad feel
                            self.physics.applyDiscreteWheelHorizontal(scrollView: scrollView, deltaX: -dy * 36.0)
                        }
                        return true
                    }()
                    return handled ? nil : event
                }
            }
        }

        // MARK: - Trackpad-Physics Grab-to-Scroll Mouse Panning (Non-Card ScrollViews Only)

        override func mouseDown(with event: NSEvent) {
            guard enableMousePan else {
                super.mouseDown(with: event)
                return
            }
            physics.stopAllAnimations()
            guard let scrollView = enclosingScrollView(),
                  let docView = scrollView.documentView else {
                super.mouseDown(with: event)
                return
            }
            let clipView = scrollView.contentView
            let canScrollX = (axis == .horizontal || axis == .both) && (docView.bounds.width - clipView.bounds.width > 1.0)
            let canScrollY = (axis == .vertical || axis == .both) && (docView.bounds.height - clipView.bounds.height > 1.0)
            guard canScrollX || canScrollY else {
                super.mouseDown(with: event)
                return
            }

            isPanning = true
            physics.beginDrag(scrollView: scrollView, axis: axis, screenPoint: NSEvent.mouseLocation)
            if !isCursorPushed {
                NSCursor.closedHand.push()
                isCursorPushed = true
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard enableMousePan, isPanning else {
                super.mouseDragged(with: event)
                return
            }
            guard (NSEvent.pressedMouseButtons & 1) != 0 else {
                resetPanState()
                physics.endDrag()
                return
            }
            physics.updateDrag(screenPoint: NSEvent.mouseLocation)
        }

        override func mouseUp(with event: NSEvent) {
            if isPanning {
                resetPanState()
                physics.endDrag()
                return
            }
            super.mouseUp(with: event)
        }

        private func resetPanState() {
            isPanning = false
            if isCursorPushed {
                NSCursor.pop()
                isCursorPushed = false
            }
        }

        private func enclosingScrollView() -> NSScrollView? {
            var cursor: NSView? = self
            while let current = cursor {
                if let sv = current as? NSScrollView {
                    return sv
                }
                cursor = current.superview
            }
            return nil
        }

        private func removeMonitor() {
            scrollMonitor?.invalidate()
            scrollMonitor = nil
        }
    }
}
