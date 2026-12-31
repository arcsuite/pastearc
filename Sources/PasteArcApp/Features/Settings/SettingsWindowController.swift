import AppKit
import SwiftUI
import AppCore
import PlatformServices

/// Dedicated native AppKit window controller for PasteArc Settings.
/// Provides seamless full-size content chrome, frame persistence, screen-sharing protection,
/// and zero focus/activation conflicts with FloatingPanelController and Revolver.
@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var hasInstalledContent = false

    public var isVisible: Bool {
        window?.isVisible ?? false
    }

    public func show<Content: View>(
        hideInScreenSharing: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        SurfaceArbitrator.shared.willPresent(.settings)
        if let existing = window {
            existing.sharingType = hideInScreenSharing ? .none : .readOnly
            if !hasInstalledContent {
                let hosting = NSHostingView(rootView: content())
                hosting.translatesAutoresizingMaskIntoConstraints = true
                hosting.autoresizingMask = [.width, .height]
                existing.contentView = hosting
                hasInstalledContent = true
            }
            reclampWindowToValidScreen(existing, preferActiveMouseScreenIfOffscreen: true)
            NSApplication.shared.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            existing.orderFrontRegardless()
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "PasteArc Settings"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = false
        win.isMovable = true
        win.isReleasedWhenClosed = false
        win.isRestorable = false
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.sharingType = hideInScreenSharing ? .none : .readOnly
        win.minSize = NSSize(width: 760, height: 520)
        win.maxSize = NSSize(width: 1240, height: 960)
        win.delegate = self

        let hosting = NSHostingView(rootView: content())
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        win.contentView = hosting
        hasInstalledContent = true

        if !win.setFrameUsingName("PasteArcSettingsWindowFrame") {
            if let vis = DisplayGeometry.activeVisibleFrame() {
                let centered = NSRect(
                    x: round(vis.midX - win.frame.width / 2),
                    y: round(vis.midY - win.frame.height / 2),
                    width: win.frame.width,
                    height: win.frame.height
                )
                win.setFrame(
                    DisplayGeometry.clampedRect(centered, within: vis, margin: 16, minSize: win.minSize),
                    display: false
                )
            } else {
                win.center()
            }
        } else {
            reclampWindowToValidScreen(win, preferActiveMouseScreenIfOffscreen: true)
        }
        win.setFrameAutosaveName("PasteArcSettingsWindowFrame")
        PasteArcWindowRegistry.shared.register(win, role: .interactiveStage)
        self.window = win

        NSApplication.shared.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
    }

    /// Ensures the Settings window stays inside a visible display after external monitor hot-plugging.
    public func reclampToVisibleScreensIfNeeded() {
        guard let win = window, win.isVisible else { return }
        reclampWindowToValidScreen(win, preferActiveMouseScreenIfOffscreen: false)
    }

    private func reclampWindowToValidScreen(_ win: NSWindow, preferActiveMouseScreenIfOffscreen: Bool) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let onAnyScreen = screens.contains { $0.visibleFrame.intersects(win.frame) }
        let targetVisible: NSRect?
        if onAnyScreen, let currentVis = win.screen?.visibleFrame {
            targetVisible = currentVis
        } else if preferActiveMouseScreenIfOffscreen {
            targetVisible = DisplayGeometry.activeVisibleFrame()
        } else {
            targetVisible = DisplayGeometry.screen(containingOrNearestTo: NSPoint(x: win.frame.midX, y: win.frame.midY))?.visibleFrame
        }
        guard let vis = targetVisible else { return }
        let clamped = DisplayGeometry.clampedRect(win.frame, within: vis, margin: 16, minSize: win.minSize)
        if clamped != win.frame {
            win.setFrame(clamped, display: true, animate: false)
        }
    }

    public func updateScreenSharingProtection(_ hide: Bool) {
        window?.sharingType = hide ? .none : .readOnly
    }

    /// Preserves the Settings window's exact screen-space frame, visibility, and key focus across
    /// macOS activation-policy (`Show in Dock`) transitions,
    /// preventing WindowServer from shifting, dropping, or reordering the Settings window.
    public func preserveWindowStabilityDuringTransition(_ action: () -> Void) {
        guard let win = window, win.isVisible else {
            action()
            return
        }
        let savedFrame = win.frame
        let wasKey = win.isKeyWindow
        action()
        CATransaction.flush()
        DispatchQueue.main.async { [weak self, weak win] in
            guard let self, let win, self.window === win, self.hasInstalledContent else { return }
            if win.frame != savedFrame {
                win.setFrame(savedFrame, display: false, animate: false)
            }
            if !win.isVisible {
                win.orderFrontRegardless()
            }
            if wasKey {
                NSApplication.shared.activate(ignoringOtherApps: true)
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    public func close() {
        SurfaceArbitrator.shared.didDismiss(.settings)
        window?.orderOut(nil)
        window?.contentView = nil
        hasInstalledContent = false
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        if SurfaceArbitrator.shared.activeSurface != .settings {
            SurfaceArbitrator.shared.willPresent(.settings)
        }
    }

    public func windowWillClose(_ notification: Notification) {
        SurfaceArbitrator.shared.didDismiss(.settings)
        window?.contentView = nil
        hasInstalledContent = false
    }
}
