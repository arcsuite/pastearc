import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Full-Screen Spatial Shake Wheel Studio (True 120Hz ProMotion Architecture):
/// - Zero full-screen `.behindWindow` `NSVisualEffectView` Gaussian blur pass (GPU-native studio vignette renders in <0.1ms)
/// - Isolated `ShakeStudioHoverState`, `ShakeStudioDragState`, `ShakeStudioDragCursorState` & `ShakeStudioSnapBurstState`
///   so hovering, dragging, slot-crossing, dwelling, and Thanos bursts NEVER re-render the backdrop or top header capsules
/// - Single O(1) polar-coordinate hover, tap, drag, and context-menu router (zero stacked 640x640 Bezier `.contentShape` hit-tests)
/// - Stable `id: \.element.id` slice identity for silky 120Hz slice reordering
/// - Zero live per-frame Gaussian `.shadow()` passes inside 120Hz `TimelineView(.animation)` dwell/undo arcs.
struct ShakeWheelStudioView: View {
    @Bindable var coordinator: AppCoordinator
    let onClose: () -> Void
    let ui: ShakeWheelStudioState

    @Namespace var tabNamespace
    @Namespace var modeNamespace
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.colorSchemeContrast) var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency

    init(
        coordinator: AppCoordinator,
        initialCategory: RadialWheelCategory = .image,
        onClose: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.onClose = onClose
        self.ui = ShakeWheelStudioState(initialCategory: initialCategory)
    }

    var activeSlices: [RadialMorphAction] {
        coordinator.radialWheelConfig.slices(for: ui.selectedCategory)
    }

    var catalogActions: [RadialMorphAction] {
        RadialMorphAction.catalog(for: ui.selectedCategory)
    }

    var lockedParentAction: RadialMorphAction? {
        guard let idx = ui.selectedParentIndex, activeSlices.indices.contains(idx) else { return nil }
        return activeSlices[idx]
    }

    var lockedSubSlices: [RadialMorphAction] {
        guard let parent = lockedParentAction else { return [] }
        return coordinator.radialWheelConfig.subSlices(for: parent, in: ui.selectedCategory)
    }

    var body: some View {
        GeometryReader { geo in
            // Window is sized strictly to screen.visibleFrame (never overlaps macOS Dock or Menu Bar)
            let availableH = max(440, geo.size.height - (ui.isTestMode ? 104 : 186))
            let responsiveScale = min(1.0, availableH / ShakeWheelStudioGeometry.wheelCanvasSize)
            let wheelCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2 - (ui.isTestMode ? 0 : 12))

            ZStack {
                // 1. Zero-blur GPU-native studio backdrop sized to visibleFrame (eliminates 4.2M-pixel WindowServer blur pass)
                StudioCanvasBackdropView(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if ui.selectedParentIndex != nil {
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                ui.selectedParentIndex = nil
                            }
                        }
                    }

                // 2. Isolated Hero Center Shake Wheel (observes ui.hover & ui.drag internally -> zero chrome/backdrop invalidation)
                StudioHeroWheelStageView(
                    coordinator: coordinator,
                    ui: ui,
                    hover: ui.hover,
                    drag: ui.drag,
                    wheelCenter: wheelCenter,
                    wheelScale: responsiveScale,
                    onEditHover: { pt in handleEditHover(at: pt) },
                    onLiveTestHover: { pt in handleLiveTestHover(at: pt) },
                    onResetTestHover: { resetTestHoverOnly() },
                    onTapWheel: { pt in handleWheelTap(at: pt) },
                    onRemoveLevel1: { action, idx, pt in removeLevel1Slice(action, atIndex: idx, poofAt: pt) },
                    onRemoveLevel2: { sub, parent, pt in removeLevel2SubSlice(sub, from: parent, poofAt: pt) },
                    onBeginDrag: { loc in beginWheelDragIfNeeded(at: loc, wheelCenter: wheelCenter, wheelScale: responsiveScale) },
                    onUpdateDrag: { loc in updateSpatialDrag(at: loc, wheelCenter: wheelCenter, wheelScale: responsiveScale) },
                    onCommitDrag: { loc in commitSpatialDrag(at: loc, wheelCenter: wheelCenter) }
                )
                .position(wheelCenter)
                .rotationEffect(.degrees(ui.wheelMorphRotation))
                .scaleEffect((ui.isAppeared ? ui.wheelMorphScale : 0.78) * responsiveScale)
                .opacity(ui.isAppeared ? 1.0 : 0.0)
                .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: ui.isTestMode)

                // 3. Symmetrical 3-Zone Top Floating Header (zero hover/drag/snap invalidation)
                VStack {
                    Group {
                        if geo.size.width >= 1060 {
                            ZStack {
                                contentTypeTabsCapsule
                                HStack {
                                    utilityControlsCapsule(wheelCenter: wheelCenter)
                                    Spacer()
                                    modeSwitchCapsule
                                }
                            }
                        } else {
                            HStack(spacing: 10) {
                                utilityControlsCapsule(wheelCenter: wheelCenter)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    contentTypeTabsCapsule
                                }
                                .frame(maxWidth: .infinity)
                                modeSwitchCapsule
                            }
                        }
                    }
                    .padding(.top, 16)
                    .padding(.horizontal, 20)
                    Spacer()
                }
                .opacity(ui.isAppeared ? 1.0 : 0.0)
                .offset(y: ui.isAppeared ? 0 : -10)

                // 4. Bottom Floating Action Dock (scoped transition — never animates backdrop)
                VStack {
                    Spacer()
                    if !ui.isTestMode {
                        bottomActionDock(wheelCenter: wheelCenter, wheelScale: responsiveScale)
                            .padding(.bottom, 16)
                            .padding(.horizontal, 20)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .opacity(ui.isAppeared ? 1.0 : 0.0)
                .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: ui.isTestMode)

                // 5. Isolated 120Hz Floating Drag Overlay (observes ui.drag & ui.cursor ONLY)
                FloatingStudioDragOverlayHost(drag: ui.drag, cursor: ui.cursor)
                    .zIndex(200)

                // 6. Isolated Thanos Snap Particle Poof (observes ui.snap ONLY)
                StudioSnapBurstLayerView(snap: ui.snap)
                    .zIndex(210)
            }
            .coordinateSpace(name: "ShakeStudioSpace")
            .onAppear {
                withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.32, dampingFraction: 0.82)) {
                    ui.isAppeared = true
                }
            }
            .onDisappear {
                ui.testDwellTask?.cancel()
            }
            // Full Keyboard Access: Left/Right select slice, Option+Left/Right reorder, Return toggle Level-2 sub-menu, Delete vaporize
            .focusable()
            .onKeyPress(.leftArrow) {
                guard !ui.isTestMode, !activeSlices.isEmpty else { return .ignored }
                let current = ui.hover.editHoveredIndex ?? ui.selectedParentIndex ?? 0
                let target = (current - 1 + activeSlices.count) % activeSlices.count
                if NSEvent.modifierFlags.contains(.option) {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        coordinator.radialWheelConfig.moveAction(in: ui.selectedCategory, fromIndex: current, toIndex: target)
                        ui.hover.editHoveredIndex = target
                        if ui.selectedParentIndex == current { ui.selectedParentIndex = target }
                    }
                } else {
                    ui.hover.editHoveredIndex = target
                }
                HapticDetentEngine.revolverDetent()
                RevolverSoundEngine.shared.playDetentTick(stepIndex: target)
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !ui.isTestMode, !activeSlices.isEmpty else { return .ignored }
                let current = ui.hover.editHoveredIndex ?? ui.selectedParentIndex ?? -1
                let target = (current + 1) % activeSlices.count
                if NSEvent.modifierFlags.contains(.option), current >= 0 {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        coordinator.radialWheelConfig.moveAction(in: ui.selectedCategory, fromIndex: current, toIndex: target)
                        ui.hover.editHoveredIndex = target
                        if ui.selectedParentIndex == current { ui.selectedParentIndex = target }
                    }
                } else {
                    ui.hover.editHoveredIndex = target
                }
                HapticDetentEngine.revolverDetent()
                RevolverSoundEngine.shared.playDetentTick(stepIndex: target)
                return .handled
            }
            .onKeyPress(.upArrow) {
                guard !ui.isTestMode, ui.selectedParentIndex != nil else { return .ignored }
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.selectedParentIndex = nil
                }
                HapticDetentEngine.scrubTick()
                return .handled
            }
            .onKeyPress(.downArrow) {
                guard !ui.isTestMode, let idx = ui.hover.editHoveredIndex, activeSlices.indices.contains(idx) else { return .ignored }
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.selectedParentIndex = idx
                }
                HapticDetentEngine.scrubTick()
                RevolverSoundEngine.shared.playDetentTick(stepIndex: idx)
                return .handled
            }
            .onKeyPress(.return) {
                guard !ui.isTestMode, let idx = ui.hover.editHoveredIndex, activeSlices.indices.contains(idx) else { return .ignored }
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    ui.selectedParentIndex = (ui.selectedParentIndex == idx) ? nil : idx
                }
                HapticDetentEngine.scrubTick()
                RevolverSoundEngine.shared.playDetentTick(stepIndex: idx)
                return .handled
            }
            .onKeyPress(.delete) {
                guard !ui.isTestMode, let idx = ui.hover.editHoveredIndex ?? ui.selectedParentIndex, activeSlices.indices.contains(idx) else { return .ignored }
                removeLevel1Slice(activeSlices[idx], atIndex: idx, poofAt: wheelCenter)
                return .handled
            }
        }
    }
}

// MARK: - Zero-Blur GPU-Native Studio Canvas Backdrop

private struct StudioCanvasBackdropView: View {
    let colorScheme: ColorScheme
    let reduceTransparency: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        ZStack {
            if reduceTransparency {
                shape.fill(colorScheme == .dark ? Color(red: 0.08, green: 0.085, blue: 0.10) : Color(red: 0.94, green: 0.95, blue: 0.97))
            } else {
                shape.fill(
                    RadialGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.92),
                                Color(red: 0.05, green: 0.055, blue: 0.075).opacity(0.95)
                            ]
                            : [
                                Color(red: 0.97, green: 0.975, blue: 0.99).opacity(0.94),
                                Color(red: 0.91, green: 0.925, blue: 0.95).opacity(0.96)
                            ],
                        center: .center,
                        startRadius: 60,
                        endRadius: 900
                    )
                )
            }
            shape.strokeBorder(
                colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12),
                lineWidth: 1.0
            )
        }
    }
}

// MARK: - Isolated Thanos Snap Burst Leaf

private struct StudioSnapBurstLayerView: View {
    let snap: ShakeStudioSnapBurstState

    var body: some View {
        Color.clear
            .frame(width: 110, height: 74)
            .overlay(ThanosMicroBurstOverlay(trigger: snap.trigger, tint: snap.tint))
            .position(snap.location)
            .allowsHitTesting(false)
    }
}

// MARK: - Isolated 120Hz Hero Wheel Stage (Single O(1) Polar Input Router + Stable Slice IDs)

private struct StudioHeroWheelStageView: View {
    @Bindable var coordinator: AppCoordinator
    let ui: ShakeWheelStudioState
    let hover: ShakeStudioHoverState
    let drag: ShakeStudioDragState
    let wheelCenter: CGPoint
    let wheelScale: CGFloat
    let onEditHover: (CGPoint) -> Void
    let onLiveTestHover: (CGPoint) -> Void
    let onResetTestHover: () -> Void
    let onTapWheel: (CGPoint) -> Void
    let onRemoveLevel1: (RadialMorphAction, Int, CGPoint) -> Void
    let onRemoveLevel2: (RadialMorphAction, RadialMorphAction, CGPoint) -> Void
    let onBeginDrag: (CGPoint) -> Void
    let onUpdateDrag: (CGPoint) -> Void
    let onCommitDrag: (CGPoint) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var labelScale: CGFloat {
        min(max(coordinator.userFontScale, 0.90), 1.15)
    }

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    private let wheelCanvasSize = ShakeWheelStudioGeometry.wheelCanvasSize
    private let innerRadius = ShakeWheelStudioGeometry.innerRadius
    private let outerRadius = ShakeWheelStudioGeometry.outerRadius
    private let subInnerRadius = ShakeWheelStudioGeometry.subInnerRadius
    private let subOuterRadius = ShakeWheelStudioGeometry.subOuterRadius
    private let subSliceSpanDeg = ShakeWheelStudioGeometry.subSliceSpanDeg
    private let sliceGapDeg = ShakeWheelStudioGeometry.sliceGapDeg
    private let subSliceGapDeg = ShakeWheelStudioGeometry.subSliceGapDeg

    private var activeSlices: [RadialMorphAction] {
        coordinator.radialWheelConfig.slices(for: ui.selectedCategory)
    }

    private var testActiveHoveredAction: RadialMorphAction? {
        if let parentIdx = ui.testSubmenuParentIndex,
           let subIdx = hover.testHoveredSubIndex,
           activeSlices.indices.contains(parentIdx) {
            let subs = coordinator.radialWheelConfig.subSlices(for: activeSlices[parentIdx], in: ui.selectedCategory)
            if subs.indices.contains(subIdx) { return subs[subIdx] }
        }
        if let idx = hover.testHoveredIndex, activeSlices.indices.contains(idx) {
            return activeSlices[idx]
        }
        return nil
    }

    var body: some View {
        let actions = activeSlices
        let count = max(actions.count, 1)
        let sliceSpan = 360.0 / Double(count)
        let c = wheelCanvasSize / 2.0
        let hasAnyConfirmed = ui.isTestMode && (ui.testConfirmedIndex != nil || ui.testConfirmedSubIndex != nil)

        ZStack {
            // Subtle magnetic insertion ring highlight when dragging a dock chip over Level-1
            if case .dock = drag.source, drag.hoverInsertSlot != nil {
                Circle()
                    .strokeBorder(ColorTokens.accent.opacity(0.48), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .frame(width: outerRadius * 2 + 14, height: outerRadius * 2 + 14)
                    .allowsHitTesting(false)
            }

            // Level-1 Hero Annular Slices (stable `id: \.element.id` for silky 120Hz reorder, zero per-slice Bezier hit-tests!)
            ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
                let magneticGapShift = ShakeWheelStudioGeometry.magneticAngularOffset(
                    forSliceIndex: idx,
                    totalCount: count,
                    dragSource: drag.source,
                    hoverInsertSlot: drag.hoverInsertSlot
                )
                let centerDeg = -90.0 + Double(idx) * sliceSpan + magneticGapShift
                let startDeg = centerDeg - sliceSpan / 2.0 + sliceGapDeg / 2.0
                let endDeg = centerDeg + sliceSpan / 2.0 - sliceGapDeg / 2.0
                let midRad = centerDeg * .pi / 180.0

                let isSelectedParent = (!ui.isTestMode && ui.selectedParentIndex == idx) || (ui.isTestMode && ui.testSubmenuParentIndex == idx)
                let isTestHovered = ui.isTestMode && hover.testHoveredIndex == idx && hover.testHoveredSubIndex == nil
                let isTestConfirmed = ui.isTestMode && ui.testConfirmedIndex == idx
                let isSubParentOfConfirmed = ui.isTestMode && ui.testConfirmedSubIndex != nil && ui.testSubmenuParentIndex == idx
                let isEditHovered = !ui.isTestMode && hover.editHoveredIndex == idx && drag.source == nil
                let isBeingDragged: Bool = {
                    if case .wheelSlice(let dIdx, _) = drag.source, dIdx == idx { return true }
                    return false
                }()
                let isJustPlaced = !ui.isTestMode && ui.recentlyPlacedAction == action
                let subCount = coordinator.radialWheelConfig.subSlices(for: action, in: ui.selectedCategory).count
                let tint = RadialTintResolver.color(for: action.tint)
                let popOut: CGFloat = isTestConfirmed ? 14 : (isJustPlaced ? 11 : (isTestHovered ? 10 : (isSelectedParent ? 10 : (isEditHovered ? 5 : 0))))
                let labelR: CGFloat = (innerRadius + outerRadius) / 2.0 + ((isTestHovered || isEditHovered) ? 3 : 0)

                let shape = RoundedAnnularSlice(
                    startAngle: .degrees(startDeg),
                    endAngle: .degrees(endDeg),
                    innerRadius: innerRadius,
                    outerRadius: outerRadius,
                    cornerRadius: 18
                )

                ZStack {
                    heroSliceFill(
                        shape: shape,
                        tint: tint,
                        isHighlighted: isTestHovered || isSelectedParent,
                        isConfirmed: isTestConfirmed,
                        isSoftHover: isEditHovered && !isSelectedParent
                    )

                    // 120Hz Display-Linked Hover-Dwell Outer Arc Progress Ring + Zero-Blur Photon Orb
                    if (isTestHovered && hover.dwellStartTime != nil) || isTestConfirmed {
                        StudioDwellArcOverlay(
                            startDeg: startDeg + 3.0,
                            endDeg: endDeg - 3.0,
                            arcRadius: outerRadius + 7.5,
                            canvasCenter: c,
                            tint: tint,
                            isConfirmed: isTestConfirmed,
                            dwellStartTime: hover.dwellStartTime,
                            dwellDuration: hover.dwellDuration,
                            lineWidth: 4.0,
                            orbSize: 8.0,
                            colorScheme: colorScheme,
                            reduceMotion: reduceMotion
                        )
                    }

                    // Clean Icon + Short Label + Sub-menu dots
                    VStack(spacing: 5) {
                        Image(systemName: isTestConfirmed ? "checkmark.circle.fill" : action.symbolName)
                            .font(.system(size: (isTestHovered || isTestConfirmed) ? 25 : (count >= 7 ? 20 : 22.5), weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle((isTestHovered || isSelectedParent || isTestConfirmed) ? .white : tint)
                            .nativeBounceByLayer(value: isJustPlaced)

                        Text(action.shortLabel)
                            .font(.system(size: (count >= 7 ? 11.5 : 13) * labelScale, weight: (isTestHovered || isSelectedParent) ? .bold : .semibold))
                            .foregroundStyle((isTestHovered || isSelectedParent || isTestConfirmed) ? .white : ColorTokens.primaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)

                        if subCount > 0 {
                            HStack(spacing: 3) {
                                ForEach(0..<min(subCount, 4), id: \.self) { _ in
                                    Circle().frame(width: 3.5, height: 3.5)
                                }
                            }
                            .foregroundStyle(((isTestHovered || isSelectedParent || isTestConfirmed) ? Color.white : tint).opacity(0.82))
                        }
                    }
                    .frame(width: count >= 7 ? 76 : 98)
                    .position(x: c + cos(midRad) * labelR, y: c + sin(midRad) * labelR)
                }
                .frame(width: wheelCanvasSize, height: wheelCanvasSize)
                .offset(x: cos(midRad) * popOut, y: sin(midRad) * popOut)
                .scaleEffect(isTestConfirmed ? 1.055 : (isJustPlaced ? 1.045 : (hasAnyConfirmed ? 0.92 : 1.0)))
                .opacity(
                    isBeingDragged
                        ? 0.28
                        : (((ui.testConfirmedIndex != nil && !isTestConfirmed) || (ui.testConfirmedSubIndex != nil && !isSubParentOfConfirmed)) ? 0.36 : 1.0)
                )
                .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: popOut)
                .allowsHitTesting(false)
            }

            // Morphing preview slice blooming inside the magnetic gap when dragging from Dock onto Level-1
            if case .dock(let draggedAction) = drag.source, let slot = drag.hoverInsertSlot {
                let previewCenterDeg = -90.0 + (Double(slot) - 0.5) * sliceSpan
                let previewHalfSpan = min(14.0, sliceSpan * 0.24)
                let previewRad = previewCenterDeg * .pi / 180.0
                let previewTint = RadialTintResolver.color(for: draggedAction.tint)
                let previewShape = RoundedAnnularSlice(
                    startAngle: .degrees(previewCenterDeg - previewHalfSpan),
                    endAngle: .degrees(previewCenterDeg + previewHalfSpan),
                    innerRadius: innerRadius + 2,
                    outerRadius: outerRadius + 4,
                    cornerRadius: 14
                )
                ZStack {
                    previewShape
                        .fill(previewTint.opacity(colorScheme == .dark ? 0.34 : 0.24))
                    previewShape
                        .stroke(
                            previewTint.opacity(0.90),
                            style: StrokeStyle(lineWidth: 1.6, dash: [5, 3])
                        )
                    Image(systemName: draggedAction.symbolName)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(previewTint)
                        .position(
                            x: c + cos(previewRad) * ((innerRadius + outerRadius) / 2.0),
                            y: c + sin(previewRad) * ((innerRadius + outerRadius) / 2.0)
                        )
                }
                .frame(width: wheelCanvasSize, height: wheelCanvasSize)
                .transition(.scale(scale: 0.72).combined(with: .opacity))
                .allowsHitTesting(false)
            }

            // Level-2 Outer Sub-Menu Fan Arc
            if let parentIdx = ui.isTestMode ? ui.testSubmenuParentIndex : ui.selectedParentIndex,
               actions.indices.contains(parentIdx) {
                let parentAction = actions[parentIdx]
                let subActions = coordinator.radialWheelConfig.subSlices(for: parentAction, in: ui.selectedCategory)
                let parentCenterDeg = -90.0 + Double(parentIdx) * sliceSpan

                if subActions.isEmpty && !ui.isTestMode {
                    let dropStart = parentCenterDeg - 26.0
                    let dropEnd = parentCenterDeg + 26.0
                    let midRad = parentCenterDeg * .pi / 180.0
                    let dropShape = RoundedAnnularSlice(
                        startAngle: .degrees(dropStart),
                        endAngle: .degrees(dropEnd),
                        innerRadius: subInnerRadius,
                        outerRadius: subOuterRadius,
                        cornerRadius: 14
                    )
                    ZStack {
                        dropShape
                            .fill(drag.hoverSubInsertSlot != nil ? ColorTokens.accent.opacity(0.28) : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                        dropShape
                            .stroke(
                                drag.hoverSubInsertSlot != nil ? ColorTokens.accent : Color.primary.opacity(0.28),
                                style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                            )
                        VStack(spacing: 3) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(ColorTokens.accent)
                            Text("Drop Sub-Action")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(ColorTokens.primaryText)
                        }
                        .position(
                            x: c + cos(midRad) * ((subInnerRadius + subOuterRadius) / 2.0),
                            y: c + sin(midRad) * ((subInnerRadius + subOuterRadius) / 2.0)
                        )
                    }
                    .frame(width: wheelCanvasSize, height: wheelCanvasSize)
                    .transition(.scale(scale: 0.84).combined(with: .opacity))
                    .allowsHitTesting(false)
                } else {
                    let totalFan = Double(subActions.count) * subSliceSpanDeg
                    let fanStart = parentCenterDeg - totalFan / 2.0

                    ForEach(Array(subActions.enumerated()), id: \.element.id) { subIdx, subAction in
                        let subGapShift = ShakeWheelStudioGeometry.magneticSubAngularOffset(
                            forSubIndex: subIdx,
                            dragSource: drag.source,
                            hoverSubInsertSlot: drag.hoverSubInsertSlot
                        )
                        let subCenterDeg = fanStart + (Double(subIdx) + 0.5) * subSliceSpanDeg + subGapShift
                        let subStartDeg = subCenterDeg - subSliceSpanDeg / 2.0 + subSliceGapDeg / 2.0
                        let subEndDeg = subCenterDeg + subSliceSpanDeg / 2.0 - subSliceGapDeg / 2.0
                        let subMidRad = subCenterDeg * .pi / 180.0
                        let isSubTestHovered = ui.isTestMode && hover.testHoveredSubIndex == subIdx
                        let isSubTestConfirmed = ui.isTestMode && ui.testConfirmedSubIndex == subIdx
                        let isSubJustPlaced = !ui.isTestMode && ui.recentlyPlacedAction == subAction
                        let isSubEditHovered = !ui.isTestMode && (hover.editHoveredSubIndex == subIdx && drag.source == nil)
                        let subTint = RadialTintResolver.color(for: subAction.tint)
                        let subLabelR = (subInnerRadius + subOuterRadius) / 2.0
                        let subPopOut: CGFloat = isSubTestConfirmed ? 11 : (isSubJustPlaced ? 9 : (isSubTestHovered ? 8 : (isSubEditHovered ? 4 : 0)))
                        let subShape = RoundedAnnularSlice(
                            startAngle: .degrees(subStartDeg),
                            endAngle: .degrees(subEndDeg),
                            innerRadius: subInnerRadius,
                            outerRadius: subOuterRadius,
                            cornerRadius: 15
                        )
                        let isSubDragged: Bool = {
                            if case .subSlice(_, let dSub, _) = drag.source, dSub == subIdx { return true }
                            return false
                        }()

                        ZStack {
                            heroSliceFill(
                                shape: subShape,
                                tint: subTint,
                                isHighlighted: isSubTestHovered || (!ui.isTestMode && drag.hoverSubInsertSlot == subIdx),
                                isConfirmed: isSubTestConfirmed,
                                isSoftHover: isSubEditHovered && drag.hoverSubInsertSlot == nil
                            )

                            // 120Hz Display-Linked Level-2 Outer Dwell Progress Arc
                            if (isSubTestHovered && hover.dwellStartTime != nil) || isSubTestConfirmed {
                                StudioDwellArcOverlay(
                                    startDeg: subStartDeg + 2.0,
                                    endDeg: subEndDeg - 2.0,
                                    arcRadius: subOuterRadius + 6.0,
                                    canvasCenter: c,
                                    tint: subTint,
                                    isConfirmed: isSubTestConfirmed,
                                    dwellStartTime: hover.dwellStartTime,
                                    dwellDuration: hover.dwellDuration,
                                    lineWidth: 3.6,
                                    orbSize: 7.0,
                                    colorScheme: colorScheme,
                                    reduceMotion: reduceMotion
                                )
                            }

                            VStack(spacing: 3) {
                                Image(systemName: isSubTestConfirmed ? "checkmark.circle.fill" : subAction.symbolName)
                                    .font(.system(size: (isSubTestHovered || isSubTestConfirmed) ? 18 : 16, weight: .semibold))
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle((isSubTestHovered || isSubTestConfirmed) ? .white : subTint)
                                    .nativeBounceByLayer(value: isSubJustPlaced)
                                Text(subAction.shortLabel)
                                    .font(.system(size: 10 * labelScale, weight: (isSubTestHovered || isSubTestConfirmed) ? .bold : .semibold))
                                    .foregroundStyle((isSubTestHovered || isSubTestConfirmed) ? .white : ColorTokens.primaryText)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.72)
                            }
                            .frame(width: 84)
                            .position(x: c + cos(subMidRad) * subLabelR, y: c + sin(subMidRad) * subLabelR)
                        }
                        .frame(width: wheelCanvasSize, height: wheelCanvasSize)
                        .offset(x: cos(subMidRad) * subPopOut, y: sin(subMidRad) * subPopOut)
                        .scaleEffect(isSubJustPlaced ? 1.05 : 1.0)
                        .opacity(isSubDragged ? 0.24 : 1.0)
                        .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: subPopOut)
                        .allowsHitTesting(false)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.42).combined(with: .opacity),
                            removal: .scale(scale: 0.28).combined(with: .opacity)
                        ))
                    }

                    // Glowing magnetic insertion beam when dragging a Dock item onto Level-2 sub-menu
                    if case .dock = drag.source, let subSlot = drag.hoverSubInsertSlot {
                        let beamDeg = fanStart + Double(subSlot) * subSliceSpanDeg
                        let beamRad = beamDeg * .pi / 180.0
                        Capsule()
                            .fill(ColorTokens.accent)
                            .frame(width: 3.5, height: subOuterRadius - subInnerRadius - 10)
                            .rotationEffect(.degrees(beamDeg + 90))
                            .position(
                                x: c + cos(beamRad) * ((subInnerRadius + subOuterRadius) / 2.0),
                                y: c + sin(beamRad) * ((subInnerRadius + subOuterRadius) / 2.0)
                            )
                            .allowsHitTesting(false)
                    }
                }
            }

            // Center Floating Specular Core Hub (static shadow, zero nested blur)
            studioCenterHub(count: count)
                .scaleEffect(
                    ui.testDidUndoInHub ? 1.10
                        : (hover.testIsHoveringCenterUndo ? 1.08 : (ui.testAppliedAction != nil ? 1.03 : (hover.testHoveredIndex != nil ? 1.04 : 1.0)))
                )
                .animation(ProMotionPhysics.tactileMorph(reduceMotion: reduceMotion), value: hover.testIsHoveringCenterUndo)
                .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: ui.testDidUndoInHub)
                .allowsHitTesting(false)
        }
        .frame(width: wheelCanvasSize, height: wheelCanvasSize)
        // Single O(1) polar hit-test surface for hover, tap, drag, AND right-click context menu!
        .contentShape(Circle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let pt):
                if ui.isTestMode {
                    onLiveTestHover(pt)
                } else {
                    onEditHover(pt)
                }
            case .ended:
                if ui.isTestMode {
                    if ui.testConfirmedIndex != nil || ui.testConfirmedSubIndex != nil {
                        onResetTestHover()
                        ui.testSubmenuParentIndex = nil
                        ui.testConfirmedIndex = nil
                        ui.testConfirmedSubIndex = nil
                        ui.testAppliedAction = nil
                        ui.testDidUndoInHub = false
                    } else {
                        onResetTestHover()
                    }
                } else {
                    hover.editHoveredIndex = nil
                    hover.editHoveredSubIndex = nil
                }
            }
        }
        .gesture(
            SpatialTapGesture(coordinateSpace: .local)
                .onEnded { value in
                    guard drag.source == nil else { return }
                    onTapWheel(value.location)
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("ShakeStudioSpace"))
                .onChanged { value in
                    guard !ui.isTestMode else { return }
                    if drag.source == nil {
                        onBeginDrag(value.startLocation)
                    }
                    if drag.source != nil {
                        onUpdateDrag(value.location)
                    }
                }
                .onEnded { value in
                    guard !ui.isTestMode, drag.source != nil else { return }
                    onCommitDrag(value.location)
                }
        )
        .contextMenu {
            if !ui.isTestMode {
                if let parentIdx = ui.selectedParentIndex,
                   let subIdx = hover.editHoveredSubIndex,
                   actions.indices.contains(parentIdx) {
                    let parentAction = actions[parentIdx]
                    let subs = coordinator.radialWheelConfig.subSlices(for: parentAction, in: ui.selectedCategory)
                    if subs.indices.contains(subIdx) {
                        let subAction = subs[subIdx]
                        let parentCenterDeg = -90.0 + Double(parentIdx) * sliceSpan
                        let totalFan = Double(subs.count) * subSliceSpanDeg
                        let subCenterDeg = (parentCenterDeg - totalFan / 2.0) + (Double(subIdx) + 0.5) * subSliceSpanDeg
                        let subRad = subCenterDeg * .pi / 180.0
                        let subMidR = ((subInnerRadius + subOuterRadius) / 2.0) * wheelScale
                        let poofPoint = CGPoint(
                            x: wheelCenter.x + cos(subRad) * subMidR,
                            y: wheelCenter.y + sin(subRad) * subMidR
                        )
                        Button(role: .destructive) {
                            onRemoveLevel2(subAction, parentAction, poofPoint)
                        } label: {
                            Label("Remove \"\(subAction.shortLabel)\"", systemImage: "trash")
                        }
                    }
                } else if let idx = hover.editHoveredIndex ?? ui.selectedParentIndex,
                          actions.indices.contains(idx) {
                    let action = actions[idx]
                    let subCount = coordinator.radialWheelConfig.subSlices(for: action, in: ui.selectedCategory).count
                    let centerRad = (-90.0 + Double(idx) * sliceSpan) * .pi / 180.0
                    let sliceMidR = ((innerRadius + outerRadius) / 2.0) * wheelScale
                    let poofPoint = CGPoint(
                        x: wheelCenter.x + cos(centerRad) * sliceMidR,
                        y: wheelCenter.y + sin(centerRad) * sliceMidR
                    )
                    Button {
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            ui.selectedParentIndex = (ui.selectedParentIndex == idx) ? nil : idx
                        }
                        HapticDetentEngine.scrubTick()
                    } label: {
                        Label(
                            ui.selectedParentIndex == idx ? "Close Sub-Menu" : "Edit Sub-Menu (\(subCount))",
                            systemImage: "circle.hexagongrid"
                        )
                    }
                    if actions.count > RadialWheelConfiguration.minSlices {
                        Divider()
                        Button(role: .destructive) {
                            onRemoveLevel1(action, idx, poofPoint)
                        } label: {
                            Label("Remove \"\(action.shortLabel)\"", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private func heroSliceFill(
        shape: RoundedAnnularSlice,
        tint: Color,
        isHighlighted: Bool,
        isConfirmed: Bool,
        isSoftHover: Bool = false
    ) -> some View {
        ZStack {
            if isHighlighted || isConfirmed {
                shape.fill(
                    LinearGradient(
                        colors: isConfirmed
                            ? [Color(nsColor: .systemGreen).opacity(0.95), tint.opacity(0.86)]
                            : [tint.opacity(0.92), tint.opacity(0.76)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            } else {
                shape.fill(
                    colorScheme == .dark
                        ? Color(red: 0.14, green: 0.15, blue: 0.18).opacity(isSoftHover ? 0.92 : 0.84)
                        : Color.white.opacity(isSoftHover ? 0.96 : 0.88)
                )
                if isSoftHover {
                    shape.fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.11))
                }
            }

            shape.stroke(
                LinearGradient(
                    colors: isHighContrast
                        ? [
                            isHighlighted ? Color.white : Color.primary.opacity(0.62),
                            isHighlighted ? tint : Color.primary.opacity(0.45)
                        ]
                        : [
                            isHighlighted
                                ? Color.white.opacity(0.92)
                                : (isSoftHover
                                    ? tint.opacity(0.75)
                                    : (colorScheme == .dark ? Color.white.opacity(0.26) : Color.white.opacity(0.96))),
                            isHighlighted
                                ? tint.opacity(0.60)
                                : (colorScheme == .dark ? Color.black.opacity(0.55) : Color.black.opacity(0.16))
                        ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: isHighContrast ? 1.65 : (isHighlighted ? 1.45 : (isSoftHover ? 1.25 : 1.0))
            )
        }
    }

    private func studioCenterHub(count: Int) -> some View {
        let hoveredAction = ui.isTestMode ? testActiveHoveredAction : nil
        let isConfirmed = ui.isTestMode && (ui.testConfirmedIndex != nil || ui.testConfirmedSubIndex != nil)
        let isHoveringUndo = ui.isTestMode && hover.testIsHoveringCenterUndo
        let undoTint = Color(nsColor: .systemOrange)
        let hubTint: Color = isHoveringUndo
            ? undoTint
            : (ui.testDidUndoInHub
                ? ColorTokens.accent
                : (isConfirmed
                    ? Color(nsColor: .systemGreen)
                    : (hoveredAction.map { RadialTintResolver.color(for: $0.tint) } ?? ColorTokens.accent)))

        let activeAngleIdx: Int? = ui.isTestMode ? hover.testHoveredIndex : (ui.selectedParentIndex ?? hover.editHoveredIndex)
        let hoveredAngleRad: Double? = activeAngleIdx.map { idx in
            (-90.0 + Double(idx) * (360.0 / Double(max(count, 1)))) * .pi / 180.0
        }
        let rimStart: UnitPoint = hoveredAngleRad.map { rad in
            UnitPoint(x: 0.5 + 0.5 * cos(rad), y: 0.5 + 0.5 * sin(rad))
        } ?? .topLeading

        let hubContent = ZStack {
            if isHoveringUndo {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [undoTint.opacity(0.92), undoTint.opacity(0.74)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            } else if ui.testDidUndoInHub {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [ColorTokens.accent.opacity(0.90), ColorTokens.accent.opacity(0.72)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            } else {
                Circle()
                    .fill(
                        colorScheme == .dark
                            ? Color(red: 0.15, green: 0.16, blue: 0.19).opacity(0.94)
                            : Color.white.opacity(0.95)
                    )
            }

            Circle()
                .strokeBorder(
                    Color.black.opacity(colorScheme == .dark ? 0.55 : 0.16),
                    lineWidth: 0.85
                )
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity((isHoveringUndo || ui.testDidUndoInHub) ? 0.92 : (colorScheme == .dark ? 0.50 : 0.92)),
                            hubTint.opacity((isHoveringUndo || activeAngleIdx != nil) ? 0.72 : 0.24)
                        ],
                        startPoint: rimStart,
                        endPoint: UnitPoint(x: 1.0 - rimStart.x, y: 1.0 - rimStart.y)
                    ),
                    lineWidth: (isHoveringUndo || activeAngleIdx != nil) ? 1.6 : 1.0
                )
                .padding(0.75)

            // Precision magnetic directional pip pointing toward the active slice
            if let rad = hoveredAngleRad, !isConfirmed, !isHoveringUndo {
                Circle()
                    .fill(hubTint)
                    .frame(width: 6, height: 6)
                    .offset(x: CGFloat(cos(rad)) * 53.5, y: CGFloat(sin(rad)) * 53.5)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }

            VStack(spacing: 4) {
                if ui.isTestMode {
                    if ui.testDidUndoInHub {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Undone")
                            .font(.system(size: 12.5 * labelScale, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Original")
                            .font(.system(size: 9.8 * labelScale, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                    } else if isHoveringUndo {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Undo")
                            .font(.system(size: 12.5 * labelScale, weight: .bold))
                            .foregroundStyle(.white)
                        Text(hover.centerUndoStartTime != nil ? "Undoing…" : "Hold / Click")
                            .font(.system(size: 9.8 * labelScale, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.90))
                    } else if isConfirmed, let applied = ui.testAppliedAction {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 25, weight: .bold))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                        Text(applied.shortLabel)
                            .font(.system(size: 12 * labelScale, weight: .bold))
                            .foregroundStyle(ColorTokens.primaryText)
                            .lineLimit(1)
                        Text("Center = Undo")
                            .font(.system(size: 9.8 * labelScale, weight: .semibold))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                    } else if let action = hoveredAction {
                        let isGateway = (hover.testHoveredSubIndex == nil)
                            && !coordinator.radialWheelConfig.subSlices(for: action, in: ui.selectedCategory).isEmpty
                        Image(systemName: action.symbolName)
                            .font(.system(size: 25, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(hubTint)
                        Text(action.shortLabel)
                            .font(.system(size: 12.5 * labelScale, weight: .bold))
                            .foregroundStyle(ColorTokens.primaryText)
                            .lineLimit(1)
                        Text(isGateway ? "Slide Out →" : (hover.dwellStartTime != nil ? "Applying…" : "Hold / Click"))
                            .font(.system(size: 9.8 * labelScale, weight: .medium))
                            .foregroundStyle(isGateway ? hubTint : ColorTokens.secondaryText)
                    } else {
                        Image(systemName: ui.selectedCategory.symbolName)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(ColorTokens.accent)
                        Text("Live Test")
                            .font(.system(size: 12 * labelScale, weight: .bold))
                            .foregroundStyle(ColorTokens.primaryText)
                        Text("Hover slices")
                            .font(.system(size: 9.5 * labelScale, weight: .medium))
                            .foregroundStyle(ColorTokens.secondaryText)
                    }
                } else {
                    Image(systemName: ui.selectedCategory.symbolName)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(ColorTokens.accent)
                    Text(ui.selectedCategory.displayName)
                        .font(.system(size: 12.5 * labelScale, weight: .bold))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("\(activeSlices.count) / \(RadialWheelConfiguration.maxSlices) slices")
                        .font(.system(size: 9.8 * labelScale, weight: .medium, design: .rounded))
                        .foregroundStyle(ColorTokens.secondaryText)
                }
            }
            .padding(10)
        }
        .frame(width: 122, height: 122)
        .clipShape(Circle())
        .overlay(
            Circle()
                .stroke(
                    (isHoveringUndo ? undoTint : (ui.testDidUndoInHub ? ColorTokens.accent : Color.black))
                        .opacity((isHoveringUndo || ui.testDidUndoInHub) ? 0.24 : (colorScheme == .dark ? 0.35 : 0.10)),
                    lineWidth: 4
                )
                .padding(-2)
        )

        return ZStack {
            hubContent

            // 120Hz Display-Linked Outer Undo Progress Ring
            if ui.isTestMode && ((isHoveringUndo && hover.centerUndoStartTime != nil) || ui.testDidUndoInHub) {
                StudioCenterUndoRingOverlay(
                    undoStartTime: hover.centerUndoStartTime,
                    undoDuration: hover.centerUndoDuration,
                    isCompleted: ui.testDidUndoInHub,
                    undoTint: undoTint,
                    colorScheme: colorScheme,
                    reduceMotion: reduceMotion
                )
            }
        }
    }
}

// MARK: - Isolated 120Hz ProMotion Dwell Progress Overlays (Zero Live Gaussian Shadow Passes)

private struct StudioDwellArcOverlay: View {
    let startDeg: Double
    let endDeg: Double
    let arcRadius: CGFloat
    let canvasCenter: CGFloat
    let tint: Color
    let isConfirmed: Bool
    let dwellStartTime: Date?
    let dwellDuration: TimeInterval
    let lineWidth: CGFloat
    let orbSize: CGFloat
    let colorScheme: ColorScheme
    let reduceMotion: Bool

    var body: some View {
        if isConfirmed {
            arcContent(progress: 1.0)
        } else if let start = dwellStartTime {
            TimelineView(.animation) { timeline in
                let raw = min(1.0, max(0.0, timeline.date.timeIntervalSince(start) / max(dwellDuration, 0.1)))
                let eased = raw < 0.5 ? 2.0 * raw * raw : 1.0 - pow(-2.0 * raw + 2.0, 2.0) / 2.0
                arcContent(progress: eased)
            }
        }
    }

    @ViewBuilder
    private func arcContent(progress: Double) -> some View {
        let tipDeg = startDeg + (endDeg - startDeg) * progress
        let tipRad = tipDeg * .pi / 180.0
        let glowColor = isConfirmed ? Color(nsColor: .systemGreen) : tint

        ZStack {
            SliceOuterProgressArc(
                startAngle: .degrees(startDeg),
                endAngle: .degrees(endDeg),
                radius: arcRadius
            )
            .stroke(
                Color.white.opacity(colorScheme == .dark ? 0.16 : 0.35),
                style: StrokeStyle(lineWidth: lineWidth - 0.5, lineCap: .round)
            )

            // Zero-blur layered optical halo (replaces expensive 120Hz Gaussian .shadow(radius: 6))
            SliceOuterProgressArc(
                startAngle: .degrees(startDeg),
                endAngle: .degrees(endDeg),
                radius: arcRadius
            )
            .trim(from: 0, to: progress)
            .stroke(
                glowColor.opacity(0.32),
                style: StrokeStyle(lineWidth: lineWidth + 5.0, lineCap: .round)
            )

            SliceOuterProgressArc(
                startAngle: .degrees(startDeg),
                endAngle: .degrees(endDeg),
                radius: arcRadius
            )
            .trim(from: 0, to: progress)
            .stroke(
                LinearGradient(
                    colors: isConfirmed
                        ? [Color(nsColor: .systemGreen), Color.white]
                        : [tint.opacity(0.85), Color.white],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
            )

            if !isConfirmed && progress > 0.03 && !reduceMotion {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.38))
                        .frame(width: orbSize + 7, height: orbSize + 7)
                    Circle()
                        .fill(Color.white)
                        .frame(width: orbSize, height: orbSize)
                }
                .position(
                    x: canvasCenter + cos(tipRad) * arcRadius,
                    y: canvasCenter + sin(tipRad) * arcRadius
                )
            }
        }
        .allowsHitTesting(false)
    }
}

private struct StudioCenterUndoRingOverlay: View {
    let undoStartTime: Date?
    let undoDuration: TimeInterval
    let isCompleted: Bool
    let undoTint: Color
    let colorScheme: ColorScheme
    let reduceMotion: Bool

    var body: some View {
        if isCompleted {
            ringContent(progress: 1.0)
        } else if let start = undoStartTime {
            TimelineView(.animation) { timeline in
                let raw = min(1.0, max(0.0, timeline.date.timeIntervalSince(start) / max(undoDuration, 0.1)))
                let eased = raw < 0.5 ? 2.0 * raw * raw : 1.0 - pow(-2.0 * raw + 2.0, 2.0) / 2.0
                ringContent(progress: eased)
            }
        }
    }

    @ViewBuilder
    private func ringContent(progress: Double) -> some View {
        let ringDiameter: CGFloat = 136
        let ringRadius = ringDiameter / 2.0
        let tipRad = (-90.0 + progress * 360.0) * .pi / 180.0
        let glowColor = isCompleted ? ColorTokens.accent : undoTint

        ZStack {
            Circle()
                .stroke(
                    Color.white.opacity(colorScheme == .dark ? 0.16 : 0.35),
                    style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
                )
                .frame(width: ringDiameter, height: ringDiameter)

            // Zero-blur layered optical halo (replaces expensive 120Hz Gaussian .shadow(radius: 6))
            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    glowColor.opacity(0.32),
                    style: StrokeStyle(lineWidth: 9.0, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: ringDiameter, height: ringDiameter)

            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    LinearGradient(
                        colors: isCompleted
                            ? [ColorTokens.accent, Color.white]
                            : [undoTint.opacity(0.88), Color.white],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    style: StrokeStyle(lineWidth: 4.0, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: ringDiameter, height: ringDiameter)

            if !isCompleted && progress > 0.03 && !reduceMotion {
                ZStack {
                    Circle()
                        .fill(undoTint.opacity(0.38))
                        .frame(width: 15, height: 15)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 8, height: 8)
                }
                .offset(x: cos(tipRad) * ringRadius, y: sin(tipRad) * ringRadius)
            }
        }
        .allowsHitTesting(false)
    }
}
