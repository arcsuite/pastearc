import AppKit

/// Unified multi-monitor geometry utilities for all PasteArc floating panels and windows.
/// Avoids `NSMouseInRect`'s half-open `[min, max)` edge-boundary misses by using inclusive bounds
/// first, then falling back to the nearest display by Euclidean distance before `NSScreen.main`.
@MainActor
public enum DisplayGeometry {
    /// Returns the screen containing `point` (inclusive of right/top edges), or the nearest screen
    /// when `point` falls slightly outside display bounds (e.g. AX caret or staggered-display gaps).
    public static func screen(containingOrNearestTo point: NSPoint) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return NSScreen.main }

        if let exact = screens.first(where: { screen in
            let f = screen.frame
            return point.x >= f.minX && point.x <= f.maxX && point.y >= f.minY && point.y <= f.maxY
        }) {
            return exact
        }

        return screens.min { lhs, rhs in
            squaredDistance(from: point, to: lhs.frame) < squaredDistance(from: point, to: rhs.frame)
        } ?? NSScreen.main
    }

    /// Returns the display currently under the user's mouse cursor.
    public static func activeMouseScreen() -> NSScreen? {
        screen(containingOrNearestTo: NSEvent.mouseLocation)
    }

    /// Returns the `visibleFrame` of the display containing or nearest to `point`.
    public static func activeVisibleFrame(near point: NSPoint = NSEvent.mouseLocation) -> NSRect? {
        screen(containingOrNearestTo: point)?.visibleFrame
    }

    /// Clamps `rect` cleanly inside `visibleFrame` with `margin`, shrinking dimensions only if
    /// `rect` exceeds the available display area (respecting `minSize`).
    public static func clampedRect(
        _ rect: NSRect,
        within visibleFrame: NSRect,
        margin: CGFloat = 12,
        minSize: NSSize = .zero
    ) -> NSRect {
        let maxW = max(minSize.width, visibleFrame.width - margin * 2)
        let maxH = max(minSize.height, visibleFrame.height - margin * 2)
        let w = min(rect.width, maxW)
        let h = min(rect.height, maxH)

        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - w - margin)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - h - margin)

        let x = min(max(rect.origin.x, minX), maxX)
        let y = min(max(rect.origin.y, minY), maxY)
        return NSRect(x: x, y: y, width: w, height: h)
    }

    /// Returns `true` when `point` lies within `inset` points of an **outer** desktop boundary
    /// (an edge with no adjacent connected display beyond it). Shared seams between side-by-side
    /// or stacked monitors return `false` so dragging floating panels across displays never
    /// falsely triggers edge-dismiss gestures.
    public static func isPointNearOuterDesktopEdge(
        _ point: NSPoint,
        inset: CGFloat,
        screenFrames: [CGRect]? = nil
    ) -> Bool {
        let frames = screenFrames ?? NSScreen.screens.map(\.frame)
        guard !frames.isEmpty else { return false }

        func containsAny(_ pt: NSPoint) -> Bool {
            frames.contains { f in
                pt.x >= f.minX && pt.x <= f.maxX && pt.y >= f.minY && pt.y <= f.maxY
            }
        }

        guard containsAny(point) else { return true }

        let probes = [
            NSPoint(x: point.x - inset, y: point.y),
            NSPoint(x: point.x + inset, y: point.y),
            NSPoint(x: point.x, y: point.y - inset),
            NSPoint(x: point.x, y: point.y + inset)
        ]
        return probes.contains { !containsAny($0) }
    }

    private static func squaredDistance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        let clampedX = min(max(point.x, rect.minX), rect.maxX)
        let clampedY = min(max(point.y, rect.minY), rect.maxY)
        let dx = point.x - clampedX
        let dy = point.y - clampedY
        return dx * dx + dy * dy
    }
}
