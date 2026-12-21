import CoreGraphics
import Foundation
import CoreModels

/// Pure, AppKit-free stage geometry, anchor normalization, and Queue Pill placement math
/// for `FloatingPanelController`. Zero windowing or singleton side effects.
public enum StageGeometryCore: Sendable {
    /// Resting anchor of the base Main Stage (excluding temporary Timeline/Sequence drawers).
    /// Updated ONLY on explicit user drag/resize — never by programmatic edge-clamping.
    public struct RestingAnchor: Equatable, Sendable {
        public var centerX: CGFloat
        public var topY: CGFloat

        public init(centerX: CGFloat, topY: CGFloat) {
            self.centerX = centerX
            self.topY = topY
        }
    }

    public static let sequenceRailExtraWidth: CGFloat = 318
    public static let timelineSlotExtraHeight: CGFloat = 114
    public static let normalizedCenterXRange: ClosedRange<CGFloat> = 0.12...0.88
    public static let normalizedTopYRange: ClosedRange<CGFloat> = 0.32...0.98

    /// Computes clean, rock-steady height per structural mode
    /// (never jumps on tab switches, search, or Timeline scrubbing).
    public static func preferredHeight(
        viewMode: ClipboardViewMode,
        showTimeline: Bool,
        visibleHeight: CGFloat
    ) -> CGFloat {
        // Chrome overhead: outer padding (18+20=38) + top dock (44) + dock gap (10)
        // + filter strip (42) + hairlines (2) + footer (36) = 172pt
        let chrome: CGFloat = 172
        let extraTimeline: CGFloat = showTimeline ? timelineSlotExtraHeight : 0

        let contentHeight: CGFloat = switch viewMode {
        case .horizontalGrid: 312
        case .compactList: 332
        case .splitList: 376
        }

        let total = chrome + contentHeight + extraTimeline
        return min(max(total, 360), visibleHeight - 36)
    }

    /// Resolves a symmetrically centered, top-anchored, screen-clamped frame directly from the
    /// resting anchor without mutating the resting anchor itself.
    public static func resolvedClampedFrame(
        anchor: RestingAnchor,
        baseWidth: CGFloat,
        height: CGFloat,
        showSequenceRail: Bool,
        in visible: CGRect,
        margin: CGFloat = 14
    ) -> CGRect {
        let maxAllowedW = min(1760, max(680, visible.width - margin * 2))
        let maxAllowedH = max(316, visible.height - margin * 2)
        let targetW = min(max(baseWidth + (showSequenceRail ? sequenceRailExtraWidth : 0), 680), maxAllowedW)
        let targetH = min(max(height, 316), maxAllowedH)

        let rawX = round(anchor.centerX - targetW / 2)
        let rawY = round(anchor.topY - targetH)

        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - targetW - margin)
        let minY = visible.minY + margin
        let maxY = max(minY, visible.maxY - targetH - margin)

        let clampedX = min(max(rawX, minX), maxX)
        let clampedY = min(max(rawY, minY), maxY)
        return CGRect(x: clampedX, y: clampedY, width: targetW, height: targetH)
    }

    /// Computes normalized screen-relative anchor coordinates `(0..1, 0..1)` for cross-display persistence.
    public static func normalizedAnchor(
        for frame: CGRect,
        in visible: CGRect,
        snappedToCenter: Bool
    ) -> CGPoint? {
        guard visible.width > 0, visible.height > 0 else { return nil }
        let isCentered = snappedToCenter || abs(frame.midX - visible.midX) <= 1.5
        let relCenterX: CGFloat = isCentered
            ? 0.5
            : min(max((frame.midX - visible.minX) / visible.width, normalizedCenterXRange.lowerBound), normalizedCenterXRange.upperBound)
        let relTopY: CGFloat = min(max((frame.maxY - visible.minY) / visible.height, normalizedTopYRange.lowerBound), normalizedTopYRange.upperBound)
        return CGPoint(x: relCenterX, y: relTopY)
    }

    /// Reconstructs a concrete `RestingAnchor` inside `visible` from a saved normalized point,
    /// falling back to a centered upper-middle resting position if absent or invalid.
    public static func denormalizedAnchor(
        normalized: CGPoint?,
        in visible: CGRect,
        baseHeight: CGFloat
    ) -> RestingAnchor {
        if let norm = normalized, norm.x.isFinite, norm.y.isFinite, norm.x > 0, norm.y > 0 {
            let relX = min(max(norm.x, normalizedCenterXRange.lowerBound), normalizedCenterXRange.upperBound)
            let relY = min(max(norm.y, normalizedTopYRange.lowerBound), normalizedTopYRange.upperBound)
            return RestingAnchor(
                centerX: visible.minX + relX * visible.width,
                topY: visible.minY + relY * visible.height
            )
        }
        return RestingAnchor(
            centerX: visible.midX,
            topY: visible.midY + baseHeight / 2 + 16
        )
    }

    /// Computes the unclamped preferred `CGRect` for the Visual Paste Sequence mini-HUD pill.
    public static func queuePillFrame(
        position: SequenceHUDPosition,
        density: SequenceHUDDensity,
        in visible: CGRect
    ) -> CGRect {
        let pillSize = (density == .compact)
            ? CGSize(width: 288, height: 68)
            : CGSize(width: 448, height: 76)
        let origin: CGPoint = switch position {
        case .topCenter:
            CGPoint(x: visible.midX - pillSize.width / 2, y: visible.maxY - pillSize.height - 10)
        case .topRight:
            CGPoint(x: visible.maxX - pillSize.width - 14, y: visible.maxY - pillSize.height - 12)
        case .topLeft:
            CGPoint(x: visible.minX + 14, y: visible.maxY - pillSize.height - 12)
        case .bottomCenter:
            CGPoint(x: visible.midX - pillSize.width / 2, y: visible.minY + 16)
        case .bottomRight:
            CGPoint(x: visible.maxX - pillSize.width - 14, y: visible.minY + 16)
        }
        return CGRect(origin: origin, size: pillSize)
    }
}

/// Pure visible-edge resize hit-testing aligned strictly to the clipboard card border
/// (inset inside the transparent shadow padding) so resize cursors never appear on the outer shadow edge.
public enum SpotlightResizeHitTestCore: Sendable {
    public enum ResizeEdge: Equatable, Sendable {
        case none
        case left, right, top, bottom
        case topLeft, topRight, bottomLeft, bottomRight
    }

    public struct EdgeInsets: Equatable, Sendable {
        public let top: CGFloat
        public let left: CGFloat
        public let bottom: CGFloat
        public let right: CGFloat

        public init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
            self.top = top
            self.left = left
            self.bottom = bottom
            self.right = right
        }
    }

    public static func resizeEdge(
        at windowPoint: CGPoint,
        frameSize: CGSize,
        visibleInsets: EdgeInsets,
        outerHitReach: CGFloat = 6,
        innerHitReach: CGFloat = 4,
        cornerHitReach: CGFloat = 14
    ) -> ResizeEdge {
        let visLeft = visibleInsets.left
        let visRight = frameSize.width - visibleInsets.right
        let visBottom = visibleInsets.bottom
        let visTop = frameSize.height - visibleInsets.top

        guard visRight > visLeft, visTop > visBottom else { return .none }

        let withinVertSpan = windowPoint.y >= visBottom - outerHitReach && windowPoint.y <= visTop + outerHitReach
        let withinHorizSpan = windowPoint.x >= visLeft - outerHitReach && windowPoint.x <= visRight + outerHitReach

        let onLeft = withinVertSpan && windowPoint.x >= visLeft - outerHitReach && windowPoint.x <= visLeft + innerHitReach
        let onRight = withinVertSpan && windowPoint.x >= visRight - innerHitReach && windowPoint.x <= visRight + outerHitReach
        let onBottom = withinHorizSpan && windowPoint.y >= visBottom - outerHitReach && windowPoint.y <= visBottom + innerHitReach
        let onTop = withinHorizSpan && windowPoint.y >= visTop - innerHitReach && windowPoint.y <= visTop + outerHitReach

        let nearLeft = windowPoint.x >= visLeft - outerHitReach && windowPoint.x <= visLeft + cornerHitReach
        let nearRight = windowPoint.x >= visRight - cornerHitReach && windowPoint.x <= visRight + outerHitReach
        let nearBottom = windowPoint.y >= visBottom - outerHitReach && windowPoint.y <= visBottom + cornerHitReach
        let nearTop = windowPoint.y >= visTop - cornerHitReach && windowPoint.y <= visTop + outerHitReach

        if (onLeft || onTop) && nearLeft && nearTop { return .topLeft }
        if (onRight || onTop) && nearRight && nearTop { return .topRight }
        if (onLeft || onBottom) && nearLeft && nearBottom { return .bottomLeft }
        if (onRight || onBottom) && nearRight && nearBottom { return .bottomRight }
        if onLeft { return .left }
        if onRight { return .right }
        if onTop { return .top }
        if onBottom { return .bottom }
        return .none
    }
}
