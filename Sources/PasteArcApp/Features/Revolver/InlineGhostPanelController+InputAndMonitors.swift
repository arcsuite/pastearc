import AppKit
import CoreGraphics
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices


/// Dedicated SRP extension for `InlineGhostPanelController` calm scroll physics,
/// scoped CGEventTap navigation, local keyboard fallback, and outside-click monitors.
@MainActor
extension InlineGhostPanelController {
    func cancelScrollSettle() {
        scrollSettleTask?.cancel()
        scrollSettleTask = nil
    }

    func settleScrollDetent(animated: Bool = true, resetBoundaryLatch: Bool = true) {
        cancelScrollSettle()
        scrollAccumulator = 0
        if resetBoundaryLatch {
            hasFiredBoundaryThisGesture = false
        }
        guard session.scrollFraction != 0 else { return }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            withAnimation(.spring(response: 0.18, dampingFraction: 0.86)) {
                session.scrollFraction = 0
            }
        } else {
            session.scrollFraction = 0
        }
    }

    private func scheduleScrollSettle(delayMs: Int) {
        cancelScrollSettle()
        scrollSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.isVisible else { return }
            self.settleScrollDetent(animated: true, resetBoundaryLatch: true)
        }
    }

    func handleScrollEvent(_ event: NSEvent) {
        guard isVisible, session.isAppeared, !session.isStamping, !session.items.isEmpty else { return }

        // Deduplicate identical scroll events if both local and global monitors observe the same timestamp.
        if event.timestamp > 0, abs(event.timestamp - lastHandledScrollTimestamp) < 0.0005 {
            return
        }
        lastHandledScrollTimestamp = event.timestamp

        let elapsedSinceShow = Date().timeIntervalSince(lastShownAt)
        let isMomentumPhase = !event.momentumPhase.isEmpty
        let isActiveGesturePhase = !event.phase.isEmpty

        if RevolverScrollPolicy.shouldIgnoreResidualMomentum(
            isMomentumPhase: isMomentumPhase,
            isActiveGesturePhase: isActiveGesturePhase,
            elapsedSinceShow: elapsedSinceShow
        ) {
            return
        }

        // Reset residual trackpad/mouse accumulator immediately when switching scroll devices.
        let isPrecise = event.hasPreciseScrollingDeltas
        if let prevPrecise = lastScrollWasPrecise, prevPrecise != isPrecise {
            settleScrollDetent(animated: false, resetBoundaryLatch: true)
        }
        lastScrollWasPrecise = isPrecise

        if event.phase == .began {
            cancelScrollSettle()
            hasFiredBoundaryThisGesture = false
        }

        if !isPrecise {
            guard abs(event.scrollingDeltaY) > 0.01 else { return }
            settleScrollDetent(animated: false, resetBoundaryLatch: false)
            let rawStep = event.scrollingDeltaY > 0 ? -1 : 1
            let stepDelta = event.isDirectionInvertedFromDevice ? -rawStep : rawStep
            _ = session.step(by: stepDelta)
            return
        }

        if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended || event.momentumPhase == .cancelled {
            let endedMomentum = (event.momentumPhase == .ended || event.momentumPhase == .cancelled)
            settleScrollDetent(animated: true, resetBoundaryLatch: endedMomentum)
            return
        }

        let rawDelta = event.scrollingDeltaY
        let clampedDelta = isMomentumPhase ? min(max(rawDelta, -22), 22) : min(max(rawDelta, -48), 48)
        let scrollDir = -clampedDelta // >0 means moving toward end (next), <0 means moving toward start (prev)

        let atTopWall = (session.activeIndex == 0 && scrollDir < 0)
        let atBottomWall = (session.activeIndex >= session.items.count - 1 && scrollDir > 0)

        // If we are already resting against a boundary wall, absorb residual momentum silently after a single stop thud.
        if atTopWall || atBottomWall {
            scrollAccumulator = 0
            if !hasFiredBoundaryThisGesture && abs(scrollDir) >= 3.0 {
                hasFiredBoundaryThisGesture = true
                HapticDetentEngine.boundaryStop()
                RevolverSoundEngine.shared.playBoundaryStop()
            }
            let now = ProcessInfo.processInfo.systemUptime
            let rubber = min(max(scrollDir / 140.0, -0.14), 0.14)
            let targetRubber = isMomentumPhase ? (rubber * 0.45) : rubber
            if (now - lastScrollFractionCommitTime) >= 0.015, abs(session.scrollFraction - targetRubber) > 0.004 {
                lastScrollFractionCommitTime = now
                session.scrollFraction = targetRubber
            }
            scheduleScrollSettle(delayMs: isMomentumPhase ? 110 : 140)
            return
        }

        // Moving away from a wall immediately unlatches boundary feedback.
        hasFiredBoundaryThisGesture = false
        scrollAccumulator += scrollDir

        let pixelsPerChamber: CGFloat = 48.0
        var didStep = false
        if abs(scrollAccumulator) >= pixelsPerChamber {
            let steps = Int((scrollAccumulator / pixelsPerChamber).rounded(.towardZero))
            scrollAccumulator -= CGFloat(steps) * pixelsPerChamber
            if steps != 0 {
                let cappedSteps = isMomentumPhase ? (steps > 0 ? 1 : -1) : min(max(steps, -2), 2)
                let moved = session.step(by: cappedSteps, isMomentum: isMomentumPhase, allowBoundaryFeedback: !hasFiredBoundaryThisGesture)
                didStep = moved
                if !moved {
                    hasFiredBoundaryThisGesture = true
                    scrollAccumulator = 0
                } else if (cappedSteps < 0 && session.activeIndex == 0) || (cappedSteps > 0 && session.activeIndex >= session.items.count - 1) {
                    // Just landed on the first/last item: absorb remaining momentum so it settles cleanly with zero buzz.
                    scrollAccumulator = 0
                    if isMomentumPhase {
                        hasFiredBoundaryThisGesture = true
                    }
                }
            }
        }

        // Smooth ~60Hz-paced fractional cylinder tilt between detents (-0.42 ... +0.42)
        let normalized = min(max(scrollAccumulator / pixelsPerChamber, -0.42), 0.42)
        let now = ProcessInfo.processInfo.systemUptime
        if (didStep || (now - lastScrollFractionCommitTime) >= 0.015), abs(session.scrollFraction - normalized) > 0.004 {
            lastScrollFractionCommitTime = now
            session.scrollFraction = normalized
        }
        if scrollAccumulator != 0 || session.scrollFraction != 0 {
            scheduleScrollSettle(delayMs: isMomentumPhase ? 110 : 140)
        } else {
            cancelScrollSettle()
        }
    }

    func installEventMonitors() {
        removeEventMonitors()

        scrollMonitor = ScopedEventMonitor.local(matching: .scrollWheel) { [weak self] event in
            guard let self, self.isVisible, self.session.isAppeared, !self.session.isStamping else { return event }
            if event.window === self.panel {
                self.handleScrollEvent(event)
                return nil
            }
            if self.session.scrollFraction != 0 || self.scrollAccumulator != 0 {
                let isTerminal = event.phase == .ended || event.phase == .cancelled
                    || event.momentumPhase == .ended || event.momentumPhase == .cancelled
                if isTerminal {
                    self.settleScrollDetent(animated: true, resetBoundaryLatch: true)
                }
            }
            return event
        }

        globalScrollMonitor = ScopedEventMonitor.global(matching: .scrollWheel) { [weak self] event in
            guard let self, self.isVisible, self.session.isAppeared, !self.session.isStamping, !NSApp.isActive, let frame = self.panel?.frame else { return }
            let mouseLoc = NSEvent.mouseLocation
            if frame.insetBy(dx: -4, dy: -4).contains(mouseLoc) {
                self.handleScrollEvent(event)
            } else if self.session.scrollFraction != 0 || self.scrollAccumulator != 0 {
                let isTerminal = event.phase == .ended || event.phase == .cancelled
                    || event.momentumPhase == .ended || event.momentumPhase == .cancelled
                if isTerminal {
                    self.settleScrollDetent(animated: true, resetBoundaryLatch: true)
                }
            }
        }

        let handlePotentialOutsideClick: @MainActor () -> Void = { [weak self] in
            guard let self, self.isVisible, !NativeContextMenuState.shared.isMenuOpen, let frame = self.panel?.frame else { return }
            guard Date().timeIntervalSince(self.lastShownAt) > 0.12 else { return }
            let clickLocation = NSEvent.mouseLocation
            let clickedContextMenu = NSApp.windows.contains { win in
                win !== self.panel
                    && win.isVisible
                    && win.level.rawValue >= NSWindow.Level.popUpMenu.rawValue
                    && win.frame.contains(clickLocation)
            }
            if !frame.contains(clickLocation) && !clickedContextMenu {
                self.hide(restoreFocus: false)
            }
        }

        outsideClickMonitor = ScopedEventMonitor.global(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            handlePotentialOutsideClick()
        }

        localOutsideClickMonitor = ScopedEventMonitor.local(matching: [.leftMouseDown, .rightMouseDown]) { event in
            handlePotentialOutsideClick()
            return event
        }

        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activatedApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let activatedPID = activatedApp?.processIdentifier ?? 0
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, !self.stateMachine.isStamping, activatedPID > 0 else { return }
                let shouldDismiss = RevolverLifecyclePolicy.shouldDismissOnAppActivation(
                    activatedPID: activatedPID,
                    ownPID: ProcessInfo.processInfo.processIdentifier,
                    targetPID: self.sessionTargetApp?.processIdentifier,
                    elapsedSinceShow: Date().timeIntervalSince(self.lastShownAt)
                )
                if shouldDismiss {
                    self.hide(restoreFocus: false, animated: true)
                }
            }
        }
    }

    func removeEventMonitors() {
        cancelScrollSettle()
        scrollMonitor?.invalidate(); scrollMonitor = nil
        globalScrollMonitor?.invalidate(); globalScrollMonitor = nil
        outsideClickMonitor?.invalidate(); outsideClickMonitor = nil
        localOutsideClickMonitor?.invalidate(); localOutsideClickMonitor = nil
        if let obs = workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceActivationObserver = nil
        }
    }

    // MARK: - Strictly Scoped Event-Tap Navigation + Local Fallback (Active ONLY while Revolver is visible)

    func registerTemporaryNavigationHotKeys() {
        unregisterTemporaryNavigationHotKeys()
        #if DIRECT_DISTRIBUTION
        if AccessibilityPermissionHelper.isAccessibilityGranted {
            Self.activeInstance = self

            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            let callback: CGEventTapCallBack = { _, type, event, _ in
                guard let controller = InlineGhostPanelController.activeInstance else {
                    return Unmanaged.passUnretained(event)
                }
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = controller.keyEventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type == .keyDown else {
                    return Unmanaged.passUnretained(event)
                }
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                let flags = event.flags
                let consumed = MainActor.assumeIsolated {
                    controller.handleScopedEventTapKey(keyCode: keyCode, flags: flags)
                }
                return consumed ? nil : Unmanaged.passUnretained(event)
            }

            if let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: nil
            ) {
                let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                self.keyEventTap = tap
                self.keyEventTapSource = source
                self.panel?.allowKeyFallback = false
                return
            }
        }
        #endif

        installLocalKeyboardFallback()
    }

    /// Non-activating fallback when Accessibility (`CGEventTap`) is unavailable:
    /// NEVER activates `PasteArc` or steals key focus from the user's active text box.
    /// Scroll wheel, hover, single-click paste, and side-rail scrubbing stay 100% live,
    /// while a lightweight global Escape monitor still dismisses Revolver cleanly.
    func installLocalKeyboardFallback() {
        panel?.allowKeyFallback = false
        escapeFallbackScope = EscapeCancellationScope.install(
            when: { [weak self] in
                guard let self else { return false }
                return self.isVisible && !self.stateMachine.isStamping
            },
            onEscape: { [weak self] in
                self?.hide(restoreFocus: false)
            }
        )
    }

    func unregisterTemporaryNavigationHotKeys() {
        if Self.activeInstance === self {
            Self.activeInstance = nil
        }
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = keyEventTapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        keyEventTap = nil
        keyEventTapSource = nil
        escapeFallbackScope?.invalidate()
        escapeFallbackScope = nil
        panel?.allowKeyFallback = false
    }

    private static func modifiers(from flags: CGEventFlags) -> RevolverKeyModifiers {
        var result: RevolverKeyModifiers = []
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl) { result.insert(.control) }
        return result
    }


    private static func resolvedUndoKeyCode() -> UInt16 {
        #if DIRECT_DISTRIBUTION
        return UInt16(DirectStampDispatcher.resolvedVirtualKeyCode(forAsciiChar: UniChar(0x7A) /* 'z' */, fallback: 0x06))
        #else
        return 6
        #endif
    }

    private static func resolvedFindKeyCode() -> UInt16 {
        #if DIRECT_DISTRIBUTION
        return UInt16(DirectStampDispatcher.resolvedVirtualKeyCode(forAsciiChar: UniChar(0x66) /* 'f' */, fallback: 0x03))
        #else
        return 3
        #endif
    }

    private static func resolvedPinKeyCode() -> UInt16 {
        #if DIRECT_DISTRIBUTION
        return UInt16(DirectStampDispatcher.resolvedVirtualKeyCode(forAsciiChar: UniChar(0x70) /* 'p' */, fallback: 0x23))
        #else
        return 35
        #endif
    }

    func handleScopedEventTapKey(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        handleRevolverKey(keyCode: keyCode, modifiers: Self.modifiers(from: flags))
    }

    func handleRevolverKey(keyCode: UInt16, modifiers: RevolverKeyModifiers) -> Bool {
        guard isVisible, !stateMachine.isStamping, !isContextMenuVisible, !NativeContextMenuState.shared.isMenuOpen else { return false }
        guard let command = RevolverKeyRouter.route(
            keyCode: keyCode,
            modifiers: modifiers,
            hasUndoHistory: !session.deletedUndoStack.isEmpty,
            zKeyCode: Self.resolvedUndoKeyCode(),
            fKeyCode: Self.resolvedFindKeyCode(),
            pKeyCode: Self.resolvedPinKeyCode()
        ) else {
            return false
        }
        executeRevolverCommand(command)
        return true
    }

}
