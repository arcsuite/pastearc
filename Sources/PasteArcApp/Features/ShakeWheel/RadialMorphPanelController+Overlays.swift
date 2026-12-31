import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices


/// Non-activating transparent overlay panel for the Shake-to-Morph Radial Wheel & Morphed Drag Pill.
/// Never steals keyboard focus or interrupts macOS drag-and-drop sessions.
final class RadialOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}


/// Dedicated SRP extension for `RadialMorphPanelController` floating overlay panels,
/// morphed drag pill, Pin-to-Air badge, and display re-clamping.
@MainActor
extension RadialMorphPanelController {
    public func updateScreenSharingProtection(_ hide: Bool) {
        hideInScreenSharing = hide
        let sharingType: NSWindow.SharingType = hide ? .none : .readOnly
        panel?.sharingType = sharingType
        morphedPillPanel?.sharingType = sharingType
        airDragBadgePanel?.sharingType = sharingType
    }

    public func reclampForScreenParametersChanged() {
        if let overlay = panel, overlay.isVisible {
            let anchor = wheelCenterScreenPoint == .zero
                ? NSPoint(x: overlay.frame.midX, y: overlay.frame.midY)
                : wheelCenterScreenPoint
            if let vis = (overlay.screen ?? DisplayGeometry.screen(containingOrNearestTo: anchor))?.visibleFrame {
                let clamped = DisplayGeometry.clampedRect(overlay.frame, within: vis, margin: 12)
                overlay.setFrame(clamped, display: true, animate: false)
                wheelCenterScreenPoint = CGPoint(x: clamped.midX, y: clamped.midY)
            }
        }
        if let pill = morphedPillPanel, pill.isVisible {
            showOrUpdateMorphedPill(near: NSEvent.mouseLocation)
        }
        if let badge = airDragBadgePanel, badge.isVisible {
            showOrUpdateAirDragBadge(near: NSEvent.mouseLocation, isExternalDrag: airDragBadgeState.isExternalDrag)
        }
    }

    func showOrUpdateMorphedPill(near mouseLoc: CGPoint) {
        guard session.appliedAction != nil else { return }
        session.isShowingMorphedPill = true
        let pill = morphedPillPanel ?? createMorphedPillPanel()
        pill.sharingType = hideInScreenSharing ? .none : .readOnly
        let hosting: NSHostingView<MorphedDragBadgeView>
        if let existing = pill.contentView as? NSHostingView<MorphedDragBadgeView> {
            hosting = existing
        } else {
            let created = NSHostingView(rootView: MorphedDragBadgeView(session: session))
            created.wantsLayer = true
            created.layer?.backgroundColor = NSColor.clear.cgColor
            pill.contentView = created
            hosting = created
        }
        let intrinsic = hosting.fittingSize
        let size = CGSize(
            width: min(Self.morphedPillSize.width, max(136, ceil(intrinsic.width))),
            height: min(Self.morphedPillSize.height, max(44, ceil(intrinsic.height)))
        )
        let margin: CGFloat = 10
        let offsetX: CGFloat = 14
        let offsetY: CGFloat = 10
        var rawOrigin = NSPoint(x: mouseLoc.x + offsetX, y: mouseLoc.y - size.height - offsetY)
        let targetFrame: NSRect
        if let vis = activeVisibleFrame(near: mouseLoc) {
            if rawOrigin.x + size.width > vis.maxX - margin {
                rawOrigin.x = mouseLoc.x - size.width - offsetX
            }
            if rawOrigin.y < vis.minY + margin {
                rawOrigin.y = mouseLoc.y + offsetY
            }
            targetFrame = DisplayGeometry.clampedRect(NSRect(origin: rawOrigin, size: size), within: vis, margin: margin)
        } else {
            targetFrame = NSRect(origin: rawOrigin, size: size)
        }
        let current = pill.frame
        let sizeChanged = abs(current.size.width - targetFrame.size.width) > 1.0
            || abs(current.size.height - targetFrame.size.height) > 1.0
        let originChanged = abs(current.origin.x - targetFrame.origin.x) > 0.5
            || abs(current.origin.y - targetFrame.origin.y) > 0.5
        if !pill.isVisible || sizeChanged {
            pill.setFrame(targetFrame, display: false, animate: false)
        } else if originChanged {
            pill.setFrameOrigin(targetFrame.origin)
        }
        if !pill.isVisible {
            pill.orderFrontRegardless()
        }
        self.morphedPillPanel = pill
    }

    func presentWheel(at screenPoint: CGPoint, interactiveClicks: Bool) {
        if !interactiveClicks, let effectiveItem = session.workingChainedItem ?? session.draggedItem, activeConfig.isEnabled {
            session.actions = activeConfig.resolvedSlices(for: effectiveItem)
        }
        SurfaceArbitrator.shared.willPresent(.shakeWheel)
        stateMachine.openWheel(isPreview: interactiveClicks)
        if !interactiveClicks {
            onWheelPresentedHandler?()
        }
        let overlay = panel ?? createOverlayPanel()
        overlay.sharingType = hideInScreenSharing ? .none : .readOnly
        overlay.ignoresMouseEvents = !interactiveClicks

        if let builder = viewBuilder {
            if let existingHosting = overlay.contentView as? NSHostingView<AnyView> {
                existingHosting.rootView = builder()
            } else {
                let hosting = NSHostingView(rootView: builder())
                hosting.wantsLayer = true
                hosting.layer?.backgroundColor = NSColor.clear.cgColor
                overlay.contentView = hosting
            }
        }

        let visibleFrame = activeVisibleFrame(near: screenPoint) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = clampedOrigin(centeredAt: screenPoint, size: Self.panelSize, within: visibleFrame)
        let frame = NSRect(origin: origin, size: Self.panelSize)
        self.wheelCenterScreenPoint = CGPoint(x: frame.midX, y: frame.midY)

        session.hoveredIndex = nil
        session.confirmedIndex = nil
        session.dwellSliceIndex = nil
        session.dwellProgress = 0
        hoverEnteredAt = ProcessInfo.processInfo.systemUptime
        didFireDwellStartHaptic = false

        overlay.setFrame(frame, display: true, animate: false)
        overlay.orderFrontRegardless()
        self.panel = overlay
        installEscapeMonitors()

        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [weak self] in
            MainActor.assumeIsolated {
                self?.session.isAppeared = true
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        HapticDetentEngine.stampConfirm()
    }

    func createOverlayPanel() -> RadialOverlayPanel {
        let overlay = RadialOverlayPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        overlay.isFloatingPanel = true
        overlay.level = .screenSaver
        overlay.backgroundColor = .clear
        overlay.isOpaque = false
        overlay.hasShadow = false
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        overlay.hidesOnDeactivate = false
        PasteArcWindowRegistry.shared.register(overlay, role: .transientOverlay)
        return overlay
    }

    func showOrUpdateAirDragBadge(near mouseLoc: CGPoint, isExternalDrag: Bool) {
        let badge = airDragBadgePanel ?? createAirDragBadgePanel()
        badge.sharingType = hideInScreenSharing ? .none : .readOnly
        if airDragBadgeState.isExternalDrag != isExternalDrag {
            airDragBadgeState.isExternalDrag = isExternalDrag
        }
        if airDragBadgeState.fontScale != session.fontScale {
            airDragBadgeState.fontScale = session.fontScale
        }
        let hosting: NSHostingView<AirDragArmedBadgeView>
        if let existing = badge.contentView as? NSHostingView<AirDragArmedBadgeView> {
            hosting = existing
        } else {
            let created = NSHostingView(rootView: AirDragArmedBadgeView(state: airDragBadgeState))
            created.wantsLayer = true
            created.layer?.backgroundColor = NSColor.clear.cgColor
            badge.contentView = created
            hosting = created
        }
        let intrinsic = hosting.fittingSize
        let size = CGSize(
            width: min(Self.airDragBadgeSize.width, max(168, ceil(intrinsic.width))),
            height: min(Self.airDragBadgeSize.height, max(48, ceil(intrinsic.height)))
        )
        let margin: CGFloat = 10
        let offsetX: CGFloat = 14
        let offsetY: CGFloat = 10
        var rawOrigin = NSPoint(x: mouseLoc.x + offsetX, y: mouseLoc.y - size.height - offsetY)
        let targetFrame: NSRect
        if let vis = activeVisibleFrame(near: mouseLoc) {
            if rawOrigin.x + size.width > vis.maxX - margin {
                rawOrigin.x = mouseLoc.x - size.width - offsetX
            }
            if rawOrigin.y < vis.minY + margin {
                rawOrigin.y = mouseLoc.y + offsetY
            }
            targetFrame = DisplayGeometry.clampedRect(NSRect(origin: rawOrigin, size: size), within: vis, margin: margin)
        } else {
            targetFrame = NSRect(origin: rawOrigin, size: size)
        }
        let current = badge.frame
        let sizeChanged = abs(current.size.width - targetFrame.size.width) > 1.0
            || abs(current.size.height - targetFrame.size.height) > 1.0
        let originChanged = abs(current.origin.x - targetFrame.origin.x) > 0.5
            || abs(current.origin.y - targetFrame.origin.y) > 0.5
        if !badge.isVisible || sizeChanged {
            badge.setFrame(targetFrame, display: false, animate: false)
        } else if originChanged {
            badge.setFrameOrigin(targetFrame.origin)
        }
        if !badge.isVisible {
            airDragBadgeState.isAppeared = false
            badge.orderFrontRegardless()
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [weak self] in
                MainActor.assumeIsolated {
                    self?.airDragBadgeState.isAppeared = true
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        self.airDragBadgePanel = badge
    }

    func createAirDragBadgePanel() -> RadialOverlayPanel {
        let overlay = RadialOverlayPanel(
            contentRect: NSRect(origin: .zero, size: Self.airDragBadgeSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        overlay.isFloatingPanel = true
        overlay.level = .screenSaver
        overlay.ignoresMouseEvents = true
        overlay.backgroundColor = .clear
        overlay.isOpaque = false
        overlay.hasShadow = false
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        overlay.hidesOnDeactivate = false
        PasteArcWindowRegistry.shared.register(overlay, role: .transientOverlay)
        return overlay
    }

    func createMorphedPillPanel() -> RadialOverlayPanel {
        let overlay = RadialOverlayPanel(
            contentRect: NSRect(origin: .zero, size: Self.morphedPillSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        overlay.isFloatingPanel = true
        overlay.level = .screenSaver
        overlay.ignoresMouseEvents = true
        overlay.backgroundColor = .clear
        overlay.isOpaque = false
        overlay.hasShadow = false
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        overlay.hidesOnDeactivate = false
        PasteArcWindowRegistry.shared.register(overlay, role: .transientOverlay)
        return overlay
    }

    func clampedOrigin(centeredAt point: CGPoint, size: CGSize, within visibleFrame: CGRect) -> CGPoint {
        let margin: CGFloat = 12
        let rawX = point.x - size.width / 2
        let rawY = point.y - size.height / 2
        let x = min(max(rawX, visibleFrame.minX + margin), max(visibleFrame.minX + margin, visibleFrame.maxX - size.width - margin))
        let y = min(max(rawY, visibleFrame.minY + margin), max(visibleFrame.minY + margin, visibleFrame.maxY - size.height - margin))
        return CGPoint(x: x, y: y)
    }

    func activeVisibleFrame(near point: CGPoint) -> CGRect? {
        DisplayGeometry.activeVisibleFrame(near: point)
    }
}

@MainActor
@Observable
final class AirDragBadgeState {
    var isExternalDrag: Bool = false
    var fontScale: CGFloat = 1.0
    var isAppeared: Bool = false
}

private struct AirDragArmedBadgeView: View {
    let state: AirDragBadgeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let scale = min(max(state.fontScale, 0.9), 1.25)
        FloatingGlassPill(
            isActive: true,
            isSolid: false,
            isInteractive: false,
            activeTint: .accentColor
        ) {
            HStack(spacing: 9) {
                Image(systemName: "pin.circle.fill")
                    .font(.system(size: round(17 * scale), weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Release to Pin to Air")
                        .font(.system(size: round(12 * scale), weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if state.isExternalDrag {
                        Text("Saves to PasteArc")
                            .font(.system(size: round(10 * scale), weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .shadow(color: .black.opacity(0.20), radius: 8, y: 3)
        .scaleEffect(state.isAppeared ? 1.0 : (reduceMotion ? 1.0 : 0.92))
        .opacity(state.isAppeared ? 1.0 : 0.0)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.isAppeared)
        .padding(14)
        .accessibilityHidden(true)
    }
}
