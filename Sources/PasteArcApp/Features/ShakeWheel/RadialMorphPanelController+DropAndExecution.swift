import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices


/// Dedicated SRP extension for `RadialMorphPanelController` 120Hz drag tick tracking,
/// drop release handling, async morph completion barrier, and transient drop status pills.
@MainActor
extension RadialMorphPanelController {
    func handleDragTick() {
        let now = ProcessInfo.processInfo.systemUptime
        let isLeftButtonDown = (NSEvent.pressedMouseButtons & 1) != 0
        let mouseLoc = NSEvent.mouseLocation

        // Generous safety cap only for genuinely stuck/orphaned sessions (never kills active Space-switching drags at 25s)
        if (now - dragStartedAt) > Self.stuckDragMaxSeconds {
            stopSession(immediate: true)
            return
        }

        // 0. Auto-hide the PasteArc clipboard panel the moment an internal drag exits its bounds
        if isLeftButtonDown, !stateMachine.didAutoHideMainPanel, let panelFrame = mainPanelFrameProvider?() {
            if !panelFrame.contains(mouseLoc) {
                stateMachine.markMainPanelAutoHidden()
                onDragExitedMainPanel?()
            }
        }

        // 1. If mouse button was released -> handle Drop
        if !isLeftButtonDown && (now - dragStartedAt) > 0.12 {
            handleDropRelease(at: mouseLoc)
            return
        }

        // 1.5. Hold-key Drag-to-Air arming (e.g., ⌃ Control + Drag from any app or Main Stage)
        let airKeyHeld = activeAirConfig.isEnabled
            && activeAirConfig.dragHoldKey != .disabled
            && !stateMachine.isWheelVisible
            && activeAirConfig.dragHoldKey.matchesDrag(flags: NSEvent.modifierFlags)
        if airKeyHeld {
            if !isAirDragArmed {
                isAirDragArmed = true
                HapticDetentEngine.dragLift()
                cancelExternalNativeDragIfNeeded()
            }
            morphedPillPanel?.orderOut(nil)
            showOrUpdateAirDragBadge(near: mouseLoc, isExternalDrag: !stateMachine.isInternalDrag)
            return
        } else if isAirDragArmed {
            isAirDragArmed = false
            if !isPendingWheelPinToAir {
                airDragBadgeState.isAppeared = false
                airDragBadgePanel?.orderOut(nil)
            }
        }

        // 2. Keep Air Badge or Morphed Pill gliding smoothly near cursor after wheel dismissal
        if isPendingWheelPinToAir && !stateMachine.isWheelVisible {
            morphedPillPanel?.orderOut(nil)
            showOrUpdateAirDragBadge(near: mouseLoc, isExternalDrag: !stateMachine.isInternalDrag)
        } else if (stateMachine.didApplyMorph || session.isMorphProcessing) && !stateMachine.isWheelVisible {
            showOrUpdateMorphedPill(near: mouseLoc)
        }

        // 3. Shake detection OR single `⌥ Option` tap on trackpad to bloom the Radial Morph Wheel
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        let isInsideMainStage = mainPanelFrameProvider?()?.contains(mouseLoc) == true
        let optionJustPressed = GlobalInputArbiter.shouldAllowShakeWheelOptionBloom(
            optionHeld: optionHeld,
            wasOptionHeldLastTick: wasOptionHeldLastTick,
            isInsideMainStage: isInsideMainStage,
            isWheelVisible: stateMachine.isWheelVisible,
            isConfigEnabled: activeConfig.isEnabled
        )
        wasOptionHeldLastTick = optionHeld
        if !stateMachine.isWheelVisible {
            if activeConfig.isEnabled,
               !session.actions.isEmpty,
               now >= dwellDismissCooldownUntil,
               (optionJustPressed || detector.record(point: mouseLoc, timestamp: now, sensitivity: activeConfig.sensitivity)) {
                morphedPillPanel?.orderOut(nil)
                airDragBadgeState.isAppeared = false
                airDragBadgePanel?.orderOut(nil)
                presentWheel(at: mouseLoc, interactiveClicks: false)
            }
            return
        }

        // 4. Wheel is open: update hovered slice + advance Hover-Dwell Arc Progress
        updateHoverAndDwell(for: mouseLoc, now: now)
    }

    func handleDropRelease(at dropPoint: CGPoint) {
        let draggedItem = session.draggedItem
        let chainedItem = session.workingChainedItem
        let wasMorphed = stateMachine.didApplyMorph
        let wheelWasOpen = stateMachine.isWheelVisible
        let wasInternalDrag = stateMachine.isInternalDrag
        let payloadSessionID = resolvedDragPayloadSessionID
        let inFlightMorph = activeMorphTask
        let alreadyConfirmed = (session.confirmedIndex != nil || session.confirmedSubmenuIndex != nil)
        let releaseRadius = wheelWasOpen
            ? hypot(dropPoint.x - wheelCenterScreenPoint.x, wheelCenterScreenPoint.y - dropPoint.y)
            : .greatestFiniteMagnitude
        let wasAirArmed = isAirDragArmed
        let wasPendingWheelPinToAir = isPendingWheelPinToAir
        let cancelledExternalDrag = didCancelExternalNativeDrag
        let pinToAirHandler = onPinToAirOnDrop
        let fallbackExecuteHandler = asyncExecuteHandler

        trackingTimer?.invalidate()
        trackingTimer = nil
        stateMachine.beginDropCompletion()
        morphedPillPanel?.orderOut(nil)
        airDragBadgeState.isAppeared = false
        airDragBadgePanel?.orderOut(nil)

        // Air Drag-to-Pin drop: releasing while the configured hold key is active floats as an Air Clip
        if wasAirArmed, let item = chainedItem ?? draggedItem, let pinToAirHandler {
            let ownWindowContainsDrop = PasteArcWindowRegistry.shared.isPointInsideInteractiveDropBlocker(dropPoint)
            if !wasInternalDrag || !ownWindowContainsDrop {
                stopSession(immediate: true)
                pinToAirHandler(item, dropPoint, !wasInternalDrag)
                return
            }
        }

        // Edge Case 4: Released inside the Center Hub while wheel is open
        if wheelWasOpen && releaseRadius < Self.sliceInnerHitRadius {
            if wasMorphed || inFlightMorph != nil || wasPendingWheelPinToAir {
                performCenterHubUndo(now: ProcessInfo.processInfo.systemUptime)
                let gen = stateMachine.sessionGeneration
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(360))
                    guard let self, self.stateMachine.sessionGeneration == gen else { return }
                    self.stopSession(immediate: true)
                }
            } else {
                stopSession(immediate: false)
            }
            return
        }

        // Pending Shake Wheel Pin to Air: commit cleanly at the exact release point without leaking a paste into the underlying app
        if wasPendingWheelPinToAir, let effectiveItem = chainedItem ?? draggedItem {
            stopSession(immediate: true)
            if let pinToAirHandler {
                pinToAirHandler(effectiveItem, dropPoint, !wasInternalDrag)
            } else if let fallbackExecuteHandler {
                Task { @MainActor in
                    _ = await fallbackExecuteHandler(effectiveItem, .universalPinToAir)
                }
            }
            return
        }

        // Edge Case 5: Action was already triggered via Hover-Dwell while wheel is still open
        if wheelWasOpen && alreadyConfirmed {
            let exitRadius: CGFloat = session.activeSubmenuActions.isEmpty ? (Self.sliceOuterHitRadius + 16) : (Self.submenuOuterHitRadius + 12)
            if releaseRadius <= exitRadius {
                let capturedAction = session.appliedAction
                let capturedPayload = lastMorphPayload
                if wasMorphed || session.isMorphProcessing {
                    showOrUpdateMorphedPill(near: dropPoint)
                }
                let gen = stateMachine.sessionGeneration
                Task { @MainActor [weak self] in
                    var resolvedPayload = capturedPayload
                    var succeeded = wasMorphed
                    if let inFlightMorph {
                        let result = await inFlightMorph.value
                        succeeded = result.succeeded
                        if let override = result.payloadOverride {
                            resolvedPayload = override
                        }
                    }
                    guard let self, self.stateMachine.sessionGeneration == gen else { return }
                    if succeeded, let item = draggedItem, let action = capturedAction {
                        await self.finalizeSliceReleaseOutput(sourceItem: item, payload: resolvedPayload, action: action)
                    }
                    try? await Task.sleep(for: .milliseconds(180))
                    guard self.stateMachine.sessionGeneration == gen else { return }
                    self.panel?.orderOut(nil)
                    self.session.isAppeared = false
                    try? await Task.sleep(for: .milliseconds(950))
                    guard self.stateMachine.sessionGeneration == gen else { return }
                    self.stopSession(immediate: true)
                }
                return
            }
            // Released outside wheel after dwell-morph -> fall through to Case B to paste into target app
        }

        // Case A: Strict 100% Dwell-Completion Rule.
        // Releasing inside the wheel before the hover-dwell progress bar reaches 100% cancels safely without executing.
        if wheelWasOpen && !alreadyConfirmed {
            let exitRadius: CGFloat = session.activeSubmenuActions.isEmpty
                ? (Self.sliceOuterHitRadius + 16)
                : (Self.submenuOuterHitRadius + 12)
            if releaseRadius <= exitRadius {
                stopSession(immediate: false)
                return
            }
        }

        // Case B: Dropped onto a target (Dwell-Morphed drop, or inactive window / unfocused text box)
        let handledInternally = wasInternalDropHandled?() ?? false
        let ownWindowContainsDrop = PasteArcWindowRegistry.shared.isPointInsideInteractiveDropBlocker(dropPoint)
        if ownWindowContainsDrop {
            let deferredEnd = onDragEndedHandler
            onDragEndedHandler = nil
            stopSession(immediate: false)
            if let deferredEnd {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(180))
                    deferredEnd()
                }
            }
            return
        }

        // Capture handlers & morph context before stopSession clears them (keep activeMorphTask alive for barrier!)
        let basePayloadHandler = prepareBasePayloadHandler
        let feedbackHandler = dropActivationFeedbackHandler
        let capturedAppliedAction = session.appliedAction
        let capturedLastPayload = lastMorphPayload
        let capturedSnippet = session.morphedPreviewSnippet
        let capturedDelta = session.morphDeltaSummary
        activeMorphTask = nil // detach so stopSession does not cancel the in-flight morph we are awaiting
        stopSession(immediate: false)

        guard !handledInternally, let item = draggedItem else { return }
        guard wasMorphed || inFlightMorph != nil || wasInternalDrag else { return }

        Task { @MainActor [weak self] in
            // Async Completion Barrier: wait for any in-flight image/OCR/BG-removal/QR morph to finish
            // before activating the target app and pasting!
            var finalMorphed = wasMorphed
            var finalPayload = capturedLastPayload
            var finalSnippet = capturedSnippet
            var finalDelta = capturedDelta
            var failedReason: String?
            if let inFlightMorph {
                let result = await inFlightMorph.value
                if result.succeeded && result.producesClipboardPayload {
                    finalMorphed = true
                    if let override = result.payloadOverride {
                        finalPayload = override
                        if let payloadSessionID {
                            DynamicDragPayloadRegistry.shared.updatePayload(override, for: payloadSessionID)
                        }
                    }
                    if let snippet = result.previewSnippet { finalSnippet = snippet }
                    if let delta = result.deltaSummary { finalDelta = delta }
                } else if !result.succeeded {
                    failedReason = result.previewSnippet ?? "Action could not run"
                }
            }

            if let failedReason, let action = capturedAppliedAction {
                self?.showTransientDropStatusPill(
                    action: action,
                    snippet: failedReason,
                    delta: nil,
                    isError: true,
                    near: dropPoint
                )
            }

            guard finalMorphed || wasInternalDrag else { return }

            // Brief settle window so AppKit's synchronous native drop delivery can flag `deliveredMorphedNatively`
            // (prevents double-pasting when the target app already pulled the morphed `.string` / `.png` / `.fileURL` natively).
            if wasInternalDrag && finalMorphed {
                try? await Task.sleep(for: .milliseconds(55))
            }

            let deliveredNatively = DynamicDragPayloadRegistry.shared.wasMorphedPayloadDeliveredNatively(for: payloadSessionID)
            if wasInternalDrag && finalMorphed && deliveredNatively {
                feedbackHandler?(.delegatedToNativeDrop)
                return
            }

            // Force paste when morphed payload was NOT delivered natively by the drag provider
            // (e.g. external drag from Finder/Safari, inactive window, unfocused text box, or rich app that didn't pull `.string`).
            // Internal drags never leak stale payloads on cross-type morphs, so never fire blind Cmd+Z for internal drags.
            let shouldForcePaste = finalMorphed
            let shouldUndoStaleNative = finalMorphed && !wasInternalDrag && !cancelledExternalDrag

            let preparePayload: @MainActor () -> Void = {
                if !finalMorphed {
                    basePayloadHandler?(item)
                }
            }

            DropTargetActivator.handleDrop(
                at: dropPoint,
                forcePaste: shouldForcePaste,
                undoStaleNativeDrop: shouldUndoStaleNative,
                preparePasteboard: preparePayload
            ) { dropResult in
                // If Cmd+V could not be delivered (e.g. Accessibility revoked or target unavailable) for a morphed disk file,
                // materialize the output directly alongside the original file so the user never loses their file.
                if finalMorphed,
                   (dropResult == .missingAccessibilityPermission || dropResult == .targetUnavailable),
                   let payload = finalPayload,
                   let action = capturedAppliedAction {
                    let capturedDeltaCopy = finalDelta
                    let capturedSnippetCopy = finalSnippet
                    Task { @MainActor [weak self] in
                        let savedURL: URL? = await Task.detached(priority: .userInitiated) {
                            RadialFileMaterializer.materializeAlongsideSource(sourceItem: item, payload: payload, action: action)
                        }.value
                        if let savedURL {
                            Self.syncMaterializedFileToPasteboard(savedURL, payload: payload)
                            feedbackHandler?(.pastedIntoTarget(appName: savedURL.deletingLastPathComponent().lastPathComponent))
                            self?.showTransientDropStatusPill(
                                action: action,
                                snippet: "Saved \(savedURL.lastPathComponent)",
                                delta: capturedDeltaCopy,
                                near: dropPoint
                            )
                        } else {
                            feedbackHandler?(dropResult)
                            let fallbackHint = dropResult == .missingAccessibilityPermission
                                ? "Copied · ⌘V (Enable Accessibility)"
                                : (capturedSnippetCopy.map { "\($0) · ⌘V" } ?? "Copied · Press ⌘V")
                            self?.showTransientDropStatusPill(
                                action: action,
                                snippet: fallbackHint,
                                delta: capturedDeltaCopy,
                                near: dropPoint
                            )
                        }
                    }
                    return
                }
                if finalMorphed,
                   (dropResult == .blockedBySecureInput || dropResult == .missingAccessibilityPermission || dropResult == .targetUnavailable),
                   let action = capturedAppliedAction {
                    let hint: String
                    switch dropResult {
                    case .missingAccessibilityPermission:
                        hint = "Copied · ⌘V (Enable Accessibility)"
                    case .blockedBySecureInput:
                        hint = "Copied · ⌘V (Secure Input)"
                    default:
                        hint = finalSnippet.map { "\($0) · ⌘V" } ?? "Copied · Press ⌘V"
                    }
                    self?.showTransientDropStatusPill(
                        action: action,
                        snippet: hint,
                        delta: finalDelta,
                        near: dropPoint
                    )
                } else if finalMorphed,
                          !wasInternalDrag,
                          case .pastedIntoTarget = dropResult,
                          let payload = finalPayload,
                          (payload.isFileURLs || payload.isImage),
                          let action = capturedAppliedAction,
                          let topWin = DropTargetActivator.resolveTopWindow(at: dropPoint),
                          let targetBundle = NSRunningApplication(processIdentifier: topWin.pid)?.bundleIdentifier,
                          DropTargetActivator.isWebBrowser(bundleIdentifier: targetBundle) {
                    // macOS prevents mutating an external app's drag pasteboard, so HTML <input type="file">
                    // dropzones may ignore synthetic Cmd+V; confirm the morphed payload is ready on clipboard.
                    let hint = finalSnippet.map { "\($0) · Ready (⌘V)" } ?? "Copied · Ready (⌘V)"
                    self?.showTransientDropStatusPill(
                        action: action,
                        snippet: hint,
                        delta: finalDelta,
                        near: dropPoint
                    )
                }
                feedbackHandler?(dropResult)
            }
        }
    }

    /// Briefly displays the floating Morphed Pill right at the drop coordinate when auto-paste cannot fire
    /// (e.g., Accessibility not granted or dropped onto a non-editable area), so the user always gets clear confirmation.
    func showTransientDropStatusPill(
        action: RadialMorphAction,
        snippet: String,
        delta: String?,
        isError: Bool = false,
        near dropPoint: CGPoint
    ) {
        let gen = stateMachine.sessionGeneration
        session.appliedAction = action
        session.isMorphProcessing = false
        session.didLastMorphFail = isError
        session.morphDeltaSummary = isError ? nil : delta
        session.morphedPreviewSnippet = snippet
        showOrUpdateMorphedPill(near: dropPoint)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1650))
            guard let self, self.stateMachine.sessionGeneration == gen, !self.stateMachine.isActive else { return }
            self.morphedPillPanel?.orderOut(nil)
            self.morphedPillPanel?.contentView = nil
            self.session.isShowingMorphedPill = false
        }
    }

    func finalizeSliceReleaseOutput(
        sourceItem: ClipItem,
        payload: DynamicDragPayload?,
        action: RadialMorphAction
    ) async {
        guard action.producesClipboardPayload else { return }
        if let payload {
            let savedURLs: [URL] = await Task.detached(priority: .userInitiated) {
                RadialFileMaterializer.materializeAllAlongsideSource(
                    sourceItem: sourceItem,
                    payload: payload,
                    action: action
                )
            }.value
            if let primary = savedURLs.first {
                Self.syncMaterializedFilesToPasteboard(savedURLs, payload: payload)
                session.morphedPreviewSnippet = savedURLs.count > 1
                    ? "Saved \(savedURLs.count) files"
                    : "Saved \(primary.lastPathComponent)"
                return
            }
        }
        if let existing = session.morphedPreviewSnippet, !existing.contains("⌘V") {
            session.morphedPreviewSnippet = "\(existing) · ⌘V"
        } else if session.morphedPreviewSnippet == nil {
            session.morphedPreviewSnippet = "Copied · ⌘V"
        }
    }

    private static func syncMaterializedFileToPasteboard(_ savedURL: URL, payload: DynamicDragPayload) {
        syncMaterializedFilesToPasteboard([savedURL], payload: payload)
    }

    private static func syncMaterializedFilesToPasteboard(_ savedURLs: [URL], payload: DynamicDragPayload) {
        guard let primary = savedURLs.first else { return }
        switch payload {
        case .fileURLs:
            PasteboardCoordinator.shared.writeFileURLs(savedURLs)
        case .imageData(let data, let uti):
            PasteboardCoordinator.shared.writeImageData(data, uti: uti, tempFileURL: primary)
        case .text:
            break
        }
    }

}
