import AppKit
import CoreGraphics
import SwiftUI
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices


/// Dedicated SRP extension for `InlineGhostPanelController` panel creation,
/// live AX target-window geometry tracking, and caret/hook-anchored placement math.
@MainActor
extension InlineGhostPanelController {
    func createRevolverPanel() -> RevolverPanel {
        let hud = RevolverPanel(
            contentRect: NSRect(x: 0, y: 0, width: 416, height: 340),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hud.isFloatingPanel = true
        hud.level = .popUpMenu
        hud.isMovable = false
        hud.isMovableByWindowBackground = false
        hud.backgroundColor = .clear
        hud.isOpaque = false
        hud.hasShadow = false
        hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hud.hidesOnDeactivate = false
        PasteArcWindowRegistry.shared.register(hud, role: .transientOverlay)
        return hud
    }

    func stopWindowGeometryTracking() {
        caretAXObserver.stop()
    }

    /// Event-driven (`AXObserver`) window-geometry tracker ONLY (zero 180ms polling jitter while aiming mouse).
    /// Re-docks Revolver cleanly if the user moves or resizes the target application window.
    func startWindowGeometryTracking() {
        stopWindowGeometryTracking()
        guard let pid = currentExternalTargetPID() else { return }
        caretAXObserver.start(forPID: pid) { [weak self] eventKind in
            guard eventKind == .windowGeometryChanged else { return }
            self?.handleTargetWindowGeometryChanged()
        }
    }

    func currentExternalTargetPID() -> pid_t? {
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            return frontApp.processIdentifier
        }
        return sessionTargetApp?.processIdentifier ?? TargetAppTracker.shared.resolvedTargetApp()?.processIdentifier
    }

    func handleTargetWindowGeometryChanged() {
        guard isVisible, !session.isStamping, let hud = panel else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if (now - lastCaretUpdateAt) < 0.016 { return }
        lastCaretUpdateAt = now

        let targetPID = currentExternalTargetPID()
        let liveAnchor = CaretAnchorResolver.resolveAnchor(forTargetPID: targetPID)
        guard liveAnchor.source != .mouseCursor else { return }

        let panelFrame = hud.frame
        let visibleFrame = activeVisibleFrame(near: liveAnchor.anchorPoint) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let placement = clampedSmartPlacement(
            for: liveAnchor,
            panelSize: panelFrame.size,
            visibleFrame: visibleFrame
        )
        if abs(placement.origin.x - panelFrame.origin.x) > 1.5 || abs(placement.origin.y - panelFrame.origin.y) > 1.5 {
            hud.setFrame(NSRect(origin: placement.origin, size: panelFrame.size), display: true, animate: false)
        }
        if session.dockEdge != placement.dockEdge {
            session.dockEdge = placement.dockEdge
        }
    }

    /// Transparent vertical shadow breathing room on top & bottom edges of the Revolver panel.
    static let verticalShadowPadding: CGFloat = 14
    /// Consistent visual gap between the visible Revolver card edge and the active text box or hook.
    static let visualDockGap: CGFloat = 6
    /// Frame overlap compensating for transparent shadow padding so the visible card always sits `visualDockGap` away.
    static let shadowCompensatedOverlap: CGFloat = verticalShadowPadding - visualDockGap

    /// Keeps the panel frame synchronized with the current item count after live sync, delete, or undo
    /// while holding the anchored edge (`dockEdge`) steady so no invisible click-capturing margin lingers.
    func resizePanelForCurrentItemCountIfNeeded() {
        guard isVisible, let hud = panel, !session.items.isEmpty else { return }
        let currentFrame = hud.frame
        let center = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
        let visibleFrame = activeVisibleFrame(near: center) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let nextSize = Self.preferredPanelSize(forItemCount: session.items.count, visibleFrame: visibleFrame)
        guard abs(nextSize.width - currentFrame.width) > 1 || abs(nextSize.height - currentFrame.height) > 1 else {
            return
        }
        let nextX = currentFrame.midX - nextSize.width / 2
        let nextY: CGFloat = (session.dockEdge == .bottom)
            ? currentFrame.minY
            : (currentFrame.maxY - nextSize.height)
        let clamped = DisplayGeometry.clampedRect(
            NSRect(x: nextX, y: nextY, width: nextSize.width, height: nextSize.height),
            within: visibleFrame,
            margin: 16
        )
        hud.setFrame(clamped, display: true, animate: false)
    }

    /// Frameless 3D Revolving Cylinder dimensions (independent floating chamber cards, no outer box or footer).
    public static func preferredPanelSize(forItemCount count: Int, visibleFrame: CGRect) -> CGSize {
        let maxW = max(366, visibleFrame.width - 32)
        let width = min(408, maxW) // 368pt inner content + 20pt transparent shadow padding per side
        let drumHeight: CGFloat = count <= 1 ? 70 : (count == 2 ? 120 : 154)
        let height = drumHeight + Self.verticalShadowPadding * 2
        return CGSize(width: width, height: min(height, visibleFrame.height - 32))
    }

    struct SmartRevolverPlacement {
        let origin: CGPoint
        let dockEdge: InlineGhostSessionState.DockEdge
    }

    /// Dynamic 4-quadrant screen-aware placement when Revolver is launched by clicking the Inline Text-Box Hook:
    /// - Anchors directly beside the clicked hook & text box (zero long mouse travel, never covering the text box).
    /// - Automatically flips above/below depending on remaining vertical space and hook lip.
    /// - Dynamically aligns left/center/right depending on screen edges (top-right, top-left, bottom-right, etc.).
    func hookAnchoredPlacement(
        for anchor: RevolverHookAnchor,
        panelSize: CGSize,
        visibleFrame: CGRect
    ) -> SmartRevolverPlacement {
        let margin: CGFloat = 16
        let textBox = anchor.textBoxFrame
        let hook = anchor.hookFrame

        // 1. Vertical axis: keep Revolver strictly outside compact text boxes, or right next to the clicked hook on tall editors.
        let verticalAnchorBox: CGRect = textBox.height <= 360 ? textBox : hook
        let belowY = verticalAnchorBox.minY - panelSize.height + Self.shadowCompensatedOverlap
        let aboveY = verticalAnchorBox.maxY - Self.shadowCompensatedOverlap
        let fitsBelow = belowY >= visibleFrame.minY + margin
        let fitsAbove = aboveY + panelSize.height <= visibleFrame.maxY - margin
        let spaceBelow = verticalAnchorBox.minY - (visibleFrame.minY + margin)
        let spaceAbove = (visibleFrame.maxY - margin) - verticalAnchorBox.maxY

        let rawY: CGFloat
        let dockEdge: InlineGhostSessionState.DockEdge
        if anchor.hookDockEdge == .topOuterLip {
            // Hook sits on top lip (text box is near bottom edge) -> prefer opening ABOVE first.
            if fitsAbove {
                rawY = aboveY
                dockEdge = .bottom
            } else if fitsBelow {
                rawY = belowY
                dockEdge = .top
            } else if spaceAbove >= spaceBelow {
                rawY = visibleFrame.maxY - margin - panelSize.height
                dockEdge = .bottom
            } else {
                rawY = visibleFrame.minY + margin
                dockEdge = .top
            }
        } else {
            // Hook sits on bottom lip -> prefer opening BELOW first, flip cleanly ABOVE if near bottom.
            if fitsBelow {
                rawY = belowY
                dockEdge = .top
            } else if fitsAbove {
                rawY = aboveY
                dockEdge = .bottom
            } else if spaceBelow >= spaceAbove {
                rawY = visibleFrame.minY + margin
                dockEdge = .top
            } else {
                rawY = visibleFrame.maxY - margin - panelSize.height
                dockEdge = .bottom
            }
        }

        // 2. Horizontal axis: center on the clicked hook for zero cursor travel, shifting cleanly inward near screen edges.
        let centeredX = hook.midX - panelSize.width / 2
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - panelSize.width - margin)

        let rawX: CGFloat
        if centeredX > maxX {
            // Near right edge (e.g. top-right / bottom-right): align Revolver's right edge cleanly with hook/text box.
            let rightAnchor = min(max(hook.maxX, textBox.maxX), visibleFrame.maxX - margin)
            rawX = rightAnchor - panelSize.width
        } else if centeredX < minX {
            // Near left edge (e.g. top-left / bottom-left): align Revolver's left edge cleanly with hook/text box.
            rawX = max(min(hook.minX, textBox.minX), minX)
        } else {
            rawX = centeredX
        }

        let clampedX = min(max(rawX, minX), maxX)
        let clampedY = min(
            max(rawY, visibleFrame.minY + margin),
            max(visibleFrame.minY + margin, visibleFrame.maxY - panelSize.height - margin)
        )

        return SmartRevolverPlacement(
            origin: CGPoint(x: clampedX, y: clampedY),
            dockEdge: dockEdge
        )
    }

    func clampedSmartPlacement(
        for anchor: CaretAnchorResult,
        panelSize: CGSize,
        visibleFrame: CGRect
    ) -> SmartRevolverPlacement {
        let margin: CGFloat = 16
        let borderOverlap: CGFloat = Self.shadowCompensatedOverlap
        let rect = anchor.anchorRect

        let rawX: CGFloat
        let rawY: CGFloat
        let dockEdge: InlineGhostSessionState.DockEdge

        switch anchor.source {
        case .accessibilityCaret, .estimatedCaret:
            rawX = anchor.isRTLTextBox ? (rect.maxX - panelSize.width * 0.72) : (rect.minX - panelSize.width * 0.28)
            let verticalDockBox: CGRect = if let box = anchor.focusedElementRect, box.height > 8, box.height <= 420 {
                box
            } else {
                rect
            }
            let belowY = verticalDockBox.minY - panelSize.height + borderOverlap
            let aboveY = verticalDockBox.maxY - borderOverlap
            let spaceBelow = verticalDockBox.minY - (visibleFrame.minY + margin)
            let spaceAbove = (visibleFrame.maxY - margin) - verticalDockBox.maxY
            if belowY >= visibleFrame.minY + margin {
                rawY = belowY
                dockEdge = .top
            } else if aboveY + panelSize.height <= visibleFrame.maxY - margin {
                rawY = aboveY
                dockEdge = .bottom
            } else if spaceBelow >= spaceAbove {
                rawY = visibleFrame.minY + margin
                dockEdge = .top
            } else {
                rawY = visibleFrame.maxY - margin - panelSize.height
                dockEdge = .bottom
            }

        case .accessibilityFocusedElement:
            let mouse = NSEvent.mouseLocation
            if rect.height <= 420 {
                let targetAnchorX = rect.insetBy(dx: -12, dy: -12).contains(mouse)
                    ? mouse.x
                    : (anchor.isRTLTextBox ? max(rect.minX + 32, rect.maxX - 44) : min(rect.maxX - 32, rect.minX + 44))
                rawX = targetAnchorX - panelSize.width / 2
                let belowY = rect.minY - panelSize.height + borderOverlap
                let aboveY = rect.maxY - borderOverlap
                if belowY >= visibleFrame.minY + margin {
                    rawY = belowY
                    dockEdge = .top
                } else if aboveY + panelSize.height <= visibleFrame.maxY - margin {
                    rawY = aboveY
                    dockEdge = .bottom
                } else {
                    rawY = max(visibleFrame.minY + margin, rect.maxY - panelSize.height - 20)
                    dockEdge = .top
                }
            } else if rect.insetBy(dx: -36, dy: -36).contains(mouse) {
                rawX = mouse.x - panelSize.width / 2
                let belowY = mouse.y - panelSize.height - 8
                let aboveY = mouse.y + 8
                if belowY >= visibleFrame.minY + margin {
                    rawY = belowY
                    dockEdge = .top
                } else {
                    rawY = aboveY
                    dockEdge = .bottom
                }
            } else {
                let targetAnchorX = anchor.isRTLTextBox ? (rect.maxX - 48) : (rect.minX + 48)
                rawX = targetAnchorX - panelSize.width / 2
                let belowY = rect.minY - panelSize.height + borderOverlap
                let aboveY = rect.maxY - borderOverlap
                if belowY >= visibleFrame.minY + margin {
                    rawY = belowY
                    dockEdge = .top
                } else if aboveY + panelSize.height <= visibleFrame.maxY - margin {
                    rawY = aboveY
                    dockEdge = .bottom
                } else {
                    rawY = rect.maxY - panelSize.height - 20
                    dockEdge = .top
                }
            }

        case .mouseCursor:
            // When no active text box exists anywhere in the OS, appear at the exact visual center of the active screen.
            rawX = visibleFrame.midX - panelSize.width / 2
            rawY = visibleFrame.midY - panelSize.height / 2
            dockEdge = .top
        }

        let clampedX = min(
            max(rawX, visibleFrame.minX + margin),
            max(visibleFrame.minX + margin, visibleFrame.maxX - panelSize.width - margin)
        )
        let clampedY = min(
            max(rawY, visibleFrame.minY + margin),
            max(visibleFrame.minY + margin, visibleFrame.maxY - panelSize.height - margin)
        )

        return SmartRevolverPlacement(
            origin: CGPoint(x: clampedX, y: clampedY),
            dockEdge: dockEdge
        )
    }

    func activeVisibleFrame(near point: CGPoint) -> CGRect? {
        DisplayGeometry.activeVisibleFrame(near: point)
    }
}
