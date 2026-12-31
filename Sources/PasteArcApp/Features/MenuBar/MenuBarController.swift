import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PlatformServices

/// Borderless key-capable panel hosting PasteArc's Liquid Glass Menu Bar control sheet.
/// Accepts keyboard focus for instant Quick Search & `↑`/`↓`/`Return`/`⌘1–6` navigation
/// without activating the entire app or disturbing other windows.
final class MenuBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Self-contained macOS Menu Bar controller for PasteArc.
/// Provides a monochrome template status icon (`isTemplate = true`), live micro-status indicators
/// (capture pause state, active Paste Sequence count, subtle capture pulse), left-click Liquid Glass
/// control sheet anchored cleanly below the status item, and right-click native `NSMenu` power menu.
@MainActor
final class MenuBarController: NSObject {
    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    private var globalMouseMonitor: ScopedEventMonitor?
    private var localKeyMonitor: ScopedEventMonitor?
    private var resignObserver: (any NSObjectProtocol)?
    private var isEnabled: Bool = false
    private var hideInScreenSharing: Bool = false
    private var lastPausedState: Bool = false
    private var lastQueueCount: Int = 0
    private var lastIsRecording: Bool = false
    private var lastAirCount: Int = 0
    private var visibilityGeneration: UInt64 = 0
    private var pulseTask: Task<Void, Never>?

    /// Previously active external application captured right before the Menu Bar sheet opens
    /// so clicking a clip restores focus and auto-pastes seamlessly.
    private(set) var previousFrontmostApp: NSRunningApplication?

    // Action callbacks wired by PasteArcApp
    private var buildPopoverView: (@MainActor () -> AnyView)?
    private var statusStateProvider: (@MainActor () -> (isPaused: Bool, queueCount: Int, isRecording: Bool, airCount: Int, activeCutCount: Int, burnCopyArmed: Bool, revolverEnabled: Bool, airEnabled: Bool, toggleShortcut: String?))?
    private var onOpenMainStage: (@MainActor () -> Void)?
    private var onOpenRevolver: (@MainActor () -> Void)?
    private var onPinLatestToAir: (@MainActor () -> Void)?
    private var onTogglePause: (@MainActor () -> Void)?
    private var onPauseTimed: (@MainActor (TimeInterval?) -> Void)?
    private var onPauseUntilAppSwitch: (@MainActor () -> Void)?
    private var onClearClipboard: (@MainActor () -> Void)?
    private var onBurnNow: (@MainActor () -> Void)?
    private var onOpenSettings: (@MainActor (SettingsSection) -> Void)?
    private var onKeyEvent: (@MainActor (NSEvent) -> Bool)?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    func configure(
        enabled: Bool,
        hideInScreenSharing: Bool,
        statusStateProvider: @escaping @MainActor () -> (isPaused: Bool, queueCount: Int, isRecording: Bool, airCount: Int, activeCutCount: Int, burnCopyArmed: Bool, revolverEnabled: Bool, airEnabled: Bool, toggleShortcut: String?),
        onOpenMainStage: @escaping @MainActor () -> Void,
        onOpenRevolver: @escaping @MainActor () -> Void,
        onPinLatestToAir: @escaping @MainActor () -> Void,
        onTogglePause: @escaping @MainActor () -> Void,
        onPauseTimed: @escaping @MainActor (TimeInterval?) -> Void,
        onPauseUntilAppSwitch: @escaping @MainActor () -> Void,
        onClearClipboard: @escaping @MainActor () -> Void,
        onBurnNow: @escaping @MainActor () -> Void,
        onOpenSettings: @escaping @MainActor (SettingsSection) -> Void,
        onKeyEvent: @escaping @MainActor (NSEvent) -> Bool,
        buildPopoverView: @escaping @MainActor () -> AnyView
    ) {
        self.hideInScreenSharing = hideInScreenSharing
        self.statusStateProvider = statusStateProvider
        self.onOpenMainStage = onOpenMainStage
        self.onOpenRevolver = onOpenRevolver
        self.onPinLatestToAir = onPinLatestToAir
        self.onTogglePause = onTogglePause
        self.onPauseTimed = onPauseTimed
        self.onPauseUntilAppSwitch = onPauseUntilAppSwitch
        self.onClearClipboard = onClearClipboard
        self.onBurnNow = onBurnNow
        self.onOpenSettings = onOpenSettings
        self.onKeyEvent = onKeyEvent
        self.buildPopoverView = buildPopoverView
        setVisible(enabled)
    }

    func setVisible(_ visible: Bool) {
        isEnabled = visible
        if visible {
            installStatusItemIfNeeded()
            refreshStatusAppearance()
        } else {
            hidePopover(restoreFocus: false, animated: false)
            removeStatusItem()
        }
    }

    func updateScreenSharingProtection(_ hide: Bool) {
        hideInScreenSharing = hide
        panel?.sharingType = hide ? .none : .readOnly
    }

    func refreshStatusAppearance() {
        guard let button = statusItem?.button, let state = statusStateProvider?() else { return }
        let needsIconUpdate = (state.isPaused != lastPausedState) || (state.airCount > 0) != (lastAirCount > 0) || button.image == nil
        lastPausedState = state.isPaused
        lastQueueCount = state.queueCount
        lastIsRecording = state.isRecording
        lastAirCount = state.airCount

        if needsIconUpdate {
            button.image = Self.makeStatusIcon(isPaused: state.isPaused, hasActiveAir: state.airCount > 0)
            button.imagePosition = .imageLeading
        }

        // Compact tabular micro-badge when Burn Copy, Paste Sequence, or Finder Cut is armed
        if state.burnCopyArmed {
            button.attributedTitle = Self.makeBadgeTitle(" 🔥")
        } else if state.isRecording {
            let badgeText = state.queueCount > 0 ? " ●\(state.queueCount)" : " ●"
            button.attributedTitle = Self.makeBadgeTitle(badgeText)
        } else if state.queueCount > 0 {
            button.attributedTitle = Self.makeBadgeTitle(" \(state.queueCount)")
        } else if state.activeCutCount > 0 {
            let badgeText = state.activeCutCount > 1 ? " ✂\(state.activeCutCount)" : " ✂"
            button.attributedTitle = Self.makeBadgeTitle(badgeText)
        } else {
            button.attributedTitle = NSAttributedString(string: "")
        }

        button.alphaValue = state.isPaused ? 0.62 : 1.0

        var parts: [String] = ["PasteArc"]
        if state.isPaused {
            parts.append("Capture Paused")
        } else {
            parts.append("Live")
        }
        if state.burnCopyArmed {
            parts.append("Burn Copy Armed · 1 paste left")
        }
        if state.activeCutCount > 0 {
            parts.append("Finder Cut Armed: \(state.activeCutCount)")
        }
        if state.queueCount > 0 {
            parts.append("Sequence: \(state.queueCount)")
        }
        if state.airCount > 0 {
            parts.append("Air Clips: \(state.airCount)")
        }
        if let shortcut = state.toggleShortcut, !shortcut.isEmpty {
            parts.append("(\(shortcut))")
        }
        button.toolTip = parts.joined(separator: " · ")
    }

    /// Subtle, zero-timer capture pulse on the status icon when a new clip is recorded.
    func pulseCapture() {
        guard isEnabled, !lastPausedState, let button = statusItem?.button else { return }
        pulseTask?.cancel()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.10
            button.animator().alphaValue = 0.45
        }
        pulseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, let btn = self.statusItem?.button else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                btn.animator().alphaValue = self.lastPausedState ? 0.62 : 1.0
            }, completionHandler: nil)
        }
    }

    func togglePopover() {
        if isVisible {
            hidePopover(restoreFocus: true)
        } else {
            showPopover()
        }
    }

    func showPopover() {
        guard isEnabled, let button = statusItem?.button, let buildPopoverView else { return }
        visibilityGeneration &+= 1
        capturePreviousFrontmostApp()
        SurfaceArbitrator.shared.willPresent(.menuBar)

        let targetPanel = ensurePanel()
        targetPanel.sharingType = hideInScreenSharing ? .none : .readOnly

        let hosting = NSHostingView(rootView: buildPopoverView())
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.autoresizingMask = [.width, .height]
        let fitting = hosting.fittingSize
        let width: CGFloat = max(360, ceil(fitting.width))
        let height = min(max(ceil(fitting.height), 260), 564)
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
        targetPanel.contentView = hosting
        targetPanel.setContentSize(NSSize(width: width, height: height))

        let targetFrame = anchoredFrame(for: NSSize(width: width, height: height), under: button)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if reduceMotion {
            targetPanel.setFrame(targetFrame, display: true)
            targetPanel.alphaValue = 1.0
            targetPanel.orderFrontRegardless()
            targetPanel.makeKeyAndOrderFront(nil)
        } else {
            var startFrame = targetFrame
            startFrame.origin.y += 5
            targetPanel.setFrame(startFrame, display: true)
            targetPanel.alphaValue = 0.0
            targetPanel.orderFrontRegardless()
            targetPanel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                targetPanel.animator().setFrame(targetFrame, display: true)
                targetPanel.animator().alphaValue = 1.0
            }
        }

        installDismissMonitors()
        refreshStatusAppearance()
    }

    func hidePopover(restoreFocus: Bool, animated: Bool = true) {
        visibilityGeneration &+= 1
        let gen = visibilityGeneration
        removeDismissMonitors()
        guard let panel, panel.isVisible else {
            SurfaceArbitrator.shared.didDismiss(.menuBar)
            return
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let finalize: @MainActor () -> Void = { [weak self] in
            guard let self, self.visibilityGeneration == gen else { return }
            panel.orderOut(nil)
            panel.contentView = nil
            panel.alphaValue = 1.0
            SurfaceArbitrator.shared.didDismiss(.menuBar)
            if restoreFocus, let prev = self.previousFrontmostApp {
                TargetAppTracker.shared.restoreFocus(to: prev)
            }
        }

        if animated && !reduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.10
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    finalize()
                }
            })
        } else {
            finalize()
        }
    }

    func reclampToVisibleScreensIfNeeded() {
        guard isVisible, let panel, let button = statusItem?.button else { return }
        let frame = anchoredFrame(for: panel.frame.size, under: button)
        panel.setFrame(frame, display: true)
    }

    func stop() {
        pulseTask?.cancel()
        pulseTask = nil
        hidePopover(restoreFocus: false, animated: false)
        removeStatusItem()
        panel?.close()
        panel = nil
    }

    // MARK: - Private Setup & Event Handling

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("PasteArc Clipboard Manager")
        }
        statusItem = item
    }

    private func removeStatusItem() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        let isRightClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))
        if isRightClick {
            if isVisible {
                hidePopover(restoreFocus: false, animated: false)
            }
            showContextMenu(from: sender)
        } else {
            togglePopover()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let state = statusStateProvider?()
        let menu = NSMenu()
        menu.autoenablesItems = false

        let openItem = NSMenuItem(
            title: "Open PasteArc",
            action: #selector(menuOpenMainStage),
            keyEquivalent: ""
        )
        openItem.target = self
        openItem.image = NSImage(systemSymbolName: "rectangle.grid.1x2", accessibilityDescription: nil)
        menu.addItem(openItem)

        if state?.revolverEnabled ?? true {
            let revolverItem = NSMenuItem(
                title: "Open Revolver",
                action: #selector(menuOpenRevolver),
                keyEquivalent: ""
            )
            revolverItem.target = self
            revolverItem.image = NSImage(systemSymbolName: "dial.medium", accessibilityDescription: nil)
            menu.addItem(revolverItem)
        }

        if state?.airEnabled ?? true {
            let pinAirItem = NSMenuItem(
                title: "Pin Latest Clip to Air",
                action: #selector(menuPinLatestToAir),
                keyEquivalent: ""
            )
            pinAirItem.target = self
            pinAirItem.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
            menu.addItem(pinAirItem)
        }

        menu.addItem(.separator())

        if state?.isPaused == true {
            let resumeItem = NSMenuItem(
                title: "Resume Clipboard Capture",
                action: #selector(menuTogglePause),
                keyEquivalent: ""
            )
            resumeItem.target = self
            resumeItem.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: nil)
            menu.addItem(resumeItem)
        } else {
            let pauseParent = NSMenuItem(title: "Pause Capture", action: nil, keyEquivalent: "")
            pauseParent.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil)
            let pauseSubmenu = NSMenu()

            let p15 = NSMenuItem(title: "For 15 Minutes", action: #selector(menuPause15m), keyEquivalent: "")
            p15.target = self
            p15.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
            pauseSubmenu.addItem(p15)

            let p60 = NSMenuItem(title: "For 1 Hour", action: #selector(menuPause1h), keyEquivalent: "")
            p60.target = self
            p60.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
            pauseSubmenu.addItem(p60)

            let pApp = NSMenuItem(title: "Until App Switch", action: #selector(menuPauseAppSwitch), keyEquivalent: "")
            pApp.target = self
            pApp.image = NSImage(systemSymbolName: "arrow.left.arrow.right.square", accessibilityDescription: nil)
            pauseSubmenu.addItem(pApp)

            pauseSubmenu.addItem(.separator())

            let pIndef = NSMenuItem(title: "Until Resumed", action: #selector(menuPauseIndefinitely), keyEquivalent: "")
            pIndef.target = self
            pIndef.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: nil)
            pauseSubmenu.addItem(pIndef)

            pauseParent.submenu = pauseSubmenu
            menu.addItem(pauseParent)
        }

        if state?.burnCopyArmed == true {
            let burnNowItem = NSMenuItem(
                title: L10n.tr("Burn Now"),
                action: #selector(menuBurnNow),
                keyEquivalent: ""
            )
            burnNowItem.target = self
            burnNowItem.image = NSImage(systemSymbolName: "flame.fill", accessibilityDescription: nil)
            menu.addItem(burnNowItem)
        }

        let clearItem = NSMenuItem(
            title: "Clear System Clipboard",
            action: #selector(menuClearClipboard),
            keyEquivalent: ""
        )
        clearItem.target = self
        clearItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(menuOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(
            title: "Quit PasteArc",
            action: #selector(menuQuitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(quitItem)

        menu.enableMacOS27IconVisibilityRecursively()
        NativeContextMenuState.shared.isMenuOpen = true
        defer { NativeContextMenuState.shared.isMenuOpen = false }
        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuOpenMainStage() { onOpenMainStage?() }
    @objc private func menuOpenRevolver() { onOpenRevolver?() }
    @objc private func menuPinLatestToAir() { onPinLatestToAir?() }
    @objc private func menuTogglePause() { onTogglePause?() }
    @objc private func menuPause15m() { onPauseTimed?(15 * 60) }
    @objc private func menuPause1h() { onPauseTimed?(60 * 60) }
    @objc private func menuPauseAppSwitch() { onPauseUntilAppSwitch?() }
    @objc private func menuPauseIndefinitely() { onPauseTimed?(nil) }
    @objc private func menuClearClipboard() { onClearClipboard?() }
    @objc private func menuBurnNow() { onBurnNow?() }
    @objc private func menuOpenSettings() { onOpenSettings?(.general) }
    @objc private func menuQuitApp() { NSApp.terminate(nil) }

    private func capturePreviousFrontmostApp() {
        let selfBundle = Bundle.main.bundleIdentifier
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != selfBundle {
            previousFrontmostApp = front
        } else {
            previousFrontmostApp = TargetAppTracker.shared.resolvedTargetApp()
        }
    }

    private func ensurePanel() -> MenuBarPanel {
        if let existing = panel {
            return existing
        }
        let p = MenuBarPanel(
            contentRect: NSRect(x: 0, y: 0, width: 336, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false
        p.sharingType = hideInScreenSharing ? .none : .readOnly
        PasteArcWindowRegistry.shared.register(p, role: .transientOverlay)
        panel = p
        return p
    }

    private func anchoredFrame(for size: NSSize, under button: NSStatusBarButton) -> NSRect {
        var anchorRect: NSRect?
        if let btnWindow = button.window {
            let rectInWin = button.convert(button.bounds, to: nil)
            anchorRect = btnWindow.convertToScreen(rectInWin)
        }

        let anchorCenter = anchorRect.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        let screen = button.window?.screen
            ?? DisplayGeometry.screen(containingOrNearestTo: anchorCenter)
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let resolvedWidth = min(size.width, max(280, visible.width - 8))
        let resolvedHeight = min(size.height, max(220, visible.height - 8))
        let resolvedAnchor = anchorRect ?? NSRect(x: visible.maxX - resolvedWidth - 4, y: visible.maxY, width: 28, height: 22)

        // Account for transparent SwiftUI shadow padding (12pt horizontal, 8pt top)
        let desiredX = resolvedAnchor.midX - (resolvedWidth / 2.0)
        let clampedX = min(max(desiredX, visible.minX - 2), visible.maxX - resolvedWidth + 2)
        let desiredY = resolvedAnchor.minY - resolvedHeight + 2
        let clampedY = max(visible.minY, min(desiredY, visible.maxY - resolvedHeight + 4))
        return NSRect(x: round(clampedX), y: round(clampedY), width: resolvedWidth, height: resolvedHeight)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMouseMonitor = ScopedEventMonitor.global(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isVisible else { return }
            guard !NativeContextMenuState.shared.isMenuOpen else { return }
            let mouseLoc = NSEvent.mouseLocation
            if let frame = self.panel?.frame, frame.contains(mouseLoc) { return }
            self.hidePopover(restoreFocus: false)
        }

        localKeyMonitor = ScopedEventMonitor.local(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.window === self.panel, NSApp.modalWindow == nil else { return event }
            if event.keyCode == EscapeCancellationScope.escapeKeyCode {
                self.hidePopover(restoreFocus: true)
                return nil
            }
            if let handler = self.onKeyEvent, handler(event) {
                return nil
            }
            return event
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, !NativeContextMenuState.shared.isMenuOpen else { return }
                self.hidePopover(restoreFocus: false)
            }
        }
    }

    private func removeDismissMonitors() {
        globalMouseMonitor?.invalidate()
        globalMouseMonitor = nil
        localKeyMonitor?.invalidate()
        localKeyMonitor = nil
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
            resignObserver = nil
        }
    }

    // MARK: - Custom Monochrome Template Icon & Badge Typography

    private static func makeBadgeTitle(_ text: String) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        return NSAttributedString(string: text, attributes: [.font: font])
    }

    /// Monochrome template glyph (`18x18` pt, `isTemplate = true`) matching PasteArc's main app icon:
    /// precision rounded squircle die frame, centered pill top clasp, and three stacked horizontal clip bars.
    private static func makeStatusIcon(isPaused: Bool, hasActiveAir: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.labelColor.setStroke()
            NSColor.labelColor.setFill()

            // 1. Precision rounded squircle die frame (matching 02a_die_frame_mask.png)
            let frameRect = NSRect(x: 2.75, y: 1.85, width: 12.5, height: 12.5)
            let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 3.3, yRadius: 3.3)
            framePath.lineWidth = 1.55
            framePath.stroke()

            // 2. Centered pill top clasp straddling the top edge (matching 03a_clasp_body_mask.png)
            let claspRect = NSRect(x: 6.1, y: 13.15, width: 5.8, height: 2.6)
            let claspPath = NSBezierPath(roundedRect: claspRect, xRadius: 1.3, yRadius: 1.3)
            claspPath.fill()

            // 3. Three evenly stacked horizontal pill clip bars inside the die (matching 04a_clip_bar_top.png × 3)
            let barWidth: CGFloat = 6.6
            let barHeight: CGFloat = 1.45
            let barX: CGFloat = (size.width - barWidth) / 2.0
            let barYPositions: [CGFloat] = [9.85, 7.35, 4.85]
            for barY in barYPositions {
                let barRect = NSRect(x: barX, y: barY, width: barWidth, height: barHeight)
                NSBezierPath(roundedRect: barRect, xRadius: barHeight / 2.0, yRadius: barHeight / 2.0).fill()
            }

            // Subtle Air Clip presence dot (top-right corner)
            if hasActiveAir && !isPaused {
                let dotRect = NSRect(x: 14.5, y: 14.0, width: 2.8, height: 2.8)
                NSBezierPath(ovalIn: dotRect).fill()
            }

            // Crisp pause slash when capture is paused
            if isPaused {
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 2.4, y: 2.4))
                slash.line(to: NSPoint(x: 15.6, y: 15.6))
                slash.lineWidth = 1.65
                slash.lineCapStyle = .round
                slash.stroke()
            }

            return true
        }
        image.isTemplate = true
        return image
    }
}
