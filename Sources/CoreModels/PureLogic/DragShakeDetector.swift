import CoreGraphics
import Foundation

extension RadialShakeSensitivity {
    /// Minimum instantaneous cursor speed (points/sec) required to count as an intentional shake,
    /// eliminating false-positive triggers during slow curved drags.
    public var minSpeedPointsPerSecond: Double {
        switch self {
        case .low: return 420.0
        case .balanced: return 300.0
        case .high: return 220.0
        }
    }
}

/// Pure-math, zero-allocation dual-axis velocity-gated cursor shake detector.
/// Tracks horizontal (X) and vertical (Y) direction reversals independently so dragging vertically
/// out of a panel and then shaking horizontally never gets stuck on a locked axis, while a velocity
/// gate rejects slow curved drags.
public struct DragShakeDetector: Sendable {
    private struct AxisTracker: Sendable {
        var currentSign: Int = 0
        var accumulatedSwing: Double = 0
        var reversalTimestamps: [TimeInterval] = []

        mutating func reset() {
            currentSign = 0
            accumulatedSwing = 0
            reversalTimestamps.removeAll(keepingCapacity: true)
        }

        mutating func feed(
            delta: Double,
            timestamp: TimeInterval,
            sensitivity: RadialShakeSensitivity
        ) -> Bool {
            let cutoff = timestamp - sensitivity.windowSeconds
            reversalTimestamps.removeAll { $0 < cutoff }

            guard abs(delta) >= 1.8 else { return false }
            let sign = delta > 0 ? 1 : -1

            if currentSign == 0 {
                currentSign = sign
                accumulatedSwing = abs(delta)
            } else if sign == currentSign {
                accumulatedSwing += abs(delta)
            } else {
                if accumulatedSwing >= sensitivity.minSwingPoints {
                    reversalTimestamps.append(timestamp)
                    if reversalTimestamps.count >= sensitivity.requiredReversals {
                        return true
                    }
                }
                currentSign = sign
                accumulatedSwing = abs(delta)
            }
            return false
        }
    }

    private var lastPoint: CGPoint?
    private var lastTimestamp: TimeInterval?
    private var xTracker = AxisTracker()
    private var yTracker = AxisTracker()

    public init() {}

    public mutating func reset() {
        lastPoint = nil
        lastTimestamp = nil
        xTracker.reset()
        yTracker.reset()
    }

    /// Feeds a new cursor sample `(point, timestamp)`. Returns `true` the instant a shake gesture is detected.
    public mutating func record(
        point: CGPoint,
        timestamp: TimeInterval,
        sensitivity: RadialShakeSensitivity
    ) -> Bool {
        defer {
            lastPoint = point
            lastTimestamp = timestamp
        }
        guard let prev = lastPoint, let prevTime = lastTimestamp else { return false }

        let dt = timestamp - prevTime
        // If user paused between samples or clock jumped, reset accumulated swing cleanly
        if dt <= 0 || dt > 0.35 {
            xTracker.reset()
            yTracker.reset()
            return false
        }

        let dx = Double(point.x - prev.x)
        let dy = Double(point.y - prev.y)
        let absDx = abs(dx)
        let absDy = abs(dy)

        // Reject micro-jitter
        if absDx < 2.2 && absDy < 2.2 { return false }

        // Velocity gate: reject slow curved drags while admitting crisp wrist shakes
        let speed = hypot(dx, dy) / max(dt, 0.004)
        if speed < sensitivity.minSpeedPointsPerSecond {
            return false
        }

        let xTriggered = xTracker.feed(delta: dx, timestamp: timestamp, sensitivity: sensitivity)
        let yTriggered = yTracker.feed(delta: dy, timestamp: timestamp, sensitivity: sensitivity)

        if xTriggered || yTriggered {
            reset()
            return true
        }
        return false
    }
}

/// Pure, unit-testable geometric hit-testing and dwell-curve math for the Shake-to-Morph Radial Wheel.
public enum RadialWheelHitTestEngine: Sendable {
    public enum HitZone: Equatable, Sendable {
        case centerHub
        case level1Slice(index: Int)
        case level2SubSlice(parentIndex: Int, subIndex: Int)
        case level2ForgivenessCorridor
        case outside
    }

    /// Evaluates cursor coordinates relative to wheel center (`dx = x - center.x`, `dy = center.y - y` in screen coords,
    /// where 0° is 12 o'clock and angles increase clockwise).
    public static func hitTest(
        dx: CGFloat,
        dy: CGFloat,
        sliceCount: Int,
        innerRadius: CGFloat = 50.0,
        outerRadius: CGFloat = 150.0,
        submenuOuterRadius: CGFloat = 238.0,
        activeSubmenuParentIndex: Int? = nil,
        submenuCount: Int = 0,
        submenuSliceSpanDegrees: Double = 35.0,
        submenuAngularForgivenessDegrees: Double = 12.0
    ) -> HitZone {
        guard sliceCount > 0 else { return .outside }
        let radius = hypot(dx, dy)
        if radius < innerRadius {
            return .centerHub
        }

        var angleRad = atan2(dx, -dy)
        if angleRad < 0 { angleRad += 2 * .pi }
        let angleDeg = angleRad * 180.0 / .pi

        if let parentIdx = activeSubmenuParentIndex,
           submenuCount > 0,
           radius >= (outerRadius - 6) && radius <= (submenuOuterRadius + 10) {
            let parentSliceSpan = 360.0 / Double(sliceCount)
            let parentCenterDeg = Double(parentIdx) * parentSliceSpan
            let totalFan = Double(submenuCount) * submenuSliceSpanDegrees
            let fanStartDeg = parentCenterDeg - totalFan / 2.0

            var relDeg = (angleDeg - fanStartDeg).truncatingRemainder(dividingBy: 360.0)
            if relDeg < 0 { relDeg += 360.0 }
            if relDeg > 180.0 { relDeg -= 360.0 }

            if relDeg >= 0 && relDeg <= totalFan && radius >= outerRadius {
                let subIdx = min(max(Int(relDeg / submenuSliceSpanDegrees), 0), submenuCount - 1)
                return .level2SubSlice(parentIndex: parentIdx, subIndex: subIdx)
            } else if relDeg >= -submenuAngularForgivenessDegrees && relDeg <= (totalFan + submenuAngularForgivenessDegrees) && radius >= outerRadius {
                return .level2ForgivenessCorridor
            }
        }

        if radius > outerRadius {
            return .outside
        }

        let sliceAngle = (2 * .pi) / Double(sliceCount)
        let shifted = (angleRad + sliceAngle / 2.0).truncatingRemainder(dividingBy: 2 * .pi)
        let index = min(max(Int(shifted / sliceAngle), 0), sliceCount - 1)
        return .level1Slice(index: index)
    }

    /// Quadratic ease-in-out progress curve matching the tactile dwell arc ring.
    public static func easedDwellProgress(
        elapsed: TimeInterval,
        graceDelay: TimeInterval,
        fillDuration: TimeInterval
    ) -> (raw: Double, eased: Double) {
        guard elapsed >= graceDelay, fillDuration > 0 else { return (0, 0) }
        let raw = min(1.0, (elapsed - graceDelay) / fillDuration)
        let eased = raw < 0.5
            ? 2.0 * raw * raw
            : 1.0 - pow(-2.0 * raw + 2.0, 2.0) / 2.0
        return (raw, eased)
    }
}
