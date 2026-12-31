import AppKit
import Carbon
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices

/// Non-activating floating panel for the Burn Copy Liquid Glass HUD pill.
/// Accepts direct click on the "Burn" button without ever stealing focus from the user's active app.
private final class BurnCopyHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Observable
final class BurnCopyHUDViewModel {
    enum Mode: Equatable {
        case armed
        case burned
        case notice(String)
    }

    var mode: Mode = .armed
    var remainingSeconds: Int = BurnCopyPolicy.defaultTimeoutSeconds
    var progress: Double = 1.0
    var isSolid: Bool = false
    var fontScale: CGFloat = 1.0
    var isVisible: Bool = false
    var burnBurstToken: Int = 0
    var burnBurstStartedAt: Date? = nil
}

/// Zero-leakage, zero-idle-CPU controller for **Burn Copy** (One-Time Copy & Paste).
/// - Synthesizes a clean `.privateState` `⌘C` directly to the frontmost app PID.
/// - Suppresses `PasteboardMonitor` capture via `changeCount` ring (never mutates `isCapturePaused`).
/// - Tags `NSPasteboard.general` with `org.nspasteboard.TransientType` + `org.nspasteboard.ConcealedType`
///   via `addTypes` so rich formats stay intact while Universal Clipboard & other tools ignore it.
/// - Installs a temporary global `keyDown` monitor + lightweight countdown timer ONLY while armed (0% idle CPU).
/// - Automatically wipes `NSPasteboard.general` after a single paste (`⌘V` / `⌥⇧⌘V`), manual Burn, Escape,
///   backup timeout (30/45/60s), or system Sleep/Lock/Quit—and ONLY if `changeCount` still matches.
@MainActor
public final class BurnCopyController {
    private var stateMachine = BurnCopySessionStateMachine()
    private var capturePollTask: Task<Void, Never>?
    private var burnDelayTask: Task<Void, Never>?
    private var hudAutoDismissTask: Task<Void, Never>?
    private var pasteMonitor: ScopedEventMonitor?
    private var countdownTimer: Timer?
    private var hudPanel: BurnCopyHUDPanel?
    private let hudViewModel = BurnCopyHUDViewModel()

    // Configuration & coordination hooks injected by PasteArcApp
    private var isEnabledProvider: (() -> Bool)?
    private var timeoutSecondsProvider: (() -> Int)?
    private var isSolidProvider: (() -> Bool)?
    private var fontScaleProvider: (() -> CGFloat)?
    private var hideInScreenSharingProvider: (() -> Bool)?
    private var isAnySurfaceVisibleProvider: (() -> Bool)?
    private var soundEnabledProvider: (() -> Bool)?
    private var onWillArm: (() -> Void)?
    private var onStateChanged: ((Bool, Int) -> Void)?
    private var onMissingAccessibility: (() -> Void)?

    public init() {}

    public var isArmed: Bool {
        stateMachine.isArmed
    }

    public func configure(
        isEnabledProvider: @escaping @MainActor () -> Bool,
        timeoutSecondsProvider: @escaping @MainActor () -> Int,
        isSolidProvider: @escaping @MainActor () -> Bool,
        fontScaleProvider: @escaping @MainActor () -> CGFloat,
        hideInScreenSharingProvider: @escaping @MainActor () -> Bool,
        isAnySurfaceVisibleProvider: @escaping @MainActor () -> Bool,
        soundEnabledProvider: @escaping @MainActor () -> Bool = { true },
        onWillArm: (@MainActor () -> Void)? = nil,
        onStateChanged: (@MainActor (Bool, Int) -> Void)? = nil,
        onMissingAccessibility: (@MainActor () -> Void)? = nil
    ) {
        self.isEnabledProvider = isEnabledProvider
        self.timeoutSecondsProvider = timeoutSecondsProvider
        self.isSolidProvider = isSolidProvider
        self.fontScaleProvider = fontScaleProvider
        self.hideInScreenSharingProvider = hideInScreenSharingProvider
        self.isAnySurfaceVisibleProvider = isAnySurfaceVisibleProvider
        self.soundEnabledProvider = soundEnabledProvider
        self.onWillArm = onWillArm
        self.onStateChanged = onStateChanged
        self.onMissingAccessibility = onMissingAccessibility
    }

    /// Queried by `PasteboardMonitor` before reading any bytes from `NSPasteboard`.
    public func shouldSuppressClipboardCapture(changeCount: Int) -> Bool {
        stateMachine.shouldSuppressHistoryCapture(changeCount: changeCount)
    }

    public func refreshConfiguration() {
        guard isEnabledProvider?() == true else {
            burnImmediately(showBurnedHUD: false)
            return
        }
        hudViewModel.isSolid = isSolidProvider?() ?? false
        hudViewModel.fontScale = fontScaleProvider?() ?? 1.0
    }

    public func updateScreenSharingProtection(_ hide: Bool) {
        hudPanel?.sharingType = hide ? .none : .readOnly
    }

    public func updateDisplayEnvironment() {
        hudViewModel.isSolid = isSolidProvider?() ?? false
        hudViewModel.fontScale = fontScaleProvider?() ?? 1.0
        repositionHUDIfVisible()
    }

    public func reclampForScreenParametersChanged() {
        repositionHUDIfVisible()
    }

    /// Immediately wipes any armed Burn Copy clipboard on system Sleep, Lock, or App Quit.
    public func handleSystemSleepLockOrQuit() {
        burnImmediately(showBurnedHUD: false)
    }

    /// Cancels an armed Burn Copy without wiping the clipboard (e.g., when Finder Cut takes over).
    public func cancelWithoutWiping() {
        teardownActiveMonitoring()
        let wasArmed = stateMachine.isArmed
        stateMachine.cancelWithoutWiping()
        if wasArmed {
            notifyStateChanged()
        }
        hideHUD(immediate: true)
    }

    public func dismissHUDForActiveSurface() {
        hideHUD(immediate: true)
    }

    public func restoreHUDIfActiveAfterSurfaceDismiss() {
        guard stateMachine.isArmed, isEnabledProvider?() == true else { return }
        if stateMachine.invalidateIfPasteboardChanged(currentChangeCount: NSPasteboard.general.changeCount) {
            teardownActiveMonitoring()
            notifyStateChanged()
            return
        }
        if stateMachine.invalidateIfExpired() {
            burnImmediately(showBurnedHUD: false)
            return
        }
        showArmedHUD()
    }

    public func stop() {
        burnImmediately(showBurnedHUD: false)
        hudPanel?.close()
        hudPanel = nil
    }

    // MARK: - Trigger Burn Copy (`⌃⌥⌘C`)

    public func triggerBurnCopy() {
        guard isEnabledProvider?() == true else { return }

        // Direct build requires Accessibility to dispatch synthetic ⌘C cleanly to target app
        if AccessibilityPermissionHelper.isDirectBuild && !AccessibilityPermissionHelper.isAccessibilityGranted {
            onMissingAccessibility?()
            return
        }

        // Mutual exclusion with Finder Cut
        onWillArm?()

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.bundleIdentifier != Bundle.main.bundleIdentifier else {
            showNoticeHUD(L10n.tr("Select content in another app first"))
            return
        }

        // Cancel any prior pending Burn Copy polling/monitoring cleanly
        teardownActiveMonitoring()
        let baseline = NSPasteboard.general.changeCount
        stateMachine.beginCapture(baselineChangeCount: baseline)

        // Dispatch clean `.privateState` ⌘C directly to target PID so held ⌃⌥ keys never leak
        postCleanCommandC(to: frontApp.processIdentifier)

        capturePollTask = Task { @MainActor [weak self] in
            for delayMs in [15, 25, 40, 60, 100, 140, 200] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self else { return }
                let rawCount = NSPasteboard.general.changeCount
                guard rawCount != baseline else { continue }

                // Record raw count BEFORE adding transient/concealed markers so PasteboardMonitor never reads it
                self.stateMachine.recordSuppressedChangeCount(rawCount)

                // Add transient + concealed markers via PasteboardCoordinator without clearing rich formats (RTF, HTML, PNG, etc.)
                PasteboardCoordinator.shared.addTransientConcealedMarkers(BurnCopyPolicy.transientPasteboardTypes)

                let finalCount = NSPasteboard.general.changeCount
                let timeout = BurnCopyPolicy.clampTimeoutSeconds(self.timeoutSecondsProvider?() ?? BurnCopyPolicy.defaultTimeoutSeconds)

                guard self.stateMachine.confirmCaptured(
                    rawCapturedChangeCount: rawCount,
                    finalTaggedChangeCount: finalCount,
                    timeoutSeconds: timeout
                ) else {
                    return
                }

                HapticDetentEngine.stampConfirm()
                FeedbackSoundPlayer.playPinCue(enabled: self.soundEnabledProvider?() ?? false)
                self.installActiveMonitoring()
                self.notifyStateChanged()
                self.showArmedHUD()
                return
            }

            guard let self, !Task.isCancelled else { return }
            self.stateMachine.finishAwaitingWithoutCapture()
            self.notifyStateChanged()
            self.showNoticeHUD(L10n.tr("Nothing selected to burn"))
        }
    }

    /// Manually burns the armed Burn Copy payload right now (from HUD button, Menu Bar, Escape, or timeout).
    public func burnImmediately(showBurnedHUD: Bool = true) {
        teardownActiveMonitoring()
        let currentCount = PasteboardCoordinator.shared.changeCount
        let shouldClear = stateMachine.burnImmediately(currentChangeCount: currentCount)
        if shouldClear {
            PasteboardCoordinator.shared.clear()
        }
        notifyStateChanged()
        if showBurnedHUD && shouldClear {
            HapticDetentEngine.deleteSnap()
            RevolverSoundEngine.shared.playSnapDissolve()
            showBurnedConfirmationHUD()
        } else {
            hideHUD(immediate: true)
        }
    }

    // MARK: - Zero-Idle-CPU Active Monitoring (Installed ONLY While Armed)

    private func installActiveMonitoring() {
        teardownActiveMonitoring()
        guard stateMachine.isArmed else { return }

        pasteMonitor = ScopedEventMonitor.global(matching: .keyDown) { [weak self] event in
            guard let self else { return }
            self.handleObservedKeyDown(event)
        }

        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleCountdownTick()
            }
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func teardownActiveMonitoring() {
        capturePollTask?.cancel()
        capturePollTask = nil
        burnDelayTask?.cancel()
        burnDelayTask = nil
        pasteMonitor?.invalidate()
        pasteMonitor = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
    }

    private func handleObservedKeyDown(_ event: NSEvent) {
        guard stateMachine.isArmed else { return }
        guard !PasteArcSyntheticEvent.isPasteArcSynthetic(event.cgEvent) else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let surfaceVisible = isAnySurfaceVisibleProvider?() ?? false

        // Escape cancels & burns immediately when no PasteArc overlay is visible
        if Int64(event.keyCode) == BurnCopyPolicy.keyCodeEscape && mods.isEmpty {
            if BurnCopyPolicy.shouldCancelOnEscape(isArmed: stateMachine.isArmed, isAnyPasteArcSurfaceVisible: surfaceVisible) {
                burnImmediately(showBurnedHUD: true)
            }
            return
        }

        guard BurnCopyPolicy.isPasteKeyEvent(
            keyCode: Int64(event.keyCode),
            hasCommand: mods.contains(.command),
            hasControl: mods.contains(.control),
            hasOption: mods.contains(.option),
            hasShift: mods.contains(.shift)
        ) else {
            return
        }

        let currentCount = NSPasteboard.general.changeCount
        if stateMachine.invalidateIfPasteboardChanged(currentChangeCount: currentCount) {
            teardownActiveMonitoring()
            notifyStateChanged()
            hideHUD(immediate: false)
            return
        }

        guard BurnCopyPolicy.shouldBurnOnPaste(
            isEnabled: isEnabledProvider?() ?? true,
            isArmed: stateMachine.isArmed,
            isAnyPasteArcSurfaceVisible: surfaceVisible,
            currentChangeCount: currentCount,
            armedChangeCount: stateMachine.activeChangeCount
        ) else {
            return
        }

        guard stateMachine.beginBurnOnPaste(currentChangeCount: currentCount) else { return }
        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let settleMs = BurnCopyPolicy.pasteSettleDelayMs(forBundleID: frontBundleID)

        // Stop active event monitor & countdown immediately so second ⌘V cannot re-trigger
        pasteMonitor?.invalidate()
        pasteMonitor = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        notifyStateChanged()

        burnDelayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(settleMs))
            guard !Task.isCancelled, let self else { return }
            let nowCount = PasteboardCoordinator.shared.changeCount
            if self.stateMachine.finishBurn(currentChangeCount: nowCount) {
                PasteboardCoordinator.shared.clear()
                HapticDetentEngine.deleteSnap()
                RevolverSoundEngine.shared.playSnapDissolve()
                self.showBurnedConfirmationHUD()
            } else {
                self.hideHUD(immediate: false)
            }
            self.notifyStateChanged()
        }
    }

    private func handleCountdownTick() {
        guard stateMachine.isArmed else {
            teardownActiveMonitoring()
            return
        }
        let currentCount = NSPasteboard.general.changeCount
        if stateMachine.invalidateIfPasteboardChanged(currentChangeCount: currentCount) {
            teardownActiveMonitoring()
            notifyStateChanged()
            hideHUD(immediate: false)
            return
        }
        if stateMachine.invalidateIfExpired() {
            teardownActiveMonitoring()
            if currentCount == PasteboardCoordinator.shared.changeCount {
                PasteboardCoordinator.shared.clear()
            }
            notifyStateChanged()
            HapticDetentEngine.deleteSnap()
            RevolverSoundEngine.shared.playSnapDissolve()
            showBurnedConfirmationHUD()
            return
        }

        let secs = Int(ceil(stateMachine.remainingSeconds()))
        hudViewModel.remainingSeconds = secs
        hudViewModel.progress = stateMachine.remainingProgress()
        onStateChanged?(true, secs)
    }

    private func notifyStateChanged() {
        let armed = stateMachine.isArmed
        let secs = armed ? Int(ceil(stateMachine.remainingSeconds())) : 0
        onStateChanged?(armed, secs)
    }

    // MARK: - Clean Synthetic ⌘C Dispatch

    private func postCleanCommandC(to pid: pid_t) {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(BurnCopyPolicy.keyCodeC), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(BurnCopyPolicy.keyCodeC), keyDown: false) else {
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        PasteArcSyntheticEvent.stamp(down)
        PasteArcSyntheticEvent.stamp(up)
        down.postToPid(pid)
        up.postToPid(pid)
    }

    // MARK: - Amber Flame Liquid Glass HUD (Dynamic Morph + Golden Ember Dissolve, Zero Text Preview)

    private static let hudStageSize = CGSize(width: 420, height: 120)

    private func hudOrigin() -> CGPoint {
        let mousePoint = NSEvent.mouseLocation
        let screenFrame = DisplayGeometry.activeVisibleFrame(near: mousePoint)
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let topCenter = FinderCutHUDLayout.origin(in: screenFrame, panelSize: Self.hudStageSize, position: .topCenter)
        return CGPoint(x: topCenter.x, y: min(screenFrame.maxY - Self.hudStageSize.height, topCenter.y + 22))
    }

    private func repositionHUDIfVisible() {
        guard let panel = hudPanel, panel.isVisible else { return }
        let origin = hudOrigin()
        panel.setFrame(NSRect(origin: origin, size: Self.hudStageSize), display: true, animate: false)
    }

    private func showArmedHUD() {
        hudAutoDismissTask?.cancel()
        hudViewModel.burnBurstStartedAt = nil
        hudViewModel.mode = .armed
        hudViewModel.remainingSeconds = Int(ceil(stateMachine.remainingSeconds()))
        hudViewModel.progress = stateMachine.remainingProgress()
        hudViewModel.isSolid = isSolidProvider?() ?? false
        hudViewModel.fontScale = fontScaleProvider?() ?? 1.0
        presentPanel(interactive: true, autoHideAfter: nil)
    }

    private func showBurnedConfirmationHUD() {
        hudAutoDismissTask?.cancel()
        hudViewModel.mode = .burned
        hudViewModel.progress = 0
        hudViewModel.isSolid = isSolidProvider?() ?? false
        hudViewModel.fontScale = fontScaleProvider?() ?? 1.0
        hudViewModel.burnBurstStartedAt = Date()
        hudViewModel.burnBurstToken &+= 1
        presentPanel(interactive: false, autoHideAfter: 0.92)
    }

    private func showNoticeHUD(_ message: String) {
        hudAutoDismissTask?.cancel()
        hudViewModel.burnBurstStartedAt = nil
        hudViewModel.mode = .notice(message)
        hudViewModel.isSolid = isSolidProvider?() ?? false
        hudViewModel.fontScale = fontScaleProvider?() ?? 1.0
        presentPanel(interactive: false, autoHideAfter: 1.45)
    }

    private func presentPanel(interactive: Bool, autoHideAfter seconds: Double?) {
        let panel = hudPanel ?? createHUDPanel()
        panel.sharingType = (hideInScreenSharingProvider?() == true) ? .none : .readOnly
        panel.ignoresMouseEvents = !interactive
        if !panel.isVisible {
            let origin = hudOrigin()
            panel.setFrame(NSRect(origin: origin, size: Self.hudStageSize), display: true, animate: false)
        }
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
        hudViewModel.isVisible = true
        self.hudPanel = panel

        if let seconds {
            hudAutoDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self else { return }
                self.hideHUD(immediate: false)
            }
        }
    }

    private func hideHUD(immediate: Bool) {
        hudAutoDismissTask?.cancel()
        hudAutoDismissTask = nil
        hudViewModel.isVisible = false
        guard let panel = hudPanel, panel.isVisible else {
            hudPanel?.contentView = nil
            hudPanel = nil
            return
        }
        panel.ignoresMouseEvents = true
        if immediate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            hudViewModel.burnBurstStartedAt = nil
            panel.orderOut(nil)
            panel.contentView = nil
            hudPanel = nil
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.24
                panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.hudViewModel.isVisible else { return }
                    self.hudViewModel.burnBurstStartedAt = nil
                    self.hudPanel?.orderOut(nil)
                    self.hudPanel?.contentView = nil
                    self.hudPanel = nil
                }
            })
        }
    }

    private func createHUDPanel() -> BurnCopyHUDPanel {
        let panel = BurnCopyHUDPanel(
            contentRect: NSRect(origin: .zero, size: Self.hudStageSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = false
        panel.isMovable = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: BurnCopyMicroHUDView(model: hudViewModel, onBurnNow: { [weak self] in
            self?.burnImmediately(showBurnedHUD: true)
        }))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        PasteArcWindowRegistry.shared.register(panel, role: .ambientFloating)
        return panel
    }
}

/// Deterministic, zero-allocation golden-amber ember seeds (52 lightweight motes; 0% idle CPU).
private struct BurnEmberSeed: Sendable {
    let originX: Double
    let originY: Double
    let delay: Double
    let driftX: Double
    let riseY: Double
    let swirlFreq: Double
    let swirlAmp: Double
    let phase: Double
    let size: Double
    let tier: UInt8
}

private enum BurnEmberBank {
    static let seeds: [BurnEmberSeed] = { () -> [BurnEmberSeed] in
        var s: UInt64 = 0x4255524E434F5059
        func nextUnit() -> Double {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return Double((s >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
        }
        return (0..<52).map { i in
            let ox = nextUnit()
            let oy = nextUnit()
            let tier: UInt8 = (i % 5 == 0) ? 2 : (i % 2 == 0 ? 1 : 0)
            return BurnEmberSeed(
                originX: ox,
                originY: oy,
                delay: ox * 0.14 + nextUnit() * 0.06,
                driftX: (ox - 0.35) * 74.0 + (nextUnit() - 0.3) * 32.0,
                riseY: -(20.0 + nextUnit() * 44.0),
                swirlFreq: 1.5 + nextUnit() * 2.4,
                swirlAmp: 3.0 + nextUnit() * 6.5,
                phase: nextUnit() * 2.0 * .pi,
                size: tier == 2 ? (1.6 + nextUnit() * 1.4) : (tier == 1 ? (1.2 + nextUnit() * 1.2) : (0.95 + nextUnit() * 0.9)),
                tier: tier
            )
        }
    }()
}

/// Ultra-lightweight 0.68s golden-amber ember & warm-ash burst (mounted ONLY while burning; 0% idle CPU).
private struct BurnEmberBurstLayer: View {
    let startedAt: Date?
    let isDark: Bool

    var body: some View {
        if let start = startedAt {
            TimelineView(.animation) { timeline in
                let elapsed = max(0, timeline.date.timeIntervalSince(start))
                let duration = 0.68
                let t = min(1.0, elapsed / duration)
                if t < 0.995 {
                    Canvas { ctx, size in
                        let pillW: Double = 230
                        let pillH: Double = 40
                        let baseX = (size.width - pillW) * 0.5
                        let baseY = (size.height - pillH) * 0.5 + 8

                        var ashPath = Path()
                        var amberPath = Path()
                        var goldPath = Path()

                        for p in BurnEmberBank.seeds {
                            let localT = (t - p.delay) / max(0.25, 1.0 - p.delay)
                            guard localT > 0.005 && localT < 0.995 else { continue }
                            let ease = 1.0 - pow(1.0 - localT, 2.1)
                            let alpha = min(1.0, localT * 5.5) * pow(1.0 - localT, 1.45)
                            guard alpha > 0.06 else { continue }

                            let curl = sin(localT * p.swirlFreq * .pi + p.phase) * p.swirlAmp * localT
                            let px = baseX + p.originX * pillW + p.driftX * ease + curl
                            let py = baseY + p.originY * pillH + p.riseY * ease - (localT * localT * 10.0)
                            let r = max(0.65, p.size * (1.0 - localT * 0.48))
                            let rect = CGRect(x: px - r * 0.5, y: py - r * 0.5, width: r, height: r)

                            switch p.tier {
                            case 2: goldPath.addEllipse(in: rect)
                            case 1: amberPath.addEllipse(in: rect)
                            default: ashPath.addEllipse(in: rect)
                            }
                        }

                        let globalFade = pow(1.0 - t, 0.72)
                        let ashTone: Color = isDark ? Color(white: 0.78) : Color(white: 0.42)
                        if !ashPath.isEmpty {
                            ctx.fill(ashPath, with: .color(ashTone.opacity(0.42 * globalFade)))
                        }
                        if !amberPath.isEmpty {
                            ctx.fill(amberPath, with: .color(Color(red: 1.0, green: 0.52, blue: 0.08).opacity(0.86 * globalFade)))
                        }
                        if !goldPath.isEmpty {
                            ctx.fill(goldPath, with: .color(Color(red: 1.0, green: 0.84, blue: 0.28).opacity(0.95 * globalFade)))
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Compact amber-flame Liquid Glass HUD pill for Burn Copy with fluid Dynamic Island morph
/// and a lightweight golden-amber ember dissolve when burned. Never displays copied text.
private struct BurnCopyMicroHUDView: View {
    @Bindable var model: BurnCopyHUDViewModel
    let onBurnNow: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var useSolid: Bool { model.isSolid || reduceTransparency }

    private var accentColor: Color {
        switch model.mode {
        case .armed:
            return Color(nsColor: .systemOrange)
        case .burned:
            return Color(red: 1.0, green: 0.62, blue: 0.14)
        case .notice:
            return Color(nsColor: .systemBlue)
        }
    }

    var body: some View {
        let scale = min(max(model.fontScale, 0.92), 1.12)
        let accent = accentColor
        let isBurned = (model.mode == .burned)

        ZStack {
            if !reduceMotion, let burstStart = model.burnBurstStartedAt {
                BurnEmberBurstLayer(startedAt: burstStart, isDark: colorScheme == .dark)
                    .id(model.burnBurstToken)
            }

            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .stroke(accent.opacity(isBurned ? 0.32 : 0.22), lineWidth: 2.0)
                        .frame(width: 26, height: 26)

                    if model.mode == .armed {
                        Circle()
                            .trim(from: 0, to: model.progress)
                            .stroke(accent, style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 26, height: 26)
                            .animation(.linear(duration: 0.25), value: model.progress)
                    }

                    Image(systemName: iconName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isBurned ? Color(red: 1.0, green: 0.72, blue: 0.22) : accent)
                        .contentTransition(.symbolEffect(.replace))
                }

                switch model.mode {
                case .armed:
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.tr("Burn Copy · 1 paste left"))
                            .font(.system(size: 11.5 * scale, weight: .semibold))
                            .foregroundStyle(ColorTokens.primaryText)
                            .lineLimit(1)
                        Text("\(model.remainingSeconds)s · Esc")
                            .font(.system(size: 9.8 * scale, weight: .medium, design: .monospaced))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))

                    Button(action: onBurnNow) {
                        Text(L10n.tr("Burn"))
                            .font(.system(size: 10.5 * scale, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 22)
                            .background(
                                LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.56, blue: 0.10), Color(nsColor: .systemOrange)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .clipShape(Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help(L10n.tr("Clear clipboard immediately"))
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))

                case .burned:
                    Text(L10n.tr("Burned"))
                        .font(.system(size: 12 * scale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .padding(.trailing, 4)
                        .transition(.opacity.combined(with: .scale(scale: 0.90)))

                case .notice(let message):
                    Text(message)
                        .font(.system(size: 11.5 * scale, weight: .medium))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .padding(.trailing, 4)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .fixedSize(horizontal: true, vertical: true)
            .modifier(BurnCopyPillSurfaceModifier(useSolid: useSolid, isBurned: isBurned, colorScheme: colorScheme))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                (isBurned ? Color(red: 1.0, green: 0.78, blue: 0.25) : accent).opacity(isBurned ? 0.78 : 0.58),
                                colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: isBurned ? 1.2 : 1.0
                    )
            )
            .shadow(
                color: isBurned
                    ? Color(red: 1.0, green: 0.58, blue: 0.10).opacity(colorScheme == .dark ? 0.34 : 0.22)
                    : Color.black.opacity(colorScheme == .dark ? 0.30 : 0.13),
                radius: isBurned ? 14 : 10,
                y: 3
            )
            .scaleEffect(model.isVisible ? 1.0 : 0.88)
            .offset(y: model.isVisible ? 8 : -2)
            .opacity(model.isVisible ? 1.0 : 0.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.34, dampingFraction: 0.78),
                value: model.mode
            )
            .animation(
                reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.26, dampingFraction: 0.80),
                value: model.isVisible
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var iconName: String {
        switch model.mode {
        case .armed: return "flame.fill"
        case .burned: return "smoke.fill"
        case .notice: return "info.circle.fill"
        }
    }
}

private struct BurnCopyPillSurfaceModifier: ViewModifier {
    let useSolid: Bool
    let isBurned: Bool
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if useSolid {
            content
                .background(Capsule(style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
                .clipShape(Capsule(style: .continuous))
        } else if #available(macOS 26.0, *) {
            let tint = isBurned
                ? Color(red: 1.0, green: 0.58, blue: 0.12).opacity(colorScheme == .dark ? 0.24 : 0.18)
                : (colorScheme == .dark ? Color(nsColor: .windowBackgroundColor).opacity(0.66) : Color.white.opacity(0.76))
            content
                .clipShape(Capsule(style: .continuous))
                .glassEffect(.regular.tint(tint), in: Capsule(style: .continuous))
        } else {
            content
                .background(
                    Capsule(style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            Capsule(style: .continuous)
                                .fill(
                                    isBurned
                                        ? Color(red: 1.0, green: 0.58, blue: 0.12).opacity(colorScheme == .dark ? 0.16 : 0.12)
                                        : (colorScheme == .dark ? Color.black.opacity(0.28) : Color.white.opacity(0.45))
                                )
                        )
                )
                .clipShape(Capsule(style: .continuous))
        }
    }
}
