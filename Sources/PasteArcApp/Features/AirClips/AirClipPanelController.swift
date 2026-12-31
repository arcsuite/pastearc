import AppKit
import ImageIO
import SwiftUI
import AppCore
import CoreModels
import ContentIntelligence
import DesignSystem
import PasteDispatch
import PlatformServices
import StorageEngine

/// Native AppKit window controller for PasteArc's **Pin to Air** (Tear-Off Floating Clips).
/// - Manages borderless, non-activating, always-on-top `NSPanel` windows (`level = .floating`).
/// - **0% idle CPU**: Zero timers at rest; `.flagsChanged` Option-peek monitors are installed
///   *only* while ≥1 Air Clip is in Ghost Click-Through mode and torn down immediately otherwise.
/// - Supports smooth scroll-to-opacity, native 120Hz drag + velocity toss-to-dismiss,
///   corner resizing with visual resize cursor, double-click to close, native context menu,
///   and screen-sharing protection.
@MainActor
final class AirClipPanelController {
    private struct PanelEntry {
        let panel: AirClipPanel
        let hostView: AirClipInteractiveHostView
        var expandedSize: NSSize
    }

    static let shadowInsets = NSEdgeInsets(top: 12, left: 14, bottom: 16, right: 14)

    let core = AirClipManagerCore()
    private let displayEnv = AirClipDisplayEnvironment()
    private var entries: [UUID: PanelEntry] = [:]
    private var hideInScreenSharing: Bool = false
    private var configProvider: () -> AirClipConfiguration = { AirClipConfiguration() }
    private var isSolidProvider: () -> Bool = { false }
    private var fontScaleProvider: () -> CGFloat = { 1.0 }
    private var soundEnabledProvider: () -> Bool = { true }
    private var onCopyClip: (ClipItem) -> Void = { _ in }
    private var onPasteClip: (ClipItem) -> Void = { _ in }
    private var onRevealInMainStage: (ClipItem) -> Void = { _ in }
    private var onFeedback: (String) -> Void = { _ in }

    struct PersistedAirClipRecord: Codable, Sendable {
        let clipID: UUID
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        let isCollapsed: Bool
        let isGhostMode: Bool
        let opacity: Double
    }
    private var detectColor: (String) -> ColorValue? = { _ in nil }
    var onStateChanged: ((Int, Bool) -> Void)?

    private var globalFlagsMonitor: ScopedEventMonitor?
    private var localFlagsMonitor: ScopedEventMonitor?
    private var cascadeStep: Int = 0
    private var persistDebounceTask: Task<Void, Never>?

    func configure(
        configProvider: @escaping () -> AirClipConfiguration,
        isSolidProvider: @escaping () -> Bool,
        fontScaleProvider: @escaping () -> CGFloat,
        soundEnabledProvider: @escaping () -> Bool = { true },
        hideInScreenSharing: Bool,
        detectColor: @escaping (String) -> ColorValue?,
        onCopyClip: @escaping (ClipItem) -> Void,
        onPasteClip: @escaping (ClipItem) -> Void,
        onRevealInMainStage: @escaping (ClipItem) -> Void = { _ in },
        onFeedback: @escaping (String) -> Void,
        onStateChanged: ((Int, Bool) -> Void)? = nil
    ) {
        self.configProvider = configProvider
        self.isSolidProvider = isSolidProvider
        self.fontScaleProvider = fontScaleProvider
        self.soundEnabledProvider = soundEnabledProvider
        self.hideInScreenSharing = hideInScreenSharing
        self.detectColor = detectColor
        self.onCopyClip = onCopyClip
        self.onPasteClip = onPasteClip
        self.onRevealInMainStage = onRevealInMainStage
        self.onFeedback = onFeedback
        self.onStateChanged = onStateChanged
        syncDisplayEnvironment()
    }

    var activeCount: Int { core.activeCount }

    // MARK: - Pin / Unpin Lifecycle

    func pin(
        item: ClipItem,
        fullText: String? = nil,
        imageData: Data? = nil,
        at screenPoint: NSPoint? = nil,
        playSound: Bool = true
    ) {
        let config = configProvider()
        guard config.isEnabled else {
            onFeedback("Pin to Air is disabled in Settings")
            return
        }
        syncDisplayEnvironment()

        // Never retain duplicate multi-megabyte raw imageData inside AirClipInstance once decoded.
        let outcome = core.pin(item: item, fullText: fullText, imageData: nil, config: config)

        if let evictedID = outcome.evictedID {
            closePanel(id: evictedID, reason: .capacityEvicted, velocity: nil)
        }

        if !outcome.isNew {
            // Existing clip already floating — uncollapse if needed, bring to front, and pulse gently
            if let existingEntry = entries[outcome.instance.id] {
                if !outcome.instance.isCollapsed && existingEntry.panel.frame.height < 80 {
                    applyCollapseGeometry(id: outcome.instance.id, collapsed: false)
                }
                existingEntry.panel.orderFrontRegardless()
                pulsePanel(existingEntry.panel)
                HapticDetentEngine.scrubTick()
            }
            return
        }

        let instance = outcome.instance
        // Downsample large 4K/5K images to max 1840px Retina (matches max 920pt card width) to cut RAM ~8x.
        let decodedImage: NSImage? = (item.kind == .image) ? imageData.flatMap { Self.downsampleImage(from: $0, maxPixelSize: 1840) } : nil
        let size = initialSize(for: item, decodedImage: decodedImage)
        let origin = initialOrigin(for: size, near: screenPoint)
        let frame = NSRect(origin: origin, size: size)

        let panel = AirClipPanel(contentRect: frame)
        panel.sharingType = hideInScreenSharing ? .none : .readOnly
        panel.alphaValue = 0.0
        panel.ignoresMouseEvents = instance.shouldIgnoreMouseEvents
        panel.setAccessibilityTitle("PasteArc Air Clip: \(item.title ?? item.kind.displayName)")

        let copyAction: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.onCopyClip(instance.item)
            instance.flashCopiedPulse()
        }

        let adjustOpacityAction: @MainActor (Double) -> Void = { [weak self] delta in
            guard let self else { return }
            let prevOpacity = instance.opacity
            self.core.adjustOpacity(id: instance.id, delta: delta)
            let newOpacity = instance.opacity
            if (prevOpacity > 0.205 && newOpacity <= 0.205) || (prevOpacity < 0.995 && newOpacity >= 0.995) {
                HapticDetentEngine.boundaryStop()
            }
            self.syncPanelVisualState(id: instance.id, animated: false)
            self.scheduleDebouncedPersist()
        }

        panel.onEscapeOrCloseKey = { [weak self] in
            self?.dismiss(id: instance.id, reason: .keyboardShortcut)
        }
        panel.onCopyKey = copyAction
        panel.onToggleGhostKey = { [weak self] in
            self?.toggleGhost(id: instance.id)
        }
        panel.onToggleCollapseKey = { [weak self] in
            self?.toggleCollapse(id: instance.id)
        }
        panel.onAdjustOpacityKey = { delta in
            adjustOpacityAction(delta)
            HapticDetentEngine.scrubTick()
        }
        panel.onResetOpacityKey = { [weak self] in
            guard let self else { return }
            self.core.setOpacity(id: instance.id, value: 1.0)
            self.syncPanelVisualState(id: instance.id, animated: true)
            self.persistActiveAirClips()
            HapticDetentEngine.scrubTick()
        }

        let openURLAction: (@MainActor () -> Void)? = {
            guard item.kind == .url else { return nil }
            let trimmed = (fullText ?? item.plainTextPreview).trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
            guard let url = URL(string: candidate), url.scheme != nil else { return nil }
            return {
                NSWorkspace.shared.open(url)
                HapticDetentEngine.scrubTick()
            }
        }()

        let cardView = AirClipCardView(
            instance: instance,
            displayEnv: displayEnv,
            decodedImage: decodedImage,
            colorDetected: item.kind == .color ? detectColor(item.plainTextPreview) : nil,
            onCopy: copyAction,
            onOpenURL: openURLAction,
            onToggleGhost: { [weak self] in
                self?.toggleGhost(id: instance.id)
            },
            onToggleCollapse: { [weak self] in
                self?.toggleCollapse(id: instance.id)
            },
            onAdjustOpacity: adjustOpacityAction,
            onClose: { [weak self] in
                self?.dismiss(id: instance.id, reason: .closeButton)
            }
        )

        let hosting = NSHostingView(rootView: cardView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor

        let hostView = AirClipInteractiveHostView(frame: NSRect(origin: .zero, size: size))
        hostView.autoresizingMask = [.width, .height]
        hostView.wantsLayer = true
        hostView.layer?.backgroundColor = NSColor.clear.cgColor
        hostView.addSubview(hosting)

        hostView.canResizeProvider = { [weak instance] in
            guard let instance else { return false }
            return !instance.isCollapsed && !instance.shouldIgnoreMouseEvents
        }
        hostView.isImageProvider = { item.kind == .image }
        hostView.scrollOpacityEnabledProvider = { [weak self] in
            self?.configProvider().scrollToAdjustOpacity ?? true
        }
        hostView.scrollOpacityModeProvider = { [weak self] in
            self?.configProvider().scrollOpacityMode ?? .smartAuto
        }
        hostView.doubleClickCloseEnabledProvider = { [weak self] in
            self?.configProvider().doubleClickToClose ?? true
        }
        hostView.tossDismissEnabledProvider = { [weak self] in
            self?.configProvider().tossToDismiss ?? true
        }
        hostView.isGhostModeProvider = { [weak instance] in instance?.isGhostMode ?? false }
        hostView.isCollapsedProvider = { [weak instance] in instance?.isCollapsed ?? false }
        hostView.onScrollOpacityDelta = adjustOpacityAction
        hostView.onDoubleClickClose = { [weak self] in
            self?.dismiss(id: instance.id, reason: .doubleClick)
        }
        hostView.onTossDismiss = { [weak self] velocity in
            self?.dismiss(id: instance.id, reason: .tossGesture, velocity: velocity)
        }
        hostView.onNearDismissEdgeChanged = { [weak instance] nearEdge in
            guard let instance, instance.isNearDismissEdge != nearEdge else { return }
            instance.isNearDismissEdge = nearEdge
        }
        hostView.onDidResize = { [weak self] newSize in
            guard let self, var entry = self.entries[instance.id], !instance.isCollapsed else { return }
            entry.expandedSize = newSize
            self.entries[instance.id] = entry
            self.persistActiveAirClips()
        }
        hostView.onDidMove = { [weak self] in
            self?.persistActiveAirClips()
        }
        hostView.activeAirClipCountProvider = { [weak self] in self?.activeCount ?? 0 }
        hostView.onMenuPaste = { [weak self] in
            guard let self else { return }
            self.onPasteClip(instance.item)
            instance.flashCopiedPulse()
        }
        hostView.onMenuCopy = copyAction
        hostView.onMenuRevealInMainStage = { [weak self] in
            self?.onRevealInMainStage(instance.item)
        }
        hostView.onMenuOpenURL = openURLAction
        hostView.onMenuToggleGhost = { [weak self] in
            self?.toggleGhost(id: instance.id)
        }
        hostView.onMenuToggleCollapse = { [weak self] in
            self?.toggleCollapse(id: instance.id)
        }
        hostView.onMenuResetOpacity = { [weak self] in
            guard let self else { return }
            self.core.setOpacity(id: instance.id, value: 1.0)
            self.syncPanelVisualState(id: instance.id, animated: true)
            self.persistActiveAirClips()
            HapticDetentEngine.scrubTick()
        }
        hostView.onMenuClose = { [weak self] in
            self?.dismiss(id: instance.id, reason: .closeButton)
        }
        hostView.onMenuCloseAll = { [weak self] in
            self?.dismissAll()
        }

        panel.contentView = hostView
        entries[instance.id] = PanelEntry(panel: panel, hostView: hostView, expandedSize: size)

        // Crisp 120Hz entrance bloom
        let targetAlpha = CGFloat(instance.resolvedAlpha(ghostModeOpacity: config.ghostModeOpacity))
        let startFrame = frame.insetBy(dx: 10, dy: 8)
        panel.setFrame(startFrame, display: false)
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.08 : 0.20
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = targetAlpha
        }

        HapticDetentEngine.dragLift()
        if playSound {
            FeedbackSoundPlayer.playPinCue(enabled: soundEnabledProvider())
        }
        syncGhostFlagsMonitor()
        notifyStateChanged()
    }

    func dismiss(id: UUID, reason: AirClipDismissReason, velocity: CGPoint? = nil) {
        core.unpin(id: id)
        closePanel(id: id, reason: reason, velocity: velocity)
        syncGhostFlagsMonitor()
        notifyStateChanged()
    }

    /// Automatically closes any floating Air Clip matching a deleted or expired ephemeral secret clip ID.
    func dismissIfMatchingClipID(_ clipID: UUID, reason: AirClipDismissReason = .secretExpired) {
        let matchingIDs = core.clips.filter { $0.item.id == clipID }.map(\.id)
        guard !matchingIDs.isEmpty else { return }
        for id in matchingIDs {
            dismiss(id: id, reason: reason)
        }
    }

    func dismissAll(persistClear: Bool = true) {
        let ids = core.unpinAll()
        for id in ids {
            closePanel(id: id, reason: .closeAll, velocity: nil)
        }
        syncGhostFlagsMonitor()
        notifyStateChanged(persist: persistClear)
    }

    func toggleGhost(id: UUID) {
        let isNowGhost = core.toggleGhost(id: id)
        syncPanelVisualState(id: id, animated: true)
        syncGhostFlagsMonitor()
        notifyStateChanged()
        HapticDetentEngine.scrubTick()
        if isNowGhost {
            onFeedback("Ghost Mode On — Clicks pass through (Hold ⌥ or ⌃⌥⌘G to exit)")
        } else {
            onFeedback("Ghost Mode Off — Air Clip Interactive")
        }
    }

    func toggleAllGhost() {
        guard !core.clips.isEmpty else {
            onFeedback("No floating Air Clips active")
            return
        }
        let isNowGhost = core.toggleAllGhost()
        for clip in core.clips {
            syncPanelVisualState(id: clip.id, animated: true)
        }
        syncGhostFlagsMonitor()
        notifyStateChanged()
        HapticDetentEngine.scrubTick()
        onFeedback(isNowGhost ? "All Air Clips in Ghost Mode (Hold ⌥ to interact)" : "All Air Clips Interactive")
    }

    private static var persistedAirClipsURL: URL {
        let paths = StorageLocationResolver.activePaths()
        try? FileManager.default.createDirectory(at: paths.rootDirectory, withIntermediateDirectories: true)
        return paths.savedAirClipsURL
    }

    private func scheduleDebouncedPersist() {
        persistDebounceTask?.cancel()
        persistDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.persistActiveAirClips()
        }
    }

    private func persistActiveAirClips() {
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        let records: [PersistedAirClipRecord] = core.clips.compactMap { clip in
            guard clip.item.sensitivity != .sensitiveSecret,
                  let entry = entries[clip.id] else { return nil }
            let f = entry.panel.frame
            return PersistedAirClipRecord(
                clipID: clip.item.id,
                x: Double(f.origin.x),
                y: Double(f.origin.y),
                width: Double(entry.expandedSize.width),
                height: Double(entry.expandedSize.height),
                isCollapsed: clip.isCollapsed,
                isGhostMode: clip.isGhostMode,
                opacity: clip.opacity
            )
        }
        let dest = Self.persistedAirClipsURL
        if records.isEmpty {
            try? FileManager.default.removeItem(at: dest)
        } else if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: dest, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
        }
    }

    func persistedAirClipRecords() -> [PersistedAirClipRecord] {
        guard let data = try? Data(contentsOf: Self.persistedAirClipsURL),
              let records = try? JSONDecoder().decode([PersistedAirClipRecord].self, from: data) else {
            return []
        }
        return records
    }

    /// Restores a previously floating non-secret Air Clip at its saved position, size, opacity, collapse, and ghost state.
    func restorePersistedAirClip(
        item: ClipItem,
        fullText: String?,
        imageData: Data?,
        record: PersistedAirClipRecord
    ) {
        guard configProvider().isEnabled, item.sensitivity != .sensitiveSecret else { return }
        pin(item: item, fullText: fullText, imageData: imageData, at: NSPoint(x: record.x, y: record.y), playSound: false)
        guard let instance = core.clips.first(where: { $0.item.id == item.id }),
              var entry = entries[instance.id] else { return }

        let padW = Self.shadowInsets.left + Self.shadowInsets.right
        let padH = Self.shadowInsets.top + Self.shadowInsets.bottom
        let restoredSize = NSSize(
            width: min(920 + padW, max(170 + padW, CGFloat(record.width))),
            height: min(760 + padH, max(84 + padH, CGFloat(record.height)))
        )
        entry.expandedSize = restoredSize
        entries[instance.id] = entry

        let targetFrame = NSRect(origin: NSPoint(x: record.x, y: record.y), size: restoredSize)
        let center = NSPoint(x: targetFrame.midX, y: targetFrame.midY)
        if let vis = DisplayGeometry.screen(containingOrNearestTo: center)?.visibleFrame ?? NSScreen.main?.visibleFrame {
            let clamped = DisplayGeometry.clampedRect(targetFrame, within: vis, margin: 12)
            entry.panel.setFrame(clamped, display: true)
        } else {
            entry.panel.setFrame(targetFrame, display: true)
        }

        core.setOpacity(id: instance.id, value: record.opacity)
        if record.isGhostMode && !instance.isGhostMode {
            _ = core.toggleGhost(id: instance.id)
        }
        if record.isCollapsed && !instance.isCollapsed {
            _ = core.toggleCollapse(id: instance.id)
            applyCollapseGeometry(id: instance.id, collapsed: true)
        }
        syncPanelVisualState(id: instance.id, animated: false)
        syncGhostFlagsMonitor()
        notifyStateChanged(persist: true)
    }

    private func notifyStateChanged(persist: Bool = true) {
        if persist {
            persistActiveAirClips()
        }
        onStateChanged?(core.activeCount, core.hasGhostClips)
    }

    func toggleCollapse(id: UUID) {
        let collapsed = core.toggleCollapse(id: id)
        applyCollapseGeometry(id: id, collapsed: collapsed)
        persistActiveAirClips()
        HapticDetentEngine.scrubTick()
    }

    func updateScreenSharingProtection(_ hide: Bool) {
        hideInScreenSharing = hide
        let sharingType: NSWindow.SharingType = hide ? .none : .readOnly
        for entry in entries.values {
            entry.panel.sharingType = sharingType
        }
    }

    func refreshDisplayEnvironment() {
        syncDisplayEnvironment()
    }

    func refreshAllPanelsForConfigChange() {
        let config = configProvider()
        syncDisplayEnvironment()
        if !config.isEnabled {
            dismissAll()
            return
        }
        for clip in core.clips {
            syncPanelVisualState(id: clip.id, animated: true)
        }
    }

    private func syncDisplayEnvironment() {
        displayEnv.isSolid = isSolidProvider()
        displayEnv.fontScale = fontScaleProvider()
        displayEnv.ghostModeOpacity = configProvider().ghostModeOpacity
    }

    func reclampToVisibleScreensIfNeeded() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let minSize = NSSize(
            width: 170 + Self.shadowInsets.left + Self.shadowInsets.right,
            height: 38 + Self.shadowInsets.top + Self.shadowInsets.bottom
        )
        for entry in entries.values {
            let frame = entry.panel.frame
            let center = NSPoint(x: frame.midX, y: frame.midY)
            guard let targetScreen = DisplayGeometry.screen(containingOrNearestTo: center) ?? NSScreen.main ?? screens.first else {
                continue
            }
            let clamped = DisplayGeometry.clampedRect(frame, within: targetScreen.visibleFrame, margin: 12, minSize: minSize)
            if clamped != frame {
                entry.panel.setFrame(clamped, display: true)
            }
        }
    }

    func stop() {
        persistActiveAirClips()
        dismissAll(persistClear: false)
        removeGhostFlagsMonitor()
    }

    // MARK: - Private Geometry, Visual Sync & Zero-Idle-CPU Ghost Monitor

    private func syncPanelVisualState(id: UUID, animated: Bool) {
        guard let entry = entries[id], let instance = core.instance(for: id) else { return }
        let config = configProvider()
        let targetAlpha = CGFloat(instance.resolvedAlpha(ghostModeOpacity: config.ghostModeOpacity))
        entry.panel.ignoresMouseEvents = instance.shouldIgnoreMouseEvents
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.06 : 0.16
                entry.panel.animator().alphaValue = targetAlpha
            }
        } else {
            entry.panel.alphaValue = targetAlpha
        }
    }

    private func applyCollapseGeometry(id: UUID, collapsed: Bool) {
        guard let entry = entries[id] else { return }
        let panel = entry.panel
        let current = panel.frame
        let padW = Self.shadowInsets.left + Self.shadowInsets.right
        let padH = Self.shadowInsets.top + Self.shadowInsets.bottom
        let targetSize = collapsed ? NSSize(width: 248 + padW, height: 38 + padH) : entry.expandedSize
        // Anchor top-left corner so folding feels physically pinned to the top edge, clamped to visible screen
        let rawOrigin = NSPoint(
            x: current.origin.x,
            y: current.maxY - targetSize.height
        )
        var targetFrame = NSRect(origin: rawOrigin, size: targetSize)
        let center = NSPoint(x: current.midX, y: current.midY)
        if let vis = DisplayGeometry.screen(containingOrNearestTo: center)?.visibleFrame {
            let clamped = DisplayGeometry.clampedRect(targetFrame, within: vis, margin: 12)
            targetFrame = NSRect(x: round(clamped.origin.x), y: round(clamped.origin.y), width: clamped.width, height: clamped.height)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.08 : 0.22
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(targetFrame, display: true)
        }
    }

    private func closePanel(id: UUID, reason: AirClipDismissReason, velocity: CGPoint?) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        let panel = entry.panel
        let currentFrame = panel.frame
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        let exitFrame: NSRect
        if let vel = velocity, !reduceMotion, reason == .tossGesture {
            let dx = max(-260, min(260, vel.x * 0.14))
            let dy = max(-260, min(260, vel.y * 0.14))
            exitFrame = currentFrame.offsetBy(dx: dx, dy: dy).insetBy(dx: 14, dy: 12)
        } else {
            exitFrame = currentFrame.insetBy(dx: 12, dy: 10)
        }

        if reason == .tossGesture || reason == .doubleClick {
            HapticDetentEngine.deleteSnap()
        }
        if reason == .tossGesture || reason == .doubleClick || reason == .closeButton || reason == .keyboardShortcut {
            RevolverSoundEngine.shared.playSnapDissolve()
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = reduceMotion ? 0.07 : (reason == .tossGesture ? 0.19 : 0.16)
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(exitFrame, display: true)
            panel.animator().alphaValue = 0.0
        }, completionHandler: {
            MainActor.assumeIsolated {
                panel.clearCallbacks()
                panel.orderOut(nil)
                panel.contentView = nil
            }
        })
    }

    private func pulsePanel(_ panel: NSPanel) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let base = panel.frame
        let expanded = base.insetBy(dx: -5, dy: -4)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.10
            panel.animator().setFrame(expanded, display: true)
        }, completionHandler: {
            MainActor.assumeIsolated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.14
                    panel.animator().setFrame(base, display: true)
                }
            }
        })
    }

    private func initialSize(for item: ClipItem, decodedImage: NSImage?) -> NSSize {
        let padW = Self.shadowInsets.left + Self.shadowInsets.right
        let padH = Self.shadowInsets.top + Self.shadowInsets.bottom
        let cardSize: NSSize = {
            if item.kind == .image, let img = decodedImage, img.size.width > 0, img.size.height > 0 {
                let maxW: CGFloat = 420
                let maxH: CGFloat = 340
                let minW: CGFloat = 200
                let minH: CGFloat = 140
                let ratio = img.size.width / img.size.height
                var w = min(maxW, max(minW, img.size.width * 0.6))
                var h = w / ratio
                if h > maxH {
                    h = maxH
                    w = max(minW, h * ratio)
                } else if h < minH {
                    h = minH
                }
                return NSSize(width: round(w), height: round(h))
            }
            if item.kind == .color {
                return NSSize(width: 240, height: 150)
            }
            if item.kind == .file {
                return NSSize(width: 250, height: 150)
            }
            if item.kind == .code {
                return NSSize(width: 380, height: 240)
            }
            let charCount = item.plainTextPreview.count
            if charCount < 80 {
                return NSSize(width: 280, height: 112)
            } else if charCount < 240 {
                return NSSize(width: 330, height: 168)
            } else {
                return NSSize(width: 360, height: 230)
            }
        }()
        return NSSize(width: cardSize.width + padW, height: cardSize.height + padH)
    }

    private func initialOrigin(for size: NSSize, near screenPoint: NSPoint?) -> NSPoint {
        let mousePt = screenPoint ?? NSEvent.mouseLocation
        let vis = DisplayGeometry.activeVisibleFrame(near: mousePt) ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let rawOrigin: NSPoint
        if let pt = screenPoint {
            // Center card directly at the tear-off release point
            rawOrigin = NSPoint(x: pt.x - size.width * 0.5, y: pt.y - size.height * 0.5)
        } else {
            // Staggered top-right cascade for keyboard shortcut pins
            let step = CGFloat(cascadeStep % 5)
            cascadeStep += 1
            rawOrigin = NSPoint(
                x: vis.maxX - size.width - 28 - step * 24,
                y: vis.maxY - size.height - 32 - step * 28
            )
        }

        let clamped = DisplayGeometry.clampedRect(NSRect(origin: rawOrigin, size: size), within: vis, margin: 12)
        return NSPoint(x: round(clamped.origin.x), y: round(clamped.origin.y))
    }

    /// Zero-idle-CPU Option-key peek monitor: active ONLY when at least one Air Clip is in Ghost Mode.
    private func syncGhostFlagsMonitor() {
        if core.hasGhostClips {
            guard globalFlagsMonitor == nil else { return }
            globalFlagsMonitor = ScopedEventMonitor.global(matching: .flagsChanged) { [weak self] event in
                let isLeftMouseDown = (NSEvent.pressedMouseButtons & 1) != 0
                let allowPeek = GlobalInputArbiter.shouldAllowGhostAirOptionPeek(
                    flags: event.modifierFlags,
                    isLeftMouseDown: isLeftMouseDown,
                    isDragSessionActive: GlobalInputArbiter.shared.isDragSessionActive
                )
                self?.applyOptionPeek(allowPeek)
            }
            localFlagsMonitor = ScopedEventMonitor.local(matching: .flagsChanged) { [weak self] event in
                let isLeftMouseDown = (NSEvent.pressedMouseButtons & 1) != 0
                let allowPeek = GlobalInputArbiter.shouldAllowGhostAirOptionPeek(
                    flags: event.modifierFlags,
                    isLeftMouseDown: isLeftMouseDown,
                    isDragSessionActive: GlobalInputArbiter.shared.isDragSessionActive
                )
                self?.applyOptionPeek(allowPeek)
                return event
            }
        } else {
            removeGhostFlagsMonitor()
        }
    }

    private func applyOptionPeek(_ active: Bool) {
        guard core.setOptionPeek(active) else { return }
        for clip in core.clips where clip.isGhostMode {
            syncPanelVisualState(id: clip.id, animated: true)
        }
    }

    private static func downsampleImage(from data: Data, maxPixelSize: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return NSImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return NSImage(data: data)
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private func removeGhostFlagsMonitor() {
        globalFlagsMonitor?.invalidate()
        globalFlagsMonitor = nil
        localFlagsMonitor?.invalidate()
        localFlagsMonitor = nil
    }
}

// MARK: - Borderless Non-Activating Floating NSPanel

private final class AirClipPanel: NSPanel {
    var onEscapeOrCloseKey: (() -> Void)?
    var onCopyKey: (() -> Void)?
    var onToggleGhostKey: (() -> Void)?
    var onToggleCollapseKey: (() -> Void)?
    var onAdjustOpacityKey: ((Double) -> Void)?
    var onResetOpacityKey: (() -> Void)?

    func clearCallbacks() {
        onEscapeOrCloseKey = nil
        onCopyKey = nil
        onToggleGhostKey = nil
        onToggleCollapseKey = nil
        onAdjustOpacityKey = nil
        onResetOpacityKey = nil
    }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        PasteArcWindowRegistry.shared.register(self, role: .ambientFloating)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        // Disable AppKit's native window shadow mask (which clashes with macOS 26 .glassEffect
        // and produces a jagged dark artifact); SwiftUI renders a calibrated GPU shadow inside shadowInsets.
        hasShadow = false
        isMovableByWindowBackground = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 || (flags.contains(.command) && event.keyCode == 13) { // Esc or Cmd+W
            onEscapeOrCloseKey?()
            return
        }
        if flags.contains(.command) {
            // Use hardware virtual key codes so Air Clip shortcuts work reliably across Persian/non-Latin layouts.
            switch event.keyCode {
            case 8: // ⌘C
                onCopyKey?()
                return
            case 5: // ⌘G
                onToggleGhostKey?()
                return
            case 46: // ⌘M
                onToggleCollapseKey?()
                return
            case 24, 69: // ⌘= / ⌘+ (ANSI Equal or Keypad Plus)
                onAdjustOpacityKey?(0.10)
                return
            case 27, 78: // ⌘- (ANSI Minus or Keypad Minus)
                onAdjustOpacityKey?(-0.10)
                return
            case 29, 82: // ⌘0 (ANSI Zero or Keypad Zero)
                onResetOpacityKey?()
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }
}

// MARK: - 120Hz Interactive Host View (Scroll Opacity, Drag & Toss-to-Dismiss, Corner Resize, Double-Click Close, Context Menu)

private final class AirClipInteractiveHostView: NSView {
    var canResizeProvider: () -> Bool = { true }
    var isImageProvider: () -> Bool = { false }
    var scrollOpacityEnabledProvider: () -> Bool = { true }
    var scrollOpacityModeProvider: () -> AirScrollOpacityMode = { .smartAuto }
    var doubleClickCloseEnabledProvider: () -> Bool = { true }
    var tossDismissEnabledProvider: () -> Bool = { true }
    var isGhostModeProvider: () -> Bool = { false }
    var isCollapsedProvider: () -> Bool = { false }
    var activeAirClipCountProvider: () -> Int = { 1 }

    var onScrollOpacityDelta: (Double) -> Void = { _ in }
    var onDoubleClickClose: () -> Void = {}
    var onTossDismiss: (CGPoint) -> Void = { _ in }
    var onNearDismissEdgeChanged: (Bool) -> Void = { _ in }
    var onDidResize: (NSSize) -> Void = { _ in }
    var onDidMove: () -> Void = {}
    var onMenuPaste: () -> Void = {}
    var onMenuCopy: () -> Void = {}
    var onMenuRevealInMainStage: () -> Void = {}
    var onMenuOpenURL: (() -> Void)? = nil
    var onMenuToggleGhost: () -> Void = {}
    var onMenuToggleCollapse: () -> Void = {}
    var onMenuResetOpacity: () -> Void = {}
    var onMenuClose: () -> Void = {}
    var onMenuCloseAll: () -> Void = {}

    private enum DragMode {
        case none
        case move
        case resize
    }

    private var dragMode: DragMode = .none
    private var initialMouseScreen: NSPoint = .zero
    private var initialWindowFrame: NSRect = .zero
    private var velocitySamples: [(time: TimeInterval, pt: NSPoint)] = []

    private static let shadowInsets = AirClipPanelController.shadowInsets
    private static let resizeZoneSize: CGFloat = 18
    private static let headerStripHeight: CGFloat = 32
    private static let minWidth: CGFloat = 170 + shadowInsets.left + shadowInsets.right
    private static let minHeight: CGFloat = 84 + shadowInsets.top + shadowInsets.bottom
    private static let maxWidth: CGFloat = 920 + shadowInsets.left + shadowInsets.right
    private static let maxHeight: CGFloat = 760 + shadowInsets.top + shadowInsets.bottom
    private static let tossVelocityThreshold: CGFloat = 1350

    private var visibleCardRect: NSRect {
        NSRect(
            x: Self.shadowInsets.left,
            y: Self.shadowInsets.bottom,
            width: max(0, bounds.width - Self.shadowInsets.left - Self.shadowInsets.right),
            height: max(0, bounds.height - Self.shadowInsets.top - Self.shadowInsets.bottom)
        )
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        guard let ctxMenu = buildAirClipContextMenu() else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        NativeMenuPresenter.present(menu: ctxMenu, at: localPoint, in: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard visibleCardRect.contains(local) else { return nil }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard canResizeProvider() else { return }
        let card = visibleCardRect
        let cornerRect = NSRect(
            x: max(card.minX, card.maxX - Self.resizeZoneSize),
            y: card.minY,
            width: Self.resizeZoneSize,
            height: Self.resizeZoneSize
        )
        addCursorRect(cornerRect, cursor: .crosshair)
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    private func buildAirClipContextMenu() -> NSMenu? {
        let menu = NSMenu(title: "Air Clip")

        let pasteItem = NSMenuItem(title: "Paste into Active App", action: #selector(handleMenuPaste), keyEquivalent: "")
        pasteItem.target = self
        pasteItem.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
        menu.addItem(pasteItem)

        let copyItem = NSMenuItem(title: "Copy Clip", action: #selector(handleMenuCopy), keyEquivalent: "")
        copyItem.target = self
        copyItem.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        menu.addItem(copyItem)

        let revealItem = NSMenuItem(title: "Reveal in Main Stage", action: #selector(handleMenuRevealInMainStage), keyEquivalent: "")
        revealItem.target = self
        revealItem.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
        menu.addItem(revealItem)

        if onMenuOpenURL != nil {
            let openURLItem = NSMenuItem(title: "Open Link in Browser", action: #selector(handleMenuOpenURL), keyEquivalent: "")
            openURLItem.target = self
            openURLItem.image = NSImage(systemSymbolName: "safari", accessibilityDescription: nil)
            menu.addItem(openURLItem)
        }

        let ghostTitle = isGhostModeProvider() ? "Exit Ghost Click-Through" : "Ghost Click-Through (Hold ⌥ to Peek)"
        let ghostItem = NSMenuItem(title: ghostTitle, action: #selector(handleMenuToggleGhost), keyEquivalent: "")
        ghostItem.target = self
        ghostItem.image = NSImage(
            systemSymbolName: isGhostModeProvider() ? "eye.slash.fill" : "hand.point.up.left",
            accessibilityDescription: nil
        )
        menu.addItem(ghostItem)

        let collapseTitle = isCollapsedProvider() ? "Expand Air Clip" : "Collapse to Floating Pill"
        let collapseItem = NSMenuItem(title: collapseTitle, action: #selector(handleMenuToggleCollapse), keyEquivalent: "")
        collapseItem.target = self
        collapseItem.image = NSImage(
            systemSymbolName: isCollapsedProvider() ? "arrow.up.left.and.arrow.down.right" : "chevron.up",
            accessibilityDescription: nil
        )
        menu.addItem(collapseItem)

        let resetOpacityItem = NSMenuItem(title: "Reset Opacity to 100%", action: #selector(handleMenuResetOpacity), keyEquivalent: "")
        resetOpacityItem.target = self
        resetOpacityItem.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        menu.addItem(resetOpacityItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "Close Air Clip", action: #selector(handleMenuClose), keyEquivalent: "")
        closeItem.target = self
        closeItem.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
        menu.addItem(closeItem)

        if activeAirClipCountProvider() > 1 {
            let closeAllItem = NSMenuItem(title: "Close All Air Clips", action: #selector(handleMenuCloseAll), keyEquivalent: "")
            closeAllItem.target = self
            closeAllItem.image = NSImage(systemSymbolName: "xmark.square", accessibilityDescription: nil)
            menu.addItem(closeAllItem)
        }

        menu.enableMacOS27IconVisibilityRecursively()
        return menu
    }

    @objc private func handleMenuPaste() { onMenuPaste() }
    @objc private func handleMenuCopy() { onMenuCopy() }
    @objc private func handleMenuRevealInMainStage() { onMenuRevealInMainStage() }
    @objc private func handleMenuOpenURL() { onMenuOpenURL?() }
    @objc private func handleMenuToggleGhost() { onMenuToggleGhost() }
    @objc private func handleMenuToggleCollapse() { onMenuToggleCollapse() }
    @objc private func handleMenuResetOpacity() { onMenuResetOpacity() }
    @objc private func handleMenuClose() { onMenuClose() }
    @objc private func handleMenuCloseAll() { onMenuCloseAll() }

    private var cachedGestureVerticalOverflow: Bool?

    /// Inspects the hosted SwiftUI scroll view (if any) to determine whether the clip has vertical overflow.
    private func hasScrollableVerticalOverflow() -> Bool {
        func search(in view: NSView) -> Bool {
            if let scrollView = view as? NSScrollView,
               let docView = scrollView.documentView {
                if docView.bounds.height > scrollView.contentView.bounds.height + 2 {
                    return true
                }
            }
            for sub in view.subviews {
                if search(in: sub) { return true }
            }
            return false
        }
        return search(in: self)
    }

    override func scrollWheel(with event: NSEvent) {
        guard scrollOpacityEnabledProvider() else {
            super.scrollWheel(with: event)
            return
        }

        if event.phase == .began || event.phase == [] && event.momentumPhase == [] {
            cachedGestureVerticalOverflow = nil
        }
        defer {
            if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                cachedGestureVerticalOverflow = nil
            }
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let localPt = convert(event.locationInWindow, from: nil)
        let card = visibleCardRect
        let inTopHeaderStrip = localPt.y >= max(card.minY, card.maxY - Self.headerStripHeight)
        let mode = scrollOpacityModeProvider()

        let shouldAdjustOpacity: Bool
        switch mode {
        case .optionScrollOnly:
            shouldAdjustOpacity = flags.contains(.option) || inTopHeaderStrip
        case .smartAuto:
            if flags.contains(.shift) {
                shouldAdjustOpacity = false
            } else if flags.contains(.option) || inTopHeaderStrip || isCollapsedProvider() {
                shouldAdjustOpacity = true
            } else {
                let hasOverflow = cachedGestureVerticalOverflow ?? { () -> Bool in
                    let value = hasScrollableVerticalOverflow()
                    cachedGestureVerticalOverflow = value
                    return value
                }()
                shouldAdjustOpacity = !hasOverflow
            }
        }

        if shouldAdjustOpacity {
            // Physical upward swipe/wheel always INCREASES opacity; downward always DECREASES opacity,
            // normalized cleanly across both Natural Scrolling ON and OFF.
            let directionalY = event.isDirectionInvertedFromDevice
                ? -Double(event.scrollingDeltaY)
                : Double(event.scrollingDeltaY)
            let rawDelta: Double
            if event.hasPreciseScrollingDeltas {
                let scale = event.momentumPhase.isEmpty ? 0.0042 : 0.0014
                rawDelta = directionalY * scale
            } else {
                rawDelta = directionalY * 0.045
            }
            if abs(rawDelta) > 0.0005 {
                onScrollOpacityDelta(rawDelta)
                return
            }
        }
        super.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard let win = window else {
            super.mouseDown(with: event)
            return
        }

        let localPt = convert(event.locationInWindow, from: nil)

        // Double-clicking a collapsed pill expands it; double-clicking an expanded card closes it smoothly
        if event.clickCount == 2 {
            if isCollapsedProvider() {
                onMenuToggleCollapse()
                return
            }
            if doubleClickCloseEnabledProvider() {
                onDoubleClickClose()
                return
            }
        }

        initialMouseScreen = NSEvent.mouseLocation
        initialWindowFrame = win.frame
        velocitySamples = [(event.timestamp, initialMouseScreen)]

        // Check bottom-right corner resize zone anchored to the visible card bounds
        let card = visibleCardRect
        if canResizeProvider(),
           localPt.x >= card.maxX - Self.resizeZoneSize,
           localPt.x <= card.maxX,
           localPt.y >= card.minY,
           localPt.y <= card.minY + Self.resizeZoneSize {
            dragMode = .resize
            return
        }

        dragMode = .move
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragMode != .none, let win = window else {
            super.mouseDragged(with: event)
            return
        }

        let nowScreen = NSEvent.mouseLocation
        let dx = nowScreen.x - initialMouseScreen.x
        let dy = nowScreen.y - initialMouseScreen.y

        switch dragMode {
        case .move:
            let newOrigin = NSPoint(
                x: initialWindowFrame.origin.x + dx,
                y: initialWindowFrame.origin.y + dy
            )
            win.setFrameOrigin(newOrigin)
            let now = event.timestamp
            velocitySamples.append((now, nowScreen))
            velocitySamples.removeAll { now - $0.time > 0.08 }

            if tossDismissEnabledProvider() {
                let center = NSPoint(x: win.frame.midX, y: win.frame.midY)
                let nearEdge = DisplayGeometry.isPointNearOuterDesktopEdge(center, inset: 40)
                onNearDismissEdgeChanged(nearEdge)
            }

        case .resize:
            var newW = min(Self.maxWidth, max(Self.minWidth, initialWindowFrame.width + dx))
            var newH = min(Self.maxHeight, max(Self.minHeight, initialWindowFrame.height - dy))
            // Shift locks aspect ratio while resizing images
            if isImageProvider(), event.modifierFlags.contains(.shift), initialWindowFrame.height > 1 {
                let ratio = initialWindowFrame.width / initialWindowFrame.height
                newH = min(Self.maxHeight, max(Self.minHeight, round(newW / ratio)))
                newW = min(Self.maxWidth, max(Self.minWidth, round(newH * ratio)))
            }
            let newOriginY = initialWindowFrame.maxY - newH
            let newFrame = NSRect(x: initialWindowFrame.origin.x, y: newOriginY, width: newW, height: newH)
            win.setFrame(newFrame, display: true)

        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragMode = .none
            velocitySamples.removeAll()
            onNearDismissEdgeChanged(false)
        }
        guard let win = window else {
            super.mouseUp(with: event)
            return
        }

        if dragMode == .resize {
            onDidResize(win.frame.size)
            window?.invalidateCursorRects(for: self)
            return
        }

        if dragMode == .move {
            if tossDismissEnabledProvider() {
                let velocity = computeReleaseVelocity()
                let speed = hypot(velocity.x, velocity.y)

                let center = NSPoint(x: win.frame.midX, y: win.frame.midY)
                let pastEdge = DisplayGeometry.isPointNearOuterDesktopEdge(center, inset: 24)

                if speed >= Self.tossVelocityThreshold || (pastEdge && speed >= 260) {
                    onTossDismiss(velocity)
                    return
                }
            }
            onDidMove()
        }
    }

    private func computeReleaseVelocity() -> CGPoint {
        guard let first = velocitySamples.first, let last = velocitySamples.last else {
            return .zero
        }
        let dt = last.time - first.time
        guard dt > 0.008 else { return .zero }
        return CGPoint(
            x: (last.pt.x - first.pt.x) / dt,
            y: (last.pt.y - first.pt.y) / dt
        )
    }
}

// MARK: - AirDragHoldKey AppKit Event Matching

extension AirDragHoldKey {
    /// Zero-idle-CPU check whether the configured hold key is currently pressed during an external drag.
    func matchesDrag(flags: NSEvent.ModifierFlags) -> Bool {
        let clean = flags.intersection([.control, .shift, .option, .command])
        switch self {
        case .control:
            return clean == .control
        case .shift:
            return clean == .shift
        case .controlShift:
            return clean == [.control, .shift]
        case .aKey:
            // Virtual keyCode 0 = ANSI 'A' (physical key position, layout-independent)
            return CGEventSource.keyState(.combinedSessionState, key: 0)
        case .disabled:
            return false
        }
    }

    /// Matches a quick modifier+click inside Revolver or PasteArc Main Stage to immediately Pin to Air.
    func matchesTap(flags: NSEvent.ModifierFlags) -> Bool {
        let clean = flags.intersection([.control, .shift, .option, .command])
        switch self {
        case .control:
            return false // Reserve Control+Click for macOS standard context menu
        case .shift:
            return false // Reserve Shift+Click in Revolver/Stage for Paste as Plain Text
        case .controlShift:
            return clean == [.control, .shift]
        case .aKey:
            return CGEventSource.keyState(.combinedSessionState, key: 0)
        case .disabled:
            return false
        }
    }
}
