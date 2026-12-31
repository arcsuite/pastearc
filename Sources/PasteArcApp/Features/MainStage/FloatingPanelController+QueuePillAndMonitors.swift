import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PlatformServices

/// Dedicated SRP extension for `FloatingPanelController` Visual Paste Sequence mini-HUD pill,
/// auxiliary owned-window checks, resign-key dismissal, and scoped keyboard/click event monitors.
@MainActor
extension FloatingPanelController {
    /// Returns true while PasteArc owns an active modal, sheet, Quick Look panel, popover, Share picker, or menu
    /// spawned from Main Stage (excluding Settings and Revolver).
    func hasActiveOwnedAuxWindow() -> Bool {
        if NativeContextMenuState.shared.isMenuOpen { return true }
        if NativeQuickLookController.shared.isVisible { return true }
        if NSApp.modalWindow != nil { return true }
        if let panel = mainPanel, panel.attachedSheet != nil { return true }
        return NSApp.windows.contains { win in
            guard win !== mainPanel, win !== queuePillPanel, win.isVisible, win.alphaValue > 0.01 else { return false }
            let cls = win.className
            if cls.contains("RevolverPanel") {
                return false
            }
            if win.parent === mainPanel { return true }
            if win is NSSavePanel || win is NSOpenPanel { return true }
            if win.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
                return cls.contains("Menu") || cls.contains("Popup") || cls.contains("Popover")
            }
            return cls.contains("Popover") || cls.contains("Menu") || cls.contains("Share") || cls.contains("Picker") || cls.contains("QLPreview")
        }
    }

    /// Returns true if a screen-space click lands inside any visible, mouse-interactive PasteArc-owned window
    /// (explicitly ignoring Ghost / click-through windows such as Ghost Air Clips).
    func isPointInsideAnyOwnedWindow(_ point: NSPoint) -> Bool {
        if let panel = mainPanel, panel.isVisible, !panel.ignoresMouseEvents, panel.frame.contains(point) { return true }
        if let pill = queuePillPanel, pill.isVisible, !pill.ignoresMouseEvents, pill.frame.contains(point) { return true }
        return PasteArcWindowRegistry.shared.isPointInsideInteractiveOwnedWindow(point)
    }

    public func windowDidResignKey(_ notification: Notification) {
        guard let panel = notification.object as? SpotlightPanel, panel === mainPanel else { return }
        guard Date().timeIntervalSince(lastShownAt) > 0.45 else { return }
        guard !hasActiveOwnedAuxWindow() else { return }
        if shouldDismissOnResignKey() {
            hide(restoreFocus: false, animated: true)
        }
    }

    func installMonitors() {
        removeMonitors()
        keyMonitor = ScopedEventMonitor.local(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.window === self.mainPanel, NSApp.modalWindow == nil, let handler = self.keyDownHandler else { return event }
            return handler(event) ? nil : event
        }
        globalClickMonitor = ScopedEventMonitor.global(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isVisible, self.mainPanel != nil else { return }
            guard Date().timeIntervalSince(self.lastShownAt) > 0.45 else { return }
            guard !self.hasActiveOwnedAuxWindow() else { return }
            guard self.shouldDismissOnResignKey() else { return }
            let mouseLoc = NSEvent.mouseLocation
            if !self.isPointInsideAnyOwnedWindow(mouseLoc) {
                self.hide(restoreFocus: false, animated: true)
            }
        }
    }

    func removeMonitors() {
        keyMonitor?.invalidate()
        keyMonitor = nil
        globalClickMonitor?.invalidate()
        globalClickMonitor = nil
    }

    /// Displays or hides the unobtrusive floating Visual Paste Sequence mini-HUD at the user's chosen edge.
    public func updateQueuePill<Content: View>(
        visible: Bool,
        hideInScreenSharing: Bool,
        position: SequenceHUDPosition = .topCenter,
        density: SequenceHUDDensity = .standard,
        @ViewBuilder content: () -> Content
    ) {
        queuePillGeneration &+= 1
        let gen = queuePillGeneration
        guard visible else {
            if let pill = queuePillPanel, pill.isVisible {
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    pill.orderOut(nil)
                    pill.contentView = nil
                    hasInstalledQueuePillContentView = false
                } else {
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = 0.14
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        pill.animator().alphaValue = 0.0
                    }, completionHandler: { [weak self, weak pill] in
                        Task { @MainActor in
                            guard let self, self.queuePillGeneration == gen, let pill else { return }
                            pill.orderOut(nil)
                            pill.alphaValue = 1.0
                            pill.contentView = nil
                            self.hasInstalledQueuePillContentView = false
                        }
                    })
                }
            }
            return
        }
        let pill = queuePillPanel ?? createQueuePillPanel()
        let wasVisible = pill.isVisible
        pill.sharingType = hideInScreenSharing ? .none : .readOnly
        if !hasInstalledQueuePillContentView || pill.contentView == nil {
            let host = NSHostingView(rootView: content())
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.clear.cgColor
            host.autoresizingMask = [.width, .height]
            pill.contentView = host
            hasInstalledQueuePillContentView = true
        }

        let targetVisibleFrame = (mainPanel?.isVisible == true ? mainPanel?.screen?.visibleFrame : nil)
            ?? activeVisibleFrame()
        if let frame = targetVisibleFrame {
            let rawPillFrame = StageGeometryCore.queuePillFrame(position: position, density: density, in: frame)
            let desiredFrame = DisplayGeometry.clampedRect(rawPillFrame, within: frame, margin: 10)
            if !wasVisible
                || pill.frame.size != desiredFrame.size
                || abs(pill.frame.origin.x - desiredFrame.origin.x) > 1
                || abs(pill.frame.origin.y - desiredFrame.origin.y) > 1 {
                pill.setFrame(desiredFrame, display: true)
            }
        }
        if !wasVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            pill.alphaValue = 0.0
            pill.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                pill.animator().alphaValue = 1.0
            }
        } else {
            pill.alphaValue = 1.0
            pill.orderFrontRegardless()
        }
        self.queuePillPanel = pill
    }

    func createQueuePillPanel() -> NonActivatingHUDPanel {
        let panel = NonActivatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 382, height: 70),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        PasteArcWindowRegistry.shared.register(panel, role: .ambientFloating)
        return panel
    }
}
