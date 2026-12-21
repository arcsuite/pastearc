import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// SRP Extension for `ShakeWheelStudioView`:
/// Spatial drag-and-drop insertion/reordering math, Thanos Snap removal, liquid wheel switching,
/// O(1) polar-coordinate Edit hover, and 120Hz display-linked Live Test Mode dwell & Center-Hub Undo.
extension ShakeWheelStudioView {

    // MARK: - Spatial Drag & Drop Math + Thanos Snap Removal

    func triggerThanosPoof(at location: CGPoint, tint: Color) {
        ui.snap.location = location
        ui.snap.tint = tint
        ui.snap.trigger += 1
    }

    func removeLevel1Slice(_ action: RadialMorphAction, atIndex idx: Int, poofAt location: CGPoint) {
        guard activeSlices.count > RadialWheelConfiguration.minSlices else { return }
        triggerThanosPoof(at: location, tint: RadialTintResolver.color(for: action.tint))
        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
            coordinator.radialWheelConfig.removeAction(action, from: ui.selectedCategory)
            if let selectedIdx = ui.selectedParentIndex {
                if selectedIdx == idx {
                    ui.selectedParentIndex = nil
                } else if selectedIdx > idx {
                    ui.selectedParentIndex = selectedIdx - 1
                }
            }
        }
        HapticDetentEngine.deleteSnap()
        RevolverSoundEngine.shared.playSnapDissolve()
    }

    func removeLevel2SubSlice(_ subAction: RadialMorphAction, from parent: RadialMorphAction, poofAt location: CGPoint) {
        triggerThanosPoof(at: location, tint: RadialTintResolver.color(for: subAction.tint))
        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
            coordinator.radialWheelConfig.removeSubAction(subAction, from: parent, in: ui.selectedCategory)
        }
        HapticDetentEngine.deleteSnap()
        RevolverSoundEngine.shared.playSnapDissolve()
    }

    func magneticAngularOffset(forSliceIndex idx: Int, totalCount: Int) -> Double {
        ShakeWheelStudioGeometry.magneticAngularOffset(
            forSliceIndex: idx,
            totalCount: totalCount,
            dragSource: ui.drag.source,
            hoverInsertSlot: ui.drag.hoverInsertSlot
        )
    }

    /// O(1) polar-coordinate hit-test for wheel hover, tap, and slice drag initiation.
    /// Completely replaces 6-12 stacked 640x640 Bezier `.contentShape(RoundedAnnularSlice)` views.
    func hitTestWheel(at localPt: CGPoint) -> StudioWheelHitTarget {
        let c = ShakeWheelStudioGeometry.wheelCanvasSize / 2.0
        let dx = localPt.x - c
        let dy = localPt.y - c
        let r = hypot(dx, dy)

        if r <= 62 {
            return .centerHub
        }

        let count = max(activeSlices.count, 1)
        let sliceSpan = 360.0 / Double(count)
        var angleDeg = atan2(dx, -dy) * 180.0 / .pi
        if angleDeg < 0 { angleDeg += 360.0 }

        let activeParentIdx = ui.isTestMode ? ui.testSubmenuParentIndex : ui.selectedParentIndex
        if let parentIdx = activeParentIdx,
           r >= ShakeWheelStudioGeometry.subInnerRadius && r <= ShakeWheelStudioGeometry.subOuterRadius,
           activeSlices.indices.contains(parentIdx) {
            let subs = coordinator.radialWheelConfig.subSlices(for: activeSlices[parentIdx], in: ui.selectedCategory)
            if !subs.isEmpty {
                let parentCenterDeg = Double(parentIdx) * sliceSpan
                let totalFan = Double(subs.count) * ShakeWheelStudioGeometry.subSliceSpanDeg
                let fanStart = parentCenterDeg - totalFan / 2.0
                var rel = (angleDeg - fanStart).truncatingRemainder(dividingBy: 360.0)
                if rel < 0 { rel += 360.0 }
                if rel > 180.0 { rel -= 360.0 }
                if rel >= 0 && rel <= totalFan {
                    let subIdx = min(max(Int(rel / ShakeWheelStudioGeometry.subSliceSpanDeg), 0), subs.count - 1)
                    return .level2(parentIndex: parentIdx, subIndex: subIdx)
                }
            }
        }

        if r >= ShakeWheelStudioGeometry.innerRadius && r <= ShakeWheelStudioGeometry.outerRadius {
            let idx = min(max(Int(((angleDeg + sliceSpan / 2.0).truncatingRemainder(dividingBy: 360.0)) / sliceSpan), 0), count - 1)
            return .level1(idx)
        }

        return .none
    }

    /// Single O(1) polar-coordinate hover resolver for Edit Mode (replaces 6-12 overlapping 640x640 bezier `.onHover` views).
    func handleEditHover(at localPt: CGPoint) {
        guard !ui.isTestMode, ui.drag.source == nil else {
            if ui.hover.editHoveredIndex != nil { ui.hover.editHoveredIndex = nil }
            if ui.hover.editHoveredSubIndex != nil { ui.hover.editHoveredSubIndex = nil }
            return
        }
        switch hitTestWheel(at: localPt) {
        case .level2(_, let subIdx):
            if ui.hover.editHoveredSubIndex != subIdx { ui.hover.editHoveredSubIndex = subIdx }
            if ui.hover.editHoveredIndex != nil { ui.hover.editHoveredIndex = nil }
        case .level1(let idx):
            if ui.hover.editHoveredSubIndex != nil { ui.hover.editHoveredSubIndex = nil }
            if ui.hover.editHoveredIndex != idx { ui.hover.editHoveredIndex = idx }
        case .centerHub, .none:
            if ui.hover.editHoveredSubIndex != nil { ui.hover.editHoveredSubIndex = nil }
            if ui.hover.editHoveredIndex != nil { ui.hover.editHoveredIndex = nil }
        }
    }

    func handleWheelTap(at localPt: CGPoint) {
        switch hitTestWheel(at: localPt) {
        case .centerHub:
            if ui.isTestMode && ui.testAppliedAction != nil {
                completeTestCenterHubUndo()
            }
        case .level1(let idx):
            guard activeSlices.indices.contains(idx) else { return }
            let action = activeSlices[idx]
            if ui.isTestMode {
                if coordinator.radialWheelConfig.subSlices(for: action, in: ui.selectedCategory).isEmpty {
                    confirmTestAction(action, parentIdx: idx, subIdx: nil)
                } else {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        ui.testSubmenuParentIndex = idx
                    }
                    HapticDetentEngine.scrubTick()
                    RevolverSoundEngine.shared.playDetentTick(stepIndex: idx)
                }
            } else {
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.selectedParentIndex = (ui.selectedParentIndex == idx) ? nil : idx
                }
                HapticDetentEngine.revolverDetent()
                RevolverSoundEngine.shared.playDetentTick(stepIndex: idx)
            }
        case .level2(let parentIdx, let subIdx):
            guard ui.isTestMode, activeSlices.indices.contains(parentIdx) else { return }
            let subs = coordinator.radialWheelConfig.subSlices(for: activeSlices[parentIdx], in: ui.selectedCategory)
            guard subs.indices.contains(subIdx) else { return }
            confirmTestAction(subs[subIdx], parentIdx: parentIdx, subIdx: subIdx)
        case .none:
            if !ui.isTestMode && ui.selectedParentIndex != nil {
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.selectedParentIndex = nil
                }
            }
        }
    }

    func beginWheelDragIfNeeded(at studioLocation: CGPoint, wheelCenter: CGPoint, wheelScale: CGFloat) {
        guard !ui.isTestMode, ui.drag.source == nil else { return }
        let c = ShakeWheelStudioGeometry.wheelCanvasSize / 2.0
        let localPt = CGPoint(
            x: c + (studioLocation.x - wheelCenter.x) / max(wheelScale, 0.5),
            y: c + (studioLocation.y - wheelCenter.y) / max(wheelScale, 0.5)
        )
        switch hitTestWheel(at: localPt) {
        case .level1(let idx):
            guard activeSlices.indices.contains(idx) else { return }
            ui.drag.source = .wheelSlice(index: idx, action: activeSlices[idx])
            HapticDetentEngine.scrubTick()
        case .level2(let parentIdx, let subIdx):
            guard activeSlices.indices.contains(parentIdx) else { return }
            let subs = coordinator.radialWheelConfig.subSlices(for: activeSlices[parentIdx], in: ui.selectedCategory)
            guard subs.indices.contains(subIdx) else { return }
            ui.drag.source = .subSlice(parentIndex: parentIdx, subIndex: subIdx, action: subs[subIdx])
            HapticDetentEngine.scrubTick()
        case .centerHub, .none:
            break
        }
    }

    func updateSpatialDrag(at location: CGPoint, wheelCenter: CGPoint, wheelScale: CGFloat) {
        ui.cursor.location = location
        let dx = (location.x - wheelCenter.x) / max(wheelScale, 0.5)
        let dy = (location.y - wheelCenter.y) / max(wheelScale, 0.5)
        let radius = hypot(dx, dy)

        var angleDeg = atan2(dx, -dy) * 180.0 / .pi
        if angleDeg < 0 { angleDeg += 360.0 }

        let count = max(activeSlices.count, 1)
        let sliceSpan = 360.0 / Double(count)

        switch ui.drag.source {
        case .dock:
            if ui.cursor.isDraggingOutToDelete { ui.cursor.isDraggingOutToDelete = false }
            if let parentIdx = ui.selectedParentIndex,
               radius >= (ShakeWheelStudioGeometry.outerRadius + 6) && radius <= (ShakeWheelStudioGeometry.subOuterRadius + 26) {
                if ui.drag.hoverInsertSlot != nil { ui.drag.hoverInsertSlot = nil }
                let subs = lockedSubSlices
                if subs.isEmpty {
                    if ui.drag.hoverSubInsertSlot != 0 {
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            ui.drag.hoverSubInsertSlot = 0
                        }
                        HapticDetentEngine.revolverDetent()
                        RevolverSoundEngine.shared.playDetentTick(stepIndex: 0)
                    }
                } else {
                    let parentCenterDeg = Double(parentIdx) * sliceSpan
                    let totalFan = Double(subs.count) * ShakeWheelStudioGeometry.subSliceSpanDeg
                    let fanStart = parentCenterDeg - totalFan / 2.0
                    var rel = (angleDeg - fanStart).truncatingRemainder(dividingBy: 360.0)
                    if rel < 0 { rel += 360.0 }
                    let targetSub = min(max(Int(round(rel / ShakeWheelStudioGeometry.subSliceSpanDeg)), 0), subs.count)
                    if ui.drag.hoverSubInsertSlot != targetSub {
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            ui.drag.hoverSubInsertSlot = targetSub
                        }
                        HapticDetentEngine.revolverDetent()
                        RevolverSoundEngine.shared.playDetentTick(stepIndex: targetSub)
                    }
                }
                return
            }

            if ui.drag.hoverSubInsertSlot != nil {
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.drag.hoverSubInsertSlot = nil
                }
            }
            if radius >= (ShakeWheelStudioGeometry.innerRadius - 12) && radius <= (ShakeWheelStudioGeometry.outerRadius + 20) {
                let slot = Int(((angleDeg + sliceSpan / 2.0).truncatingRemainder(dividingBy: 360.0)) / sliceSpan)
                let clamped = min(max(slot, 0), count)
                if ui.drag.hoverInsertSlot != clamped {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        ui.drag.hoverInsertSlot = clamped
                    }
                    HapticDetentEngine.revolverDetent()
                    RevolverSoundEngine.shared.playDetentTick(stepIndex: clamped)
                }
            } else if ui.drag.hoverInsertSlot != nil {
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.drag.hoverInsertSlot = nil
                }
            }

        case .wheelSlice(let fromIdx, let action):
            let removeThreshold = (ui.selectedParentIndex != nil ? ShakeWheelStudioGeometry.subOuterRadius : ShakeWheelStudioGeometry.outerRadius) + 26
            let wantsDelete = radius > removeThreshold && activeSlices.count > RadialWheelConfiguration.minSlices
            if wantsDelete != ui.cursor.isDraggingOutToDelete {
                ui.cursor.isDraggingOutToDelete = wantsDelete
                HapticDetentEngine.scrubTick()
            }
            if !wantsDelete && radius >= ShakeWheelStudioGeometry.innerRadius && radius <= (ShakeWheelStudioGeometry.outerRadius + 20) {
                let targetIdx = min(max(Int(((angleDeg + sliceSpan / 2.0).truncatingRemainder(dividingBy: 360.0)) / sliceSpan), 0), count - 1)
                if targetIdx != fromIdx {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        coordinator.radialWheelConfig.moveAction(in: ui.selectedCategory, fromIndex: fromIdx, toIndex: targetIdx)
                        if ui.selectedParentIndex == fromIdx { ui.selectedParentIndex = targetIdx }
                        ui.drag.source = .wheelSlice(index: targetIdx, action: action)
                    }
                    HapticDetentEngine.revolverDetent()
                    RevolverSoundEngine.shared.playDetentTick(stepIndex: targetIdx)
                }
            }

        case .subSlice(let parentIdx, let fromSubIdx, let subAction):
            let wantsDelete = radius > (ShakeWheelStudioGeometry.subOuterRadius + 22) || radius < (ShakeWheelStudioGeometry.outerRadius - 8)
            if wantsDelete != ui.cursor.isDraggingOutToDelete {
                ui.cursor.isDraggingOutToDelete = wantsDelete
                HapticDetentEngine.scrubTick()
            }
            if !wantsDelete, let parent = lockedParentAction {
                let subs = lockedSubSlices
                let parentCenterDeg = Double(parentIdx) * sliceSpan
                let totalFan = Double(subs.count) * ShakeWheelStudioGeometry.subSliceSpanDeg
                let fanStart = parentCenterDeg - totalFan / 2.0
                var rel = (angleDeg - fanStart).truncatingRemainder(dividingBy: 360.0)
                if rel < 0 { rel += 360.0 }
                let targetSub = min(max(Int(rel / ShakeWheelStudioGeometry.subSliceSpanDeg), 0), max(0, subs.count - 1))
                if targetSub != fromSubIdx {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        coordinator.radialWheelConfig.moveSubAction(in: parent, category: ui.selectedCategory, fromIndex: fromSubIdx, toIndex: targetSub)
                        ui.drag.source = .subSlice(parentIndex: parentIdx, subIndex: targetSub, action: subAction)
                    }
                    HapticDetentEngine.revolverDetent()
                    RevolverSoundEngine.shared.playDetentTick(stepIndex: targetSub)
                }
            }

        case .none:
            break
        }
    }

    func commitSpatialDrag(at location: CGPoint, wheelCenter: CGPoint) {
        let wasDeleting = ui.cursor.isDraggingOutToDelete
        let currentSource = ui.drag.source
        let subSlot = ui.drag.hoverSubInsertSlot
        let slot = ui.drag.hoverInsertSlot
        defer {
            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                ui.drag.source = nil
                ui.drag.hoverInsertSlot = nil
                ui.drag.hoverSubInsertSlot = nil
            }
            ui.cursor.isDraggingOutToDelete = false
        }

        switch currentSource {
        case .dock(let action):
            if let subSlot, let parent = lockedParentAction {
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    coordinator.radialWheelConfig.addSubAction(action, to: parent, in: ui.selectedCategory, at: subSlot)
                    ui.recentlyPlacedAction = action
                }
                HapticDetentEngine.stampConfirm()
                FeedbackSoundPlayer.playPinCue(enabled: coordinator.soundFeedbackEnabled)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(380))
                    if ui.recentlyPlacedAction == action {
                        withAnimation(.easeOut(duration: 0.16)) { ui.recentlyPlacedAction = nil }
                    }
                }
            } else if let slot {
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    coordinator.radialWheelConfig.insertAction(action, at: slot, in: ui.selectedCategory)
                    ui.recentlyPlacedAction = action
                }
                HapticDetentEngine.stampConfirm()
                FeedbackSoundPlayer.playPinCue(enabled: coordinator.soundFeedbackEnabled)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(380))
                    if ui.recentlyPlacedAction == action {
                        withAnimation(.easeOut(duration: 0.16)) { ui.recentlyPlacedAction = nil }
                    }
                }
            }

        case .wheelSlice(let idx, let action):
            if wasDeleting {
                removeLevel1Slice(action, atIndex: idx, poofAt: location)
            }

        case .subSlice(_, _, let subAction):
            if wasDeleting, let parent = lockedParentAction {
                removeLevel2SubSlice(subAction, from: parent, poofAt: location)
            }

        case .none:
            break
        }
    }

    // MARK: - Liquid Morph Tab Switch & True 120Hz Live Test Mode

    func switchKind(to newCategory: RadialWheelCategory) {
        guard newCategory != ui.selectedCategory else { return }
        let newIdx = ShakeWheelStudioGeometry.editableCategories.firstIndex(of: newCategory) ?? 0

        HapticDetentEngine.revolverDetent()
        RevolverSoundEngine.shared.playDetentTick(stepIndex: newIdx)

        withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
            ui.selectedParentIndex = nil
            ui.hover.editHoveredIndex = nil
            ui.hover.editHoveredSubIndex = nil
            resetTestSimulation()
            ui.wheelMorphRotation = 0
            ui.wheelMorphScale = 1.0
            ui.selectedCategory = newCategory
        }
    }

    func handleLiveTestHover(at localPt: CGPoint) {
        let c = ShakeWheelStudioGeometry.wheelCanvasSize / 2.0
        let dx = localPt.x - c
        let dy = localPt.y - c
        let r = hypot(dx, dy)

        // 1. Center Hub Undo Dwell (1:1 parity with real RadialMorphPanelController)
        if r < ShakeWheelStudioGeometry.innerRadius {
            if ui.testAppliedAction != nil {
                if !ui.hover.testIsHoveringCenterUndo {
                    startTestCenterHubUndoDwell()
                }
            } else if ui.hover.testHoveredIndex != nil || ui.hover.testHoveredSubIndex != nil || ui.hover.dwellStartTime != nil {
                resetTestHoverOnly()
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.testSubmenuParentIndex = nil
                }
                HapticDetentEngine.boundaryStop()
            }
            return
        }

        // Left center hub before Undo finished -> cancel hub undo dwell cleanly
        if ui.hover.testIsHoveringCenterUndo || ui.hover.centerUndoStartTime != nil {
            ui.testDwellTask?.cancel()
            ui.hover.testIsHoveringCenterUndo = false
            ui.hover.centerUndoStartTime = nil
        }

        // If user already confirmed an action and pulls outside the wheel, reset cleanly for the next live test
        if ui.testConfirmedIndex != nil || ui.testConfirmedSubIndex != nil {
            let exitRadius: CGFloat = (ui.testSubmenuParentIndex == nil) ? (ShakeWheelStudioGeometry.outerRadius + 22) : (ShakeWheelStudioGeometry.subOuterRadius + 16)
            if r > exitRadius {
                resetTestSimulation()
            }
            return
        }

        var angleDeg = atan2(dx, -dy) * 180.0 / .pi
        if angleDeg < 0 { angleDeg += 360.0 }
        let count = max(activeSlices.count, 1)
        let sliceSpan = 360.0 / Double(count)

        // 2. Level-2 Sub-Menu Outer Ring Hit-Test with ±12° angular forgiveness corridor
        if let parentIdx = ui.testSubmenuParentIndex,
           r >= (ShakeWheelStudioGeometry.outerRadius - 6) && r <= (ShakeWheelStudioGeometry.subOuterRadius + 14),
           activeSlices.indices.contains(parentIdx) {
            let subs = coordinator.radialWheelConfig.subSlices(for: activeSlices[parentIdx], in: ui.selectedCategory)
            if !subs.isEmpty {
                let parentCenterDeg = Double(parentIdx) * sliceSpan
                let totalFan = Double(subs.count) * ShakeWheelStudioGeometry.subSliceSpanDeg
                let fanStart = parentCenterDeg - totalFan / 2.0
                var rel = (angleDeg - fanStart).truncatingRemainder(dividingBy: 360.0)
                if rel < 0 { rel += 360.0 }
                if rel > 180.0 { rel -= 360.0 }
                if rel >= 0 && rel <= totalFan && r >= ShakeWheelStudioGeometry.outerRadius {
                    let subIdx = min(max(Int(rel / ShakeWheelStudioGeometry.subSliceSpanDeg), 0), subs.count - 1)
                    if ui.hover.testHoveredSubIndex != subIdx {
                        ui.hover.testHoveredSubIndex = subIdx
                        startTestDwell(for: subs[subIdx], isSub: true, parentIdx: parentIdx, subIdx: subIdx)
                    }
                    return
                } else if rel >= -12.0 && rel <= (totalFan + 12.0) && r >= ShakeWheelStudioGeometry.outerRadius {
                    return
                }
            }
        }

        // Outside outer ring -> clear hover & close sub-menu
        if r > ShakeWheelStudioGeometry.outerRadius {
            if ui.hover.testHoveredIndex != nil || ui.hover.testHoveredSubIndex != nil || ui.testSubmenuParentIndex != nil {
                resetTestHoverOnly()
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.testSubmenuParentIndex = nil
                }
            }
            return
        }

        // 3. Level-1 Annular Slice Hit-Test
        let idx = min(max(Int(((angleDeg + sliceSpan / 2.0).truncatingRemainder(dividingBy: 360.0)) / sliceSpan), 0), count - 1)
        if ui.hover.testHoveredIndex != idx || ui.hover.testHoveredSubIndex != nil {
            let changedParent = ui.hover.testHoveredIndex != idx
            ui.hover.testHoveredIndex = idx
            ui.hover.testHoveredSubIndex = nil
            if changedParent && ui.testSubmenuParentIndex != idx {
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.testSubmenuParentIndex = nil
                }
            }
            startTestDwell(for: activeSlices[idx], isSub: false, parentIdx: idx, subIdx: nil)
        }
    }

    func startTestCenterHubUndoDwell() {
        ui.testDwellTask?.cancel()
        ui.hover.testIsHoveringCenterUndo = true
        ui.hover.centerUndoStartTime = nil
        HapticDetentEngine.scrubTick()
        RevolverSoundEngine.shared.playDetentTick(stepIndex: 0)
        ui.testDwellTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, ui.hover.testIsHoveringCenterUndo else { return }
            HapticDetentEngine.scrubTick()
            let duration: TimeInterval = 0.56
            ui.hover.centerUndoDuration = duration
            ui.hover.centerUndoStartTime = Date()
            try? await Task.sleep(for: .milliseconds(Int(duration * 1000)))
            guard !Task.isCancelled, ui.hover.testIsHoveringCenterUndo else { return }
            completeTestCenterHubUndo()
        }
    }

    func completeTestCenterHubUndo() {
        ui.testDwellTask?.cancel()
        ui.testAppliedAction = nil
        ui.hover.testHoveredIndex = nil
        ui.testConfirmedIndex = nil
        ui.hover.testHoveredSubIndex = nil
        ui.testConfirmedSubIndex = nil
        ui.testSubmenuParentIndex = nil
        ui.hover.clearDwell()
        ui.hover.testIsHoveringCenterUndo = false
        ui.testDidUndoInHub = true
        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(950))
            ui.testDidUndoInHub = false
        }
    }

    func startTestDwell(for action: RadialMorphAction, isSub: Bool, parentIdx: Int, subIdx: Int?) {
        ui.testDwellTask?.cancel()
        ui.hover.dwellStartTime = nil
        HapticDetentEngine.scrubTick()
        RevolverSoundEngine.shared.playDetentTick(stepIndex: subIdx ?? parentIdx)
        let subs = coordinator.radialWheelConfig.subSlices(for: action, in: ui.selectedCategory)

        // Gateway slices (!isSub && !subs.isEmpty) bloom Level-2 at 120ms and NEVER dwell-fill directly.
        ui.testDwellTask = Task { @MainActor in
            if !isSub && !subs.isEmpty {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.testSubmenuParentIndex = parentIdx
                }
                HapticDetentEngine.scrubTick()
                RevolverSoundEngine.shared.playDetentTick(stepIndex: parentIdx + 1)
                return
            }
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            HapticDetentEngine.scrubTick()
            // Native 120Hz ProMotion dwell sweep via TimelineView(.animation) — zero SwiftUI polling ticks!
            let duration: TimeInterval = 0.78
            ui.hover.dwellDuration = duration
            ui.hover.dwellStartTime = Date()
            try? await Task.sleep(for: .milliseconds(Int(duration * 1000)))
            guard !Task.isCancelled else { return }
            confirmTestAction(action, parentIdx: parentIdx, subIdx: subIdx)
        }
    }

    func confirmTestAction(_ action: RadialMorphAction, parentIdx: Int, subIdx: Int?) {
        ui.testDwellTask?.cancel()
        ui.hover.clearDwell()
        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
            ui.testConfirmedIndex = (subIdx == nil) ? parentIdx : nil
            ui.testConfirmedSubIndex = subIdx
            ui.testAppliedAction = action
            ui.hover.testIsHoveringCenterUndo = false
            ui.testDidUndoInHub = false
        }
        HapticDetentEngine.stampConfirm()
        FeedbackSoundPlayer.playCopyCue(enabled: coordinator.soundFeedbackEnabled)
    }

    func resetTestHoverOnly() {
        ui.testDwellTask?.cancel()
        ui.hover.testHoveredIndex = nil
        ui.hover.testHoveredSubIndex = nil
        ui.hover.clearDwell()
        ui.hover.testIsHoveringCenterUndo = false
    }

    func resetTestSimulation() {
        resetTestHoverOnly()
        ui.testSubmenuParentIndex = nil
        ui.testConfirmedIndex = nil
        ui.testConfirmedSubIndex = nil
        ui.testAppliedAction = nil
        ui.testDidUndoInHub = false
    }
}
