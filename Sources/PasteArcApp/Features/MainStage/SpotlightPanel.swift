import AppKit
import AppCore
import PasteDispatch
import PlatformServices

/// Borderless, non-activating floating panel modeled after Apple Spotlight.
/// Implements visible-edge resize hit-testing aligned strictly to the clipboard card border
/// (inset inside the transparent shadow padding) so resize cursors never appear on the outer shadow edge.
final class SpotlightPanel: NSPanel {
    typealias ResizeEdge = SpotlightResizeHitTestCore.ResizeEdge

    /// Matches `PasteArcRootView`'s outer shadow padding (`top: 18, leading: 18, bottom: 20, trailing: 18`).
    static let visibleInsets = NSEdgeInsets(top: 18, left: 18, bottom: 20, right: 18)
    private static let coreVisibleInsets = SpotlightResizeHitTestCore.EdgeInsets(top: 18, left: 18, bottom: 20, right: 18)
    private static let outerHitReach: CGFloat = 6
    private static let innerHitReach: CGFloat = 4
    private static let cornerHitReach: CGFloat = 14

    var onUserResizeCompleted: ((NSRect) -> Void)?
    var onUserMoveCompleted: ((NSRect, Bool) -> Void)?
    var isUserResizing: Bool { activeResizeEdge != .none }
    private(set) var isUserDragging: Bool = false

    private static let centerSnapInDistance: CGFloat = 28
    private static let centerSnapBreakDistance: CGFloat = 42

    private var activeResizeEdge: ResizeEdge = .none
    private var resizeStartMouse: NSPoint = .zero
    private var resizeStartFrame: NSRect = .zero
    private var isShowingResizeCursor: Bool = false
    private var borderTrackingArea: NSTrackingArea?

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        PasteArcWindowRegistry.shared.register(self, role: .interactiveStage)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override var contentView: NSView? {
        didSet {
            installBorderTrackingArea()
        }
    }

    /// Executes a smooth 120Hz native event-tracking drag with live magnetic horizontal center snapping
    /// and a crisp Force Touch haptic detent the moment the panel locks onto screen center.
    /// Holding Option (⌥) temporarily bypasses magnetic snapping for pixel-free placement.
    func beginWindowDrag(with event: NSEvent) {
        guard isMovable else { return }
        isUserDragging = true
        NSCursor.closedHand.push()

        let startMouse = NSEvent.mouseLocation
        let startOrigin = frame.origin
        var isSnappedToCenter = false

        trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { [weak self] trackedEvent, stop in
            guard let self, let trackedEvent else {
                stop.pointee = true
                return
            }
            if trackedEvent.type == .leftMouseUp {
                stop.pointee = true
                return
            }

            let mouse = NSEvent.mouseLocation
            let rawX = startOrigin.x + (mouse.x - startMouse.x)
            let rawY = startOrigin.y + (mouse.y - startMouse.y)
            let bypassSnap = trackedEvent.modifierFlags.contains(.option)

            let candidateCenter = NSPoint(x: rawX + self.frame.width / 2, y: rawY + self.frame.height / 2)
            let visible = DisplayGeometry.screen(containingOrNearestTo: candidateCenter)?.visibleFrame
                ?? self.screen?.visibleFrame

            var resolvedX = rawX
            if let visible, !bypassSnap {
                let centeredX = round(visible.midX - self.frame.width / 2)
                let dist = abs(rawX - centeredX)
                if isSnappedToCenter {
                    if dist <= Self.centerSnapBreakDistance {
                        resolvedX = centeredX
                    } else {
                        isSnappedToCenter = false
                    }
                } else if dist <= Self.centerSnapInDistance {
                    resolvedX = centeredX
                    isSnappedToCenter = true
                    HapticDetentEngine.alignmentSnap()
                }
            } else {
                isSnappedToCenter = false
            }

            self.setFrameOrigin(NSPoint(x: round(resolvedX), y: round(rawY)))
        }

        NSCursor.pop()
        isUserDragging = false
        onUserMoveCompleted?(frame, isSnappedToCenter)
    }

    func resetResizeState() {
        activeResizeEdge = .none
        if isShowingResizeCursor {
            NSCursor.arrow.set()
            isShowingResizeCursor = false
        }
    }

    private func installBorderTrackingArea() {
        guard let view = contentView else { return }
        if let existing = borderTrackingArea {
            view.removeTrackingArea(existing)
            borderTrackingArea = nil
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        view.addTrackingArea(area)
        borderTrackingArea = area
    }

    func resizeEdge(at windowPoint: NSPoint) -> ResizeEdge {
        SpotlightResizeHitTestCore.resizeEdge(
            at: windowPoint,
            frameSize: frame.size,
            visibleInsets: Self.coreVisibleInsets,
            outerHitReach: Self.outerHitReach,
            innerHitReach: Self.innerHitReach,
            cornerHitReach: Self.cornerHitReach
        )
    }

    private static func cursor(for edge: ResizeEdge) -> NSCursor? {
        switch edge {
        case .none: return nil
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .topLeft, .bottomRight: return diagonalCursor(nwse: true)
        case .topRight, .bottomLeft: return diagonalCursor(nwse: false)
        }
    }

    private static func diagonalCursor(nwse: Bool) -> NSCursor {
        if #available(macOS 15.0, *) {
            return NSCursor.frameResize(position: nwse ? .topLeft : .topRight, directions: .all)
        }
        let selector = NSSelectorFromString(nwse ? "_windowResizeNorthWestSouthEastCursor" : "_windowResizeNorthEastSouthWestCursor")
        if NSCursor.responds(to: selector),
           let result = NSCursor.perform(selector)?.takeUnretainedValue() as? NSCursor {
            return result
        }
        return .crosshair
    }

    private func applyResizeDrag(to screenMouse: NSPoint) {
        let dx = screenMouse.x - resizeStartMouse.x
        let dy = screenMouse.y - resizeStartMouse.y
        let minW = max(minSize.width, 680)
        let maxW = max(maxSize.width, minW)
        let minH = max(minSize.height, 316)
        let maxH = max(maxSize.height, minH)
        let margin: CGFloat = 14
        let visible = screen?.visibleFrame
            ?? DisplayGeometry.screen(containingOrNearestTo: NSPoint(x: resizeStartFrame.midX, y: resizeStartFrame.midY))?.visibleFrame

        var next = resizeStartFrame

        switch activeResizeEdge {
        case .right, .topRight, .bottomRight:
            let edgeMaxW = visible.map { max(minW, min(maxW, $0.maxX - margin - resizeStartFrame.minX)) } ?? maxW
            next.size.width = min(max(resizeStartFrame.width + dx, minW), edgeMaxW)
        case .left, .topLeft, .bottomLeft:
            let edgeMaxW = visible.map { max(minW, min(maxW, resizeStartFrame.maxX - ($0.minX + margin))) } ?? maxW
            let clampedW = min(max(resizeStartFrame.width - dx, minW), edgeMaxW)
            next.origin.x = resizeStartFrame.maxX - clampedW
            next.size.width = clampedW
        case .top, .bottom, .none:
            break
        }

        switch activeResizeEdge {
        case .top, .topLeft, .topRight:
            let edgeMaxH = visible.map { max(minH, min(maxH, $0.maxY - margin - resizeStartFrame.minY)) } ?? maxH
            next.size.height = min(max(resizeStartFrame.height + dy, minH), edgeMaxH)
        case .bottom, .bottomLeft, .bottomRight:
            let edgeMaxH = visible.map { max(minH, min(maxH, resizeStartFrame.maxY - ($0.minY + margin))) } ?? maxH
            let clampedH = min(max(resizeStartFrame.height - dy, minH), edgeMaxH)
            next.origin.y = resizeStartFrame.maxY - clampedH
            next.size.height = clampedH
        case .left, .right, .none:
            break
        }

        setFrame(next, display: true, animate: false)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved:
            if activeResizeEdge == .none {
                let edge = resizeEdge(at: event.locationInWindow)
                if let resizeCursor = Self.cursor(for: edge) {
                    resizeCursor.set()
                    isShowingResizeCursor = true
                } else if isShowingResizeCursor {
                    NSCursor.arrow.set()
                    isShowingResizeCursor = false
                }
            }
            super.sendEvent(event)

        case .mouseExited:
            if activeResizeEdge == .none && isShowingResizeCursor {
                NSCursor.arrow.set()
                isShowingResizeCursor = false
            }
            super.sendEvent(event)

        case .leftMouseDown:
            let edge = resizeEdge(at: event.locationInWindow)
            if edge != .none {
                activeResizeEdge = edge
                resizeStartMouse = NSEvent.mouseLocation
                resizeStartFrame = frame
                Self.cursor(for: edge)?.set()
                isShowingResizeCursor = true
                return
            }
            super.sendEvent(event)

        case .leftMouseDragged:
            if activeResizeEdge != .none {
                applyResizeDrag(to: NSEvent.mouseLocation)
                Self.cursor(for: activeResizeEdge)?.set()
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            if activeResizeEdge != .none {
                activeResizeEdge = .none
                let finalFrame = frame
                let hoverEdge = resizeEdge(at: event.locationInWindow)
                if let resizeCursor = Self.cursor(for: hoverEdge) {
                    resizeCursor.set()
                    isShowingResizeCursor = true
                } else {
                    NSCursor.arrow.set()
                    isShowingResizeCursor = false
                }
                onUserResizeCompleted?(finalFrame)
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }
}

/// Strictly non-activating borderless HUD panel (never steals key focus or deactivates the user's text box).
final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
