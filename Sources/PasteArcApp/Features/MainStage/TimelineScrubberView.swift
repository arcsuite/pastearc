import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices

@MainActor
@Observable
final class TimelineHoverTracker {
    var hoveredBucket: Int?
    @ObservationIgnored private var lastFeedbackBucket: Int = -1
    @ObservationIgnored private var lastFeedbackUptime: TimeInterval = 0

    // Cached 48-bucket histogram so 120Hz hover movements never re-scan `activityDates24h` or call `Date()`.
    @ObservationIgnored private var cachedBuckets: [Int] = Array(repeating: 0, count: 48)
    @ObservationIgnored private var cachedCount: Int = -1
    @ObservationIgnored private var cachedFirst: Date?
    @ObservationIgnored private var cachedLast: Date?
    @ObservationIgnored private var cachedIs7d: Bool = false
    @ObservationIgnored private var cachedTimeSlot: Int = -1

    func resolveBuckets(dates: [Date], useSevenDayRange: Bool) -> [Int] {
        let now = Date()
        let timeSlot = Int(now.timeIntervalSinceReferenceDate / 30.0)
        if cachedCount == dates.count,
           cachedFirst == dates.first,
           cachedLast == dates.last,
           cachedIs7d == useSevenDayRange,
           cachedTimeSlot == timeSlot {
            return cachedBuckets
        }
        let bucketCount = 48
        var counts = Array(repeating: 0, count: bucketCount)
        let span: Double = useSevenDayRange ? 10_080.0 : 1_440.0
        for date in dates {
            let ageMinutes = now.timeIntervalSince(date) / 60.0
            guard ageMinutes >= 0 && ageMinutes <= span else { continue }
            let ratioFromOldest = 1.0 - (ageMinutes / span)
            let idx = min(bucketCount - 1, max(0, Int(ratioFromOldest * Double(bucketCount))))
            counts[idx] += 1
        }
        cachedBuckets = counts
        cachedCount = dates.count
        cachedFirst = dates.first
        cachedLast = dates.last
        cachedIs7d = useSevenDayRange
        cachedTimeSlot = timeSlot
        return counts
    }

    func setHoveredBucket(_ next: Int?) {
        if hoveredBucket != next {
            hoveredBucket = next
        }
    }

    func triggerGentleScrubTick(forBucket bucket: Int) {
        guard bucket != lastFeedbackBucket else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastFeedbackUptime) >= 0.085 else { return }
        lastFeedbackBucket = bucket
        lastFeedbackUptime = now
        HapticDetentEngine.scrubTick()
    }

    func resetFeedbackGate() {
        lastFeedbackBucket = -1
        lastFeedbackUptime = 0
    }
}

/// Leaf observer for hovered bucket summary so moving the cursor across the Timeline never re-renders the header or quick jumps.
private struct TimelineHoverCountLabel: View {
    let hoverTracker: TimelineHoverTracker
    let buckets: [Int]
    let totalRangeMinutes: Double
    let matchingClipCount: Int
    let fontScale: CGFloat

    private static let todayClockFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt
    }()

    private static let multiDayClockFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "EEE HH:mm"
        return fmt
    }()

    private var hoveredBucketSummary: String? {
        guard let idx = hoverTracker.hoveredBucket, idx >= 0, idx < buckets.count else { return nil }
        let count = buckets[idx]
        let ratioFromOldest = (Double(idx) + 0.5) / Double(buckets.count)
        let minsAgo = max(0, (1.0 - ratioFromOldest) * totalRangeMinutes)
        let date = Date().addingTimeInterval(-minsAgo * 60.0)
        let fmt = Calendar.current.isDateInToday(date) ? Self.todayClockFormatter : Self.multiDayClockFormatter
        let clipLabel = count == 1 ? "1 clip" : "\(count) clips"
        return "\(fmt.string(from: date)) · \(clipLabel)"
    }

    var body: some View {
        if let hoverInfo = hoveredBucketSummary {
            Text(hoverInfo)
                .font(.system(size: 10.5 * fontScale, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(ColorTokens.accent)
                .lineLimit(1)
                .fixedSize()
        } else {
            Text("\(matchingClipCount) clips")
                .font(.system(size: 10.5 * fontScale))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(ColorTokens.secondaryText)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// Leaf observer for the 48 histogram bars so hover bucket updates stay strictly scoped to the bars.
private struct TimelineHistogramBarsView: View {
    let hoverTracker: TimelineHoverTracker
    let buckets: [Int]
    let maxCount: Int
    let activeBucket: Int
    let reduceMotion: Bool

    var body: some View {
        let hoveredBucket = hoverTracker.hoveredBucket
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(Array(buckets.enumerated()), id: \.offset) { idx, count in
                let normalized = count == 0 ? 0.18 : max(0.34, CGFloat(count) / CGFloat(maxCount))
                let dist = abs(idx - activeBucket)
                let hoverDist = hoveredBucket.map { abs(idx - $0) } ?? 99
                let playheadBoost: CGFloat = (!reduceMotion && dist <= 4)
                    ? CGFloat(cos(Double(dist) * .pi / 5.0)) * 0.24
                    : 0
                let hoverBoost: CGFloat = (!reduceMotion && hoverDist <= 3)
                    ? CGFloat(cos(Double(hoverDist) * .pi / 4.0)) * 0.20
                    : 0
                let liftedHeight = min(28, 23 * (normalized + max(playheadBoost, hoverBoost)))
                let barColor: Color = dist == 0
                    ? ColorTokens.accent
                    : (hoverDist == 0
                        ? ColorTokens.accent.opacity(0.80)
                        : (dist <= 2 || hoverDist <= 1
                            ? ColorTokens.accent.opacity(0.45)
                            : (count > 0 ? Color.primary.opacity(0.42) : Color.primary.opacity(0.16))))
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(barColor)
                    .frame(maxWidth: .infinity)
                    .frame(height: liftedHeight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: activeBucket)
        .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: hoveredBucket)
    }
}

/// Sleek, zero-redundancy detached `Timeline` drawer below the main clipboard stage:
/// - Natural chronological left-to-right flow (Past on Left -> Now/Live on Right)
/// - Supports both 24h and 7d time spans via a compact header toggle
/// - Adaptive discrete-step scrolling so trackpad & mouse wheel never stall past 30m
/// - Activity histogram reflects the currently active Pinboard/Kind filter and uses `createdAt` 1:1 with SQLite.
struct TimelineScrubberView: View {
    @Binding var minutesBack: Double
    @Binding var useSevenDayRange: Bool
    let activityDates24h: [Date]
    let matchingClipCount: Int
    let isSolid: Bool
    let fontScale: CGFloat
    var isWindowVisible: Bool = true
    let onResetLive: () -> Void

    @State private var hoverTracker = TimelineHoverTracker()
    @Namespace private var jumpNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var totalRangeMinutes: Double {
        useSevenDayRange ? 10_080.0 : 1_440.0
    }

    private var quickJumps: [(label: String, minutes: Double)] {
        if useSevenDayRange {
            return [
                ("3d", 4_320),
                ("24h", 1_440),
                ("6h", 360),
                ("Live", 0)
            ]
        }
        return [
            ("6h", 360),
            ("1h", 60),
            ("15m", 15),
            ("Live", 0)
        ]
    }

    private static let todayClockFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt
    }()

    private static let multiDayClockFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "EEE HH:mm"
        return fmt
    }()

    private var targetDate: Date {
        Date().addingTimeInterval(-minutesBack * 60.0)
    }

    private var formattedTargetClock: String {
        if minutesBack <= 0 { return "Live" }
        let formatter = Calendar.current.isDateInToday(targetDate) ? Self.todayClockFormatter : Self.multiDayClockFormatter
        let mins = max(1, Int(minutesBack.rounded()))
        let relative: String
        if mins < 60 {
            relative = "\(mins)m ago"
        } else if mins < 1_440 {
            relative = (mins % 60 == 0) ? "\(mins / 60)h ago" : "\(mins / 60)h \(mins % 60)m ago"
        } else {
            let days = mins / 1_440
            let remHours = (mins % 1_440) / 60
            relative = remHours == 0 ? "\(days)d ago" : "\(days)d \(remHours)h ago"
        }
        return "\(formatter.string(from: targetDate)) · \(relative)"
    }

    private func adaptiveStep(at minutes: Double, movingOlder: Bool) -> Double {
        let ref = movingOlder ? minutes : max(0, minutes - 0.1)
        if !useSevenDayRange {
            if ref < 30 { return 1.0 }
            if ref < 360 { return 5.0 }
            return 15.0
        } else {
            if ref < 60 { return 5.0 }
            if ref < 1_440 { return 15.0 }
            return 60.0
        }
    }

    private func stepByDetents(_ detents: Int) -> Double {
        guard detents != 0 else { return minutesBack }
        var current = minutesBack
        let movingOlder = detents > 0
        let count = min(abs(detents), 12)
        for _ in 0..<count {
            let step = adaptiveStep(at: current, movingOlder: movingOlder)
            current += movingOlder ? step : -step
            current = min(max(current, 0), totalRangeMinutes)
        }
        return snapMinutes(current)
    }

    private func snapMinutes(_ raw: Double) -> Double {
        let clamped = min(max(raw, 0), totalRangeMinutes)
        if clamped <= 0.5 { return 0 }
        let step: Double
        if !useSevenDayRange {
            if clamped <= 30 {
                step = 1.0
            } else if clamped <= 360 {
                step = 5.0
            } else {
                step = 15.0
            }
        } else {
            if clamped <= 60 {
                step = 5.0
            } else if clamped <= 1_440 {
                step = 15.0
            } else {
                step = 60.0
            }
        }
        return min(totalRangeMinutes, max(0, (clamped / step).rounded() * step))
    }

    var body: some View {
        LiquidStageContainer(cornerRadius: 18, isSolid: isSolid) {
            VStack(alignment: .leading, spacing: 8) {
                let buckets = hoverTracker.resolveBuckets(dates: activityDates24h, useSevenDayRange: useSevenDayRange)

                // Header: Live Dot + Clock + Live Hover/Count + 24h/7d Range Toggle + Chronological Quick Jumps
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        LiveBeaconDot(
                            color: minutesBack == 0 ? Color(nsColor: .systemGreen) : ColorTokens.accent,
                            size: 6,
                            isPulsing: minutesBack == 0 && isWindowVisible
                        )

                        Text("Timeline")
                            .font(.system(size: 12 * fontScale, weight: .semibold))
                            .foregroundStyle(ColorTokens.primaryText)

                        Text("·  \(formattedTargetClock)")
                            .font(.system(size: 11.5 * fontScale, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(minutesBack > 0 ? ColorTokens.accent : ColorTokens.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    Spacer(minLength: 6)

                    TimelineHoverCountLabel(
                        hoverTracker: hoverTracker,
                        buckets: buckets,
                        totalRangeMinutes: totalRangeMinutes,
                        matchingClipCount: matchingClipCount,
                        fontScale: fontScale
                    )

                    // Compact segmented 24h | 7d span switcher
                    HStack(spacing: 1) {
                        ForEach([false, true], id: \.self) { is7d in
                            let active = useSevenDayRange == is7d
                            Button {
                                guard useSevenDayRange != is7d else { return }
                                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                    useSevenDayRange = is7d
                                    if !is7d && minutesBack > 1_440 {
                                        minutesBack = 1_440
                                    }
                                }
                                HapticDetentEngine.scrubTick()
                            } label: {
                                Text(is7d ? "7d" : "24h")
                                    .font(.system(size: 10 * fontScale, weight: active ? .semibold : .medium, design: .rounded))
                                    .foregroundStyle(active ? ColorTokens.primaryText : ColorTokens.secondaryText)
                                    .padding(.horizontal, 7)
                                    .frame(height: 18)
                                    .background(active ? Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10) : Color.clear)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(is7d ? "7-day timeline range" : "24-hour timeline range")
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .help(is7d ? "Show last 7 days in Timeline" : "Show last 24 hours in Timeline")
                        }
                    }
                    .padding(2)
                    .background(colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                    .clipShape(Capsule())
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Timeline range")

                    Rectangle()
                        .fill(ColorTokens.hairlineBorder)
                        .frame(width: 0.75, height: 12)

                    NativeGlassMorphContainer(spacing: 8, isSolid: isSolid) {
                        HStack(spacing: 3) {
                            ForEach(quickJumps, id: \.label) { jump in
                                let isSelected = jump.minutes == 0
                                    ? minutesBack <= 0
                                    : Int(minutesBack.rounded()) == Int(jump.minutes)
                                Button {
                                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                        if jump.minutes == 0 {
                                            onResetLive()
                                        } else {
                                            minutesBack = jump.minutes
                                        }
                                    }
                                    HapticDetentEngine.scrubTick()
                                } label: {
                                    Text(jump.label)
                                        .font(.system(size: 10.5 * fontScale, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? .white : ColorTokens.secondaryText)
                                        .padding(.horizontal, 8.5)
                                        .frame(height: 22)
                                        .background {
                                            if isSelected {
                                                Capsule()
                                                    .fill(ColorTokens.accent)
                                                    .matchedGeometryEffect(id: "ActiveTimelineJumpPill", in: jumpNamespace)
                                            } else {
                                                Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.065))
                                            }
                                        }
                                }
                                .buttonStyle(TactilePressButtonStyle())
                                .nativeGlassEffectUnion(id: "timelineQuickJumps", namespace: jumpNamespace)
                                .nativeGlassEffectID("jump_\(jump.label)", in: jumpNamespace, transition: .matchedGeometry)
                            }
                        }
                    }
                }

                // Unified Tactile Histogram Scrubber (Left = Past, Right = Now)
                VStack(spacing: 4) {
                    let maxCount = max(1, buckets.max() ?? 1)
                    let progressFromLeft = 1.0 - min(max(minutesBack / totalRangeMinutes, 0), 1)
                    let activeBucket = min(buckets.count - 1, max(0, Int(progressFromLeft * Double(buckets.count - 1))))

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            TimelineHistogramBarsView(
                                hoverTracker: hoverTracker,
                                buckets: buckets,
                                maxCount: maxCount,
                                activeBucket: activeBucket,
                                reduceMotion: reduceMotion
                            )

                            // Crisp glowing playhead needle (far right = Live/Now, far left = Past)
                            Capsule()
                                .fill(ColorTokens.accent)
                                .frame(width: 2.5, height: 26)
                                .shadow(color: ColorTokens.accent.opacity(0.6), radius: 3.5)
                                .offset(x: max(3, min(geo.size.width - 5.5, CGFloat(progressFromLeft) * (geo.size.width - 8.5) + 3)))
                                .animation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.84), value: progressFromLeft)
                        }
                        .contentShape(Rectangle())
                        .onContinuousHover(coordinateSpace: .local) { phase in
                            switch phase {
                            case .active(let loc):
                                let ratio = min(max(loc.x / max(geo.size.width, 1), 0), 0.999)
                                hoverTracker.setHoveredBucket(Int(ratio * Double(buckets.count)))
                            case .ended:
                                hoverTracker.setHoveredBucket(nil)
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let ratioFromLeft = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                                    let rawMinutesBack = (1.0 - Double(ratioFromLeft)) * totalRangeMinutes
                                    let snapped = snapMinutes(rawMinutesBack)
                                    if abs(snapped - minutesBack) >= 0.5 {
                                        minutesBack = snapped
                                        let bucket = min(buckets.count - 1, max(0, Int(ratioFromLeft * Double(buckets.count - 1))))
                                        hoverTracker.triggerGentleScrubTick(forBucket: bucket)
                                    }
                                }
                                .onEnded { _ in
                                    hoverTracker.resetFeedbackGate()
                                }
                        )
                        .overlay(
                            TimelineScrollWheelCapture { detentSteps in
                                let next = stepByDetents(detentSteps)
                                if abs(next - minutesBack) >= 0.5 {
                                    minutesBack = next
                                    let progress = 1.0 - min(max(next / totalRangeMinutes, 0), 1)
                                    let bucket = min(buckets.count - 1, max(0, Int(progress * Double(buckets.count - 1))))
                                    hoverTracker.triggerGentleScrubTick(forBucket: bucket)
                                }
                            }
                        )
                    }
                    .frame(height: 28)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Clipboard Timeline histogram scrubber")
                    .accessibilityValue(formattedTargetClock)
                    .accessibilityHint("Swipe or press up and down to travel backward or forward through clipboard history.")
                    .accessibilityAdjustableAction { direction in
                        let step: Double = useSevenDayRange ? 60.0 : 15.0
                        switch direction {
                        case .increment:
                            minutesBack = snapMinutes(minutesBack - step)
                        case .decrement:
                            minutesBack = snapMinutes(minutesBack + step)
                        @unknown default:
                            break
                        }
                        HapticDetentEngine.scrubTick()
                    }

                    HStack {
                        if useSevenDayRange {
                            Text("7d ago")
                            Spacer()
                            Text("5d")
                            Spacer()
                            Text("3d")
                            Spacer()
                            Text("24h")
                            Spacer()
                            Text("Now")
                        } else {
                            Text("24h ago")
                            Spacer()
                            Text("18h")
                            Spacer()
                            Text("12h")
                            Spacer()
                            Text("6h")
                            Spacer()
                            Text("Now")
                        }
                    }
                    .font(.system(size: 9.5 * fontScale, weight: .medium, design: .monospaced))
                    .foregroundStyle(ColorTokens.secondaryText)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(TimelineNonDraggableBackground())
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Prevents AppKit's `isMovableByWindowBackground` from hijacking drags inside the Timeline drawer.
private struct TimelineNonDraggableBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NonDraggableNSView { NonDraggableNSView() }
    func updateNSView(_ nsView: NonDraggableNSView, context: Context) {}

    final class NonDraggableNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
    }
}

/// Native AppKit scroll-wheel capture overlay emitting discrete adaptive detents so two-finger trackpad
/// & mouse-wheel scrolling smoothly scrubs across the full 24h/7d Timeline without ever stalling past 30m.
private struct TimelineScrollWheelCapture: NSViewRepresentable {
    let onScrollDetents: (Int) -> Void

    func makeNSView(context: Context) -> ScrollWheelNSView {
        let view = ScrollWheelNSView()
        view.onScrollDetents = onScrollDetents
        return view
    }

    func updateNSView(_ nsView: ScrollWheelNSView, context: Context) {
        nsView.onScrollDetents = onScrollDetents
    }

    final class ScrollWheelNSView: NSView {
        var onScrollDetents: ((Int) -> Void)?
        private var accumulator: Double = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                monitor?.invalidate()
                monitor = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installMonitorIfNeeded()
            }
        }

        private var monitor: ScopedEventMonitor?

        private func installMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = ScopedEventMonitor.local(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let ptInView = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.insetBy(dx: 0, dy: -4).contains(ptInView) else { return event }
                if !event.hasPreciseScrollingDeltas {
                    let raw = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                        ? Double(event.scrollingDeltaX)
                        : Double(event.scrollingDeltaY)
                    guard abs(raw) > 0.01 else { return nil }
                    let detent = raw > 0 ? 1 : -1
                    self.onScrollDetents?(detent)
                    return nil
                }
                let dominant = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                    ? -Double(event.scrollingDeltaX)
                    : Double(event.scrollingDeltaY)
                self.accumulator += dominant
                let threshold: Double = 22.0
                if abs(self.accumulator) >= threshold {
                    let detents = Int((self.accumulator / threshold).rounded(.towardZero))
                    self.accumulator -= Double(detents) * threshold
                    if detents != 0 {
                        self.onScrollDetents?(detents)
                    }
                }
                if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended {
                    self.accumulator = 0
                }
                return nil
            }
        }

    }
}
