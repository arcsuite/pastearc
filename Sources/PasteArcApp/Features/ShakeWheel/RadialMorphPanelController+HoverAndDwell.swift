import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices


/// Dedicated SRP extension for `RadialMorphPanelController` radial hover hit-testing,
/// hover-dwell arc progression, Level-2 submenu ring, and Center-Hub undo.
@MainActor
extension RadialMorphPanelController {
    func performCenterHubUndo(now: TimeInterval) {
        guard let item = session.draggedItem else { return }
        activeMorphTask?.cancel()
        activeMorphTask = nil
        lastMorphPayload = nil
        isPendingWheelPinToAir = false
        airDragBadgeState.isAppeared = false
        airDragBadgePanel?.orderOut(nil)
        stateMachine.undoMorph()
        session.isMorphProcessing = false
        session.appliedAction = nil
        session.appliedActionChain = []
        session.workingChainedItem = nil
        if activeConfig.isEnabled {
            session.actions = activeConfig.resolvedSlices(for: item)
        }
        session.morphDeltaSummary = nil
        session.morphedPreviewSnippet = nil
        session.confirmedIndex = nil
        session.confirmedSubmenuIndex = nil
        session.hoveredIndex = nil
        session.hoveredSubmenuIndex = nil
        session.activeSubmenuParentIndex = nil
        session.activeSubmenuActions = []
        session.dwellSliceIndex = nil
        session.dwellProgress = 0
        session.isHoveringCenterUndo = false
        session.centerUndoProgress = 0
        session.didJustUndoInHub = true
        didFireDwellStartHaptic = false
        didFireCenterUndoStartHaptic = false
        postUndoCooldownUntil = now + 0.22

        // Protect the user's real system clipboard on external drags: only restore payload for internal PasteArc drags
        if stateMachine.isInternalDrag {
            DynamicDragPayloadRegistry.shared.restoreInitialPayload(for: resolvedDragPayloadSessionID)
            prepareBasePayloadHandler?(item)
        }

        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()
        let gen = stateMachine.sessionGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(950))
            guard let self, self.stateMachine.sessionGeneration == gen else { return }
            self.session.didJustUndoInHub = false
        }
    }

    func updateHoverAndDwell(for screenPoint: CGPoint, now: TimeInterval) {
        let count = session.actions.count
        guard count > 0 else { return }

        let dx = screenPoint.x - wheelCenterScreenPoint.x
        let dy = wheelCenterScreenPoint.y - screenPoint.y
        let radius = hypot(dx, dy)

        let zone = RadialWheelHitTestEngine.hitTest(
            dx: dx,
            dy: dy,
            sliceCount: count,
            innerRadius: Self.sliceInnerHitRadius,
            outerRadius: Self.sliceOuterHitRadius,
            submenuOuterRadius: Self.submenuOuterHitRadius,
            activeSubmenuParentIndex: session.activeSubmenuParentIndex,
            submenuCount: session.activeSubmenuActions.count,
            submenuSliceSpanDegrees: Self.submenuSliceSpanDegrees,
            submenuAngularForgivenessDegrees: Self.submenuAngularForgivenessDegrees
        )

        // 1. Center Hub Undo with tactile slice-matched dwell ring
        if zone == .centerHub {
            if (stateMachine.didApplyMorph || session.isMorphProcessing || isPendingWheelPinToAir), session.appliedAction != nil {
                if !session.isHoveringCenterUndo {
                    session.isHoveringCenterUndo = true
                    session.centerUndoProgress = 0
                    centerUndoEnteredAt = now
                    didFireCenterUndoStartHaptic = false
                    HapticDetentEngine.scrubTick()
                    RevolverSoundEngine.shared.playDetentTick(stepIndex: 0)
                    return
                }
                let undoElapsed = now - centerUndoEnteredAt
                if undoElapsed < Self.centerUndoGraceDelay {
                    if session.centerUndoProgress != 0 { session.centerUndoProgress = 0 }
                    return
                }
                if !didFireCenterUndoStartHaptic {
                    didFireCenterUndoStartHaptic = true
                    HapticDetentEngine.scrubTick()
                }
                let curve = RadialWheelHitTestEngine.easedDwellProgress(
                    elapsed: undoElapsed,
                    graceDelay: Self.centerUndoGraceDelay,
                    fillDuration: Self.centerUndoFillDuration
                )
                if abs(session.centerUndoProgress - curve.eased) > 0.004 || curve.raw >= 1.0 {
                    session.centerUndoProgress = curve.eased
                }
                if curve.raw >= 1.0 {
                    performCenterHubUndo(now: now)
                }
                return
            }

            // Non-clipboard action was confirmed -> returning to center unlocks the wheel cleanly
            if session.confirmedIndex != nil || session.confirmedSubmenuIndex != nil {
                session.appliedAction = nil
                session.confirmedIndex = nil
                session.confirmedSubmenuIndex = nil
                session.hoveredIndex = nil
                session.hoveredSubmenuIndex = nil
                session.activeSubmenuParentIndex = nil
                session.activeSubmenuActions = []
                session.dwellSliceIndex = nil
                session.dwellProgress = 0
                didFireDwellStartHaptic = false
                postUndoCooldownUntil = now + 0.18
                HapticDetentEngine.boundaryStop()
                return
            }

            if session.hoveredIndex != nil || session.hoveredSubmenuIndex != nil || session.dwellProgress > 0 {
                session.hoveredIndex = nil
                session.hoveredSubmenuIndex = nil
                session.activeSubmenuParentIndex = nil
                session.activeSubmenuActions = []
                session.dwellSliceIndex = nil
                session.dwellProgress = 0
                didFireDwellStartHaptic = false
                HapticDetentEngine.boundaryStop()
            }
            return
        }

        // Left center hub before Undo finished -> cancel hub undo dwell cleanly
        if session.isHoveringCenterUndo || session.centerUndoProgress > 0 {
            session.isHoveringCenterUndo = false
            session.centerUndoProgress = 0
            didFireCenterUndoStartHaptic = false
        }

        // If an action was just applied and user drags outside the wheel -> dismiss wheel & keep dragging
        if session.confirmedIndex != nil || session.confirmedSubmenuIndex != nil {
            let exitRadius: CGFloat = session.activeSubmenuActions.isEmpty ? (Self.sliceOuterHitRadius + 16) : (Self.submenuOuterHitRadius + 12)
            if radius > exitRadius {
                dwellDismissCooldownUntil = now + 0.85
                dismissWheelKeepDragging()
                if isPendingWheelPinToAir && (NSEvent.pressedMouseButtons & 1) != 0 {
                    showOrUpdateAirDragBadge(near: screenPoint, isExternalDrag: !stateMachine.isInternalDrag)
                } else if (stateMachine.didApplyMorph || session.isMorphProcessing) && (NSEvent.pressedMouseButtons & 1) != 0 {
                    showOrUpdateMorphedPill(near: screenPoint)
                }
            }
            return
        }

        // 2. Dispatch unified `RadialWheelHitTestEngine` hit zone
        switch zone {
        case .level2SubSlice(let parentIdx, let subIdx):
            guard session.activeSubmenuActions.indices.contains(subIdx) else { return }
            if session.dwellSliceIndex != nil {
                session.dwellSliceIndex = nil
            }
            if session.hoveredSubmenuIndex != subIdx {
                session.hoveredSubmenuIndex = subIdx
                session.dwellProgress = 0
                submenuHoverEnteredAt = now
                didFireDwellStartHaptic = false
                HapticDetentEngine.scrubTick()
                RevolverSoundEngine.shared.playDetentTick(stepIndex: subIdx)
                return
            }
            if now < postUndoCooldownUntil {
                if session.dwellProgress != 0 { session.dwellProgress = 0 }
                return
            }
            let subElapsed = now - submenuHoverEnteredAt
            if subElapsed < Self.dwellGraceDelay {
                if session.dwellProgress != 0 { session.dwellProgress = 0 }
                return
            }
            if !didFireDwellStartHaptic {
                didFireDwellStartHaptic = true
                HapticDetentEngine.scrubTick()
            }
            let curve = RadialWheelHitTestEngine.easedDwellProgress(
                elapsed: subElapsed,
                graceDelay: Self.dwellGraceDelay,
                fillDuration: Self.dwellFillDuration
            )
            if abs(session.dwellProgress - curve.eased) > 0.004 || curve.raw >= 1.0 {
                session.dwellProgress = curve.eased
            }
            if curve.raw >= 1.0, let item = session.draggedItem {
                applyDwellMorph(
                    action: session.activeSubmenuActions[subIdx],
                    item: item,
                    parentIndex: parentIdx,
                    submenuIndex: subIdx
                )
            }

        case .level2ForgivenessCorridor:
            session.hoveredSubmenuIndex = nil
            submenuHoverEnteredAt = now
            didFireDwellStartHaptic = false
            session.dwellProgress = 0

        case .outside:
            if session.hoveredIndex != nil || session.hoveredSubmenuIndex != nil || session.dwellProgress > 0 || session.activeSubmenuParentIndex != nil {
                session.hoveredIndex = nil
                session.hoveredSubmenuIndex = nil
                session.activeSubmenuParentIndex = nil
                session.activeSubmenuActions = []
                session.dwellSliceIndex = nil
                session.dwellProgress = 0
                didFireDwellStartHaptic = false
            }

        case .level1Slice(let index):
            if session.hoveredIndex != index || session.hoveredSubmenuIndex != nil {
                let changedParent = session.hoveredIndex != index
                session.hoveredIndex = index
                session.hoveredSubmenuIndex = nil
                session.dwellSliceIndex = index
                session.dwellProgress = 0
                if changedParent {
                    hoverEnteredAt = now
                    if session.activeSubmenuParentIndex != index {
                        session.activeSubmenuParentIndex = nil
                        session.activeSubmenuActions = []
                    }
                }
                didFireDwellStartHaptic = false
                HapticDetentEngine.scrubTick()
                RevolverSoundEngine.shared.playDetentTick(stepIndex: index)
                return
            }

            let elapsed = now - hoverEnteredAt
            let parentAction = session.actions[index]
            let effectiveItem = session.workingChainedItem ?? session.draggedItem
            let subKey = (index, parentAction, effectiveItem?.id)
            let configuredSubs: [RadialMorphAction]
            if let cachedKey = cachedHoveredSubSliceKey,
               cachedKey.0 == subKey.0 && cachedKey.1 == subKey.1 && cachedKey.2 == subKey.2 {
                configuredSubs = cachedHoveredSubSlices
            } else {
                if let effectiveItem {
                    configuredSubs = activeConfig.resolvedSubSlices(for: parentAction, item: effectiveItem)
                } else {
                    configuredSubs = activeConfig.subSlices(for: parentAction, in: Optional<RadialWheelCategory>.none)
                }
                cachedHoveredSubSliceKey = subKey
                cachedHoveredSubSlices = configuredSubs
            }
            if !configuredSubs.isEmpty {
                if session.dwellProgress != 0 { session.dwellProgress = 0 }
                if session.activeSubmenuParentIndex != index && elapsed >= Self.submenuOpenDelay {
                    session.activeSubmenuParentIndex = index
                    session.activeSubmenuActions = configuredSubs
                    HapticDetentEngine.scrubTick()
                    RevolverSoundEngine.shared.playDetentTick(stepIndex: index + 1)
                }
                return
            }

            if now < postUndoCooldownUntil || elapsed < Self.dwellGraceDelay {
                if session.dwellProgress != 0 { session.dwellProgress = 0 }
                return
            }

            if !didFireDwellStartHaptic {
                didFireDwellStartHaptic = true
                HapticDetentEngine.scrubTick()
            }

            let curve = RadialWheelHitTestEngine.easedDwellProgress(
                elapsed: elapsed,
                graceDelay: Self.dwellGraceDelay,
                fillDuration: Self.dwellFillDuration
            )
            if abs(session.dwellProgress - curve.eased) > 0.004 || curve.raw >= 1.0 {
                session.dwellProgress = curve.eased
            }

            if curve.raw >= 1.0,
               let item = session.draggedItem,
               session.actions.indices.contains(index) {
                applyDwellMorph(action: session.actions[index], item: item, parentIndex: index, submenuIndex: nil)
            }

        case .centerHub:
            break
        }
    }

    func applyDwellMorph(
        action: RadialMorphAction,
        item: ClipItem,
        parentIndex: Int,
        submenuIndex: Int?
    ) {
        let effectiveInput = session.workingChainedItem ?? item
        let gen = stateMachine.sessionGeneration
        let payloadSessionID = resolvedDragPayloadSessionID

        // Pin to Air behaves identically to transform slices on Hover-Dwell:
        // arm with green confirmation + Center-Hub Undo + floating badge on exit, and float at exact release point.
        if action == .universalPinToAir {
            guard activeAirConfig.isEnabled else {
                session.dwellProgress = 0
                session.didLastMorphFail = true
                session.morphedPreviewSnippet = "Pin to Air Off"
                HapticDetentEngine.boundaryStop()
                if let handler = asyncExecuteHandler {
                    Task { @MainActor in
                        _ = await handler(effectiveInput, action)
                    }
                }
                return
            }
            isPendingWheelPinToAir = true
            cancelExternalNativeDragIfNeeded()
            session.confirmedIndex = submenuIndex == nil ? parentIndex : nil
            session.confirmedSubmenuIndex = submenuIndex
            session.dwellProgress = 1.0
            session.appliedAction = action
            session.isMorphProcessing = false
            session.didLastMorphFail = false
            session.isHoveringCenterUndo = false
            session.centerUndoProgress = 0
            session.didJustUndoInHub = false
            session.morphedPreviewSnippet = "Release anywhere to Pin to Air"
            session.morphFlashTrigger += 1
            HapticDetentEngine.stampConfirm()
            return
        }

        stateMachine.beginMorph(action: action)
        cancelExternalNativeDragIfNeeded()
        session.confirmedIndex = submenuIndex == nil ? parentIndex : nil
        session.confirmedSubmenuIndex = submenuIndex
        session.dwellProgress = 1.0
        session.appliedAction = action
        session.isMorphProcessing = true
        session.didLastMorphFail = false
        if action.producesClipboardPayload {
            session.appliedActionChain.append(action)
        }
        session.isHoveringCenterUndo = false
        session.centerUndoProgress = 0
        session.didJustUndoInHub = false
        session.morphedPreviewSnippet = action.detailTitle
        session.morphFlashTrigger += 1
        HapticDetentEngine.stampConfirm()

        guard let handler = asyncExecuteHandler else {
            session.isMorphProcessing = false
            stateMachine.finishMorph(succeeded: false, producesClipboardPayload: false, wheelStillOpen: stateMachine.isWheelVisible)
            return
        }

        if let payloadSessionID {
            DynamicDragPayloadRegistry.shared.beginMorphInFlight(for: payloadSessionID)
        }
        activeMorphTask?.cancel()
        activeMorphTask = Task { @MainActor [weak self] in
            let result = await handler(effectiveInput, action)
            if let payloadSessionID {
                if result.succeeded, let override = result.payloadOverride {
                    DynamicDragPayloadRegistry.shared.completeMorphInFlight(for: payloadSessionID, payload: override)
                } else {
                    DynamicDragPayloadRegistry.shared.cancelMorphInFlight(for: payloadSessionID)
                }
            }
            guard let self, self.stateMachine.sessionGeneration == gen else { return result }
            if result.succeeded, let override = result.payloadOverride {
                self.lastMorphPayload = override
            }
            self.session.isMorphProcessing = false
            self.session.didLastMorphFail = !result.succeeded
            self.stateMachine.finishMorph(
                succeeded: result.succeeded,
                producesClipboardPayload: result.producesClipboardPayload,
                wheelStillOpen: self.stateMachine.isWheelVisible
            )
            if let delta = result.deltaSummary {
                self.session.morphDeltaSummary = delta
            }
            if let chained = result.chainedItem {
                self.session.workingChainedItem = chained
                // Dynamically adapt the wheel's Level-1 slices whenever a cross-type morph changes
                // the working payload category (e.g., Image -> OCR Text or Text -> .md File),
                // so tapping Option (⌥) to chain a second morph surfaces valid actions for the new type.
                if !self.stateMachine.isWheelVisible {
                    self.session.actions = self.activeConfig.resolvedSlices(for: chained)
                }
            }
            if let snippet = result.previewSnippet {
                self.session.morphedPreviewSnippet = snippet
            }
            self.activeMorphTask = nil
            return result
        }
    }

    func dismissWheelKeepDragging() {
        removeEscapeMonitors()
        stateMachine.dismissWheelKeepDragging()
        session.isAppeared = false
        session.hoveredIndex = nil
        session.confirmedIndex = nil
        session.hoveredSubmenuIndex = nil
        session.confirmedSubmenuIndex = nil
        session.activeSubmenuParentIndex = nil
        session.activeSubmenuActions = []
        session.dwellSliceIndex = nil
        session.dwellProgress = 0
        session.isHoveringCenterUndo = false
        session.centerUndoProgress = 0
        detector.reset()
        let gen = stateMachine.sessionGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(130))
            guard let self, self.stateMachine.sessionGeneration == gen, !self.stateMachine.isWheelVisible else { return }
            self.panel?.orderOut(nil)
        }
    }

    /// Re-clamps any active Shake Wheel, Morphed Drag Pill, or Air Drag Badge after external display hot-plug or resolution changes.
}
