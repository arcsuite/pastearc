import AppKit
import SwiftUI
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices

/// Borderless, transparent studio panel sized strictly to `screen.visibleFrame`
/// so it NEVER overlaps the macOS Dock (bottom/left/right) or Menu Bar.
private final class ShakeWheelStudioWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Manages the Spatial Shake Wheel Studio invoked from the Search Bar `⋯` menu.
/// Releases its SwiftUI hosting tree immediately on close for 0 MB idle RAM overhead.
@MainActor
public final class ShakeWheelStudioController: NSObject {
    private var studioWindow: ShakeWheelStudioWindow?
    private var keyMonitor: ScopedEventMonitor?
    private var isClosingAnimated: Bool = false

    public var isVisible: Bool {
        (studioWindow?.isVisible ?? false) && !isClosingAnimated
    }

    public func updateScreenSharingProtection(_ hide: Bool) {
        studioWindow?.sharingType = hide ? .none : .readOnly
    }

    /// Resizes and re-anchors the studio overlay when displays are hot-plugged or resolution changes.
    public func reclampToVisibleScreensIfNeeded() {
        guard let window = studioWindow, window.isVisible else { return }
        let screen = window.screen ?? DisplayGeometry.activeMouseScreen() ?? NSScreen.main
        guard let targetFrame = screen?.visibleFrame else { return }
        if window.frame != targetFrame {
            window.setFrame(targetFrame, display: true, animate: false)
        }
    }

    public func show(
        coordinator: AppCoordinator,
        initialCategory: RadialWheelCategory = .image,
        onDismissed: (@MainActor @Sendable () -> Void)? = nil
    ) {
        SurfaceArbitrator.shared.willPresent(.shakeWheelStudio)
        isClosingAnimated = false
        let screen = DisplayGeometry.activeMouseScreen() ?? NSApp.keyWindow?.screen ?? NSScreen.main
        // Respect macOS Dock & Menu Bar automatically on every display configuration
        let targetFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 840)

        let window = studioWindow ?? createStudioWindow(frame: targetFrame)
        window.sharingType = coordinator.hideInScreenSharing ? .none : .readOnly

        let rootView = ShakeWheelStudioView(
            coordinator: coordinator,
            initialCategory: initialCategory,
            onClose: { [weak self] in
                self?.close(onDismissed: onDismissed)
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.setFrame(targetFrame, display: true, animate: false)

        removeKeyMonitor()
        keyMonitor = ScopedEventMonitor.local(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.window === self.studioWindow, NSApp.modalWindow == nil else { return event }
            if event.keyCode == EscapeCancellationScope.escapeKeyCode {
                self.close(onDismissed: onDismissed)
                return nil
            }
            return event
        }

        NSApplication.shared.activate(ignoringOtherApps: true)
        window.alphaValue = 0.0
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1.0
        }

        self.studioWindow = window
        HapticDetentEngine.stampConfirm()
    }

    public func close(onDismissed: (@MainActor @Sendable () -> Void)? = nil) {
        SurfaceArbitrator.shared.didDismiss(.shakeWheelStudio)
        removeKeyMonitor()
        guard let window = studioWindow, window.isVisible else {
            isClosingAnimated = false
            onDismissed?()
            return
        }
        isClosingAnimated = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak window] in
            Task { @MainActor in
                guard let self, self.isClosingAnimated else { return }
                self.isClosingAnimated = false
                window?.orderOut(nil)
                // Release SwiftUI hosting tree immediately so idle RAM drops to zero
                window?.contentView = nil
                window?.alphaValue = 1.0
                onDismissed?()
            }
        })
    }

    private func removeKeyMonitor() {
        keyMonitor?.invalidate()
        keyMonitor = nil
    }

    private func createStudioWindow(frame: NSRect) -> ShakeWheelStudioWindow {
        let win = ShakeWheelStudioWindow(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isFloatingPanel = true
        win.level = .statusBar
        win.isMovable = false
        win.isMovableByWindowBackground = false
        win.backgroundColor = .clear
        win.isOpaque = false
        win.hasShadow = false
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.hidesOnDeactivate = false
        PasteArcWindowRegistry.shared.register(win, role: .interactiveStage)
        return win
    }
}

