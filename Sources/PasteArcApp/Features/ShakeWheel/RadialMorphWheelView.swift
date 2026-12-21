import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Sculpted annular pie slice with genuinely rounded outer and inner corners and 120Hz liquid angular morphing.
struct RoundedAnnularSlice: Shape {
    var startAngle: Angle
    var endAngle: Angle
    var innerRadius: CGFloat
    var outerRadius: CGFloat
    var cornerRadius: CGFloat

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(startAngle.degrees, endAngle.degrees) }
        set {
            startAngle = .degrees(newValue.first)
            endAngle = .degrees(newValue.second)
        }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let startRad = CGFloat(startAngle.radians)
        let endRad = CGFloat(endAngle.radians)
        let sweep = endRad - startRad
        guard sweep > 0.02 else { return Path() }

        let maxCorner = min(cornerRadius, (outerRadius - innerRadius) * 0.42)
        let outerInset = min(maxCorner / max(outerRadius, 1), sweep * 0.25)
        let innerInset = min(maxCorner / max(innerRadius, 1), sweep * 0.25)

        let outerStart = startRad + outerInset
        let outerEnd = endRad - outerInset
        let innerStart = startRad + innerInset
        let innerEnd = endRad - innerInset

        func pt(_ r: CGFloat, _ a: CGFloat) -> CGPoint {
            CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a))
        }

        let pOuterStartCorner = pt(outerRadius, startRad)
        let pOuterEndCorner = pt(outerRadius, endRad)
        let pInnerEndCorner = pt(innerRadius, endRad)
        let pInnerStartCorner = pt(innerRadius, startRad)

        var path = Path()
        path.move(to: pt(outerRadius - maxCorner, startRad))
        path.addQuadCurve(to: pt(outerRadius, outerStart), control: pOuterStartCorner)
        path.addArc(
            center: center,
            radius: outerRadius,
            startAngle: Angle(radians: Double(outerStart)),
            endAngle: Angle(radians: Double(outerEnd)),
            clockwise: false
        )
        path.addQuadCurve(to: pt(outerRadius - maxCorner, endRad), control: pOuterEndCorner)
        path.addLine(to: pt(innerRadius + maxCorner, endRad))
        path.addQuadCurve(to: pt(innerRadius, innerEnd), control: pInnerEndCorner)
        path.addArc(
            center: center,
            radius: innerRadius,
            startAngle: Angle(radians: Double(innerEnd)),
            endAngle: Angle(radians: Double(innerStart)),
            clockwise: true
        )
        path.addQuadCurve(to: pt(innerRadius + maxCorner, startRad), control: pInnerStartCorner)
        path.closeSubpath()
        return path
    }
}

/// Precision outer arc path used for the Oscar-grade Hover-Dwell progress indicator around a hovered slice.
struct SliceOuterProgressArc: Shape {
    let startAngle: Angle
    let endAngle: Angle
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.midY),
            radius: radius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: false
        )
        return path
    }
}

/// Maps `RadialSliceTint` to native macOS system colors.
enum RadialTintResolver {
    static func color(for tint: RadialSliceTint) -> Color {
        switch tint {
        case .blue: Color(nsColor: .systemBlue)
        case .indigo: Color(nsColor: .systemIndigo)
        case .purple: Color(nsColor: .systemPurple)
        case .pink: Color(nsColor: .systemPink)
        case .orange: Color(nsColor: .systemOrange)
        case .teal: Color(nsColor: .systemTeal)
        case .green: Color(nsColor: .systemGreen)
        case .red: Color(nsColor: .systemRed)
        }
    }
}


extension View {
    @ViewBuilder
    func nativeSymbolMagicReplace() -> some View {
        if #available(macOS 15.0, *) {
            self.contentTransition(.symbolEffect(.replace.magic(fallback: .replace)))
        } else {
            self.contentTransition(.symbolEffect(.replace))
        }
    }

    @ViewBuilder
    func nativeBounceByLayer(value: Bool) -> some View {
        if #available(macOS 15.0, *) {
            self.symbolEffect(.bounce.up.byLayer, value: value)
        } else {
            self
        }
    }
}

/// 120Hz Liquid Glass / Solid Shake-to-Morph Radial Wheel featuring rounded annular slices,
/// Oscar-grade outer-arc Hover-Dwell progress ring with glowing leading orb, magnetic hover expansion,
/// specular rim highlights, and a live center preview hub.
struct RadialMorphWheelView: View {
    @Bindable var session: RadialMorphSessionState
    @Bindable var coordinator: AppCoordinator
    var onSelectPreviewSlice: (Int) -> Void = { _ in }
    var onSelectPreviewSubAction: (Int) -> Void = { _ in }
    var onDismissPreview: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isSolid: Bool {
        coordinator.surfaceAppearance == .solid || reduceTransparency
    }

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    private let canvasSize: CGFloat = 520
    private let innerRadius: CGFloat = 52
    private let outerRadius: CGFloat = 140
    private let submenuInnerRadius: CGFloat = 156
    private let submenuOuterRadius: CGFloat = 224
    private let submenuSliceSpanDegrees: Double = 35.0
    private let sliceGapDegrees: Double = 4.0
    private let submenuGapDegrees: Double = 2.6

    var body: some View {
        let actions = session.actions
        let count = max(actions.count, 1)
        let sliceSpan = 360.0 / Double(count)
        let centerCoord = canvasSize / 2.0
        let labelScale = min(max(coordinator.userFontScale, 0.95), 1.12)
        let effectiveItem = session.workingChainedItem ?? session.draggedItem
        let draggedCategory = effectiveItem.map(RadialWheelCategory.from(item:))
        let hasSubSlicesByActionID: Set<String> = Set(actions.compactMap { action in
            let subs = effectiveItem.map { coordinator.radialWheelConfig.resolvedSubSlices(for: action, item: $0) }
                ?? coordinator.radialWheelConfig.subSlices(for: action, in: draggedCategory)
            return subs.isEmpty ? nil : action.id
        })

        ZStack {
            if isSolid {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 36,
                            endRadius: 168
                        )
                    )
                    .frame(width: 336, height: 336)
                    .opacity(session.isAppeared ? 1.0 : 0.0)
                    .allowsHitTesting(false)
            }

            // Rounded Liquid-Glass Annular Slices + Hover-Dwell Progress Arc
            ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
                let centerDeg = -90.0 + Double(idx) * sliceSpan
                let startDeg = centerDeg - sliceSpan / 2.0 + sliceGapDegrees / 2.0
                let endDeg = centerDeg + sliceSpan / 2.0 - sliceGapDegrees / 2.0
                let midRad = centerDeg * .pi / 180.0

                let isHovered = session.hoveredIndex == idx && session.hoveredSubmenuIndex == nil
                let isConfirmed = session.confirmedIndex == idx
                let isSubParentOfConfirmed = (session.confirmedSubmenuIndex != nil && session.activeSubmenuParentIndex == idx)
                let tintColor = RadialTintResolver.color(for: action.tint)
                let popOut: CGFloat = isConfirmed ? 12 : (isHovered ? 8.5 : 0)
                let labelRadius: CGFloat = (innerRadius + outerRadius) / 2.0 + (isHovered ? 3 : 0)

                ZStack {
                    sliceSurface(
                        startAngle: .degrees(startDeg),
                        endAngle: .degrees(endDeg),
                        tintColor: tintColor,
                        isHovered: isHovered,
                        isConfirmed: isConfirmed
                    )

                    // Isolated Hover-Dwell Outer Arc Progress Ring (reads `dwellProgress` ONLY in this leaf)
                    RadialSliceDwellArcOverlay(
                        session: session,
                        sliceIndex: idx,
                        isConfirmed: isConfirmed,
                        startDeg: startDeg,
                        endDeg: endDeg,
                        arcRadius: outerRadius + 5.5,
                        centerCoord: centerCoord,
                        tintColor: tintColor,
                        colorScheme: colorScheme,
                        reduceMotion: reduceMotion
                    )

                    // Icon + Short Label centered cleanly on the petal bisector
                    VStack(spacing: 3.5) {
                        Image(systemName: isConfirmed ? "checkmark.circle.fill" : action.symbolName)
                            .font(.system(size: isHovered || isConfirmed ? 18.5 : 16.0, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(isHovered || isConfirmed ? .white : tintColor)
                            .nativeSymbolMagicReplace()

                        Text(action.shortLabel)
                            .font(.system(size: (count >= 7 ? 10.0 : 11.5) * labelScale, weight: isHovered ? .bold : .semibold))
                            .foregroundStyle(isHovered || isConfirmed ? .white : ColorTokens.primaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)

                        if hasSubSlicesByActionID.contains(action.id) {
                            HStack(spacing: 2) {
                                Circle().frame(width: 2.5, height: 2.5)
                                Circle().frame(width: 2.5, height: 2.5)
                                Circle().frame(width: 2.5, height: 2.5)
                            }
                            .foregroundStyle((isHovered || isConfirmed ? Color.white : tintColor).opacity(0.72))
                        }
                    }
                    .frame(width: count >= 7 ? 64 : 78)
                    .position(
                        x: centerCoord + cos(midRad) * labelRadius,
                        y: centerCoord + sin(midRad) * labelRadius
                    )
                }
                .frame(width: canvasSize, height: canvasSize)
                .offset(
                    x: session.isAppeared ? cos(midRad) * popOut : 0,
                    y: session.isAppeared ? sin(midRad) * popOut : 0
                )
                .scaleEffect(
                    session.isAppeared
                        ? (isConfirmed ? 1.055 : ((session.confirmedIndex != nil || session.confirmedSubmenuIndex != nil) ? 0.91 : 1.0))
                        : 0.50
                )
                .opacity(
                    session.isAppeared
                        ? (((session.confirmedIndex != nil && !isConfirmed) || (session.confirmedSubmenuIndex != nil && !isSubParentOfConfirmed)) ? 0.34 : 1.0)
                        : 0.0
                )
                .animation(
                    reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.36, dampingFraction: 0.80).delay(session.isAppeared ? Double(idx) * 0.022 : 0),
                    value: session.isAppeared
                )
                .contentShape(
                    RoundedAnnularSlice(
                        startAngle: .degrees(startDeg),
                        endAngle: .degrees(endDeg),
                        innerRadius: innerRadius,
                        outerRadius: outerRadius,
                        cornerRadius: 13
                    )
                )
                .onHover { hovering in
                    handlePreviewSliceHover(hovering: hovering, idx: idx, action: action)
                }
                .onTapGesture {
                    guard session.isPreviewMode else { return }
                    onSelectPreviewSlice(idx)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Shake Wheel action: \(action.detailTitle)")
                .accessibilityValue(isConfirmed ? "Applied" : (isHovered ? "Selected" : ""))
                .accessibilityAddTraits(.isButton)
            }

            // Outer Level-2 Sub-menu Fan Arc (blooms gracefully after ~220ms calm dwell on parent slice)
            if let parentIdx = session.activeSubmenuParentIndex,
               !session.activeSubmenuActions.isEmpty {
                let subActions = session.activeSubmenuActions
                let parentCenterDeg = -90.0 + Double(parentIdx) * sliceSpan
                let totalFan = Double(subActions.count) * submenuSliceSpanDegrees
                let fanStart = parentCenterDeg - totalFan / 2.0

                ForEach(Array(subActions.enumerated()), id: \.element.id) { subIdx, subAction in
                    let subCenterDeg = fanStart + (Double(subIdx) + 0.5) * submenuSliceSpanDegrees
                    let subStartDeg = subCenterDeg - submenuSliceSpanDegrees / 2.0 + submenuGapDegrees / 2.0
                    let subEndDeg = subCenterDeg + submenuSliceSpanDegrees / 2.0 - submenuGapDegrees / 2.0
                    let subMidRad = subCenterDeg * .pi / 180.0
                    let isSubHovered = session.hoveredSubmenuIndex == subIdx
                    let isSubConfirmed = session.confirmedSubmenuIndex == subIdx
                    let subTint = RadialTintResolver.color(for: subAction.tint)
                    let subPopOut: CGFloat = isSubConfirmed ? 10 : (isSubHovered ? 7 : 0)
                    let subLabelR: CGFloat = (submenuInnerRadius + submenuOuterRadius) / 2.0
                    let subShape = RoundedAnnularSlice(
                        startAngle: .degrees(subStartDeg),
                        endAngle: .degrees(subEndDeg),
                        innerRadius: submenuInnerRadius,
                        outerRadius: submenuOuterRadius,
                        cornerRadius: 11
                    )

                    ZStack {
                        if isSubHovered || isSubConfirmed {
                            subShape.fill(
                                LinearGradient(
                                    colors: isSubConfirmed
                                        ? [Color(nsColor: .systemGreen).opacity(0.95), subTint.opacity(0.85)]
                                        : [subTint.opacity(0.92), subTint.opacity(0.76)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        } else if isSolid {
                            subShape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.96))
                        } else {
                            subShape.fill(
                                colorScheme == .dark
                                    ? Color(red: 0.14, green: 0.15, blue: 0.17).opacity(0.90)
                                    : Color(red: 0.97, green: 0.975, blue: 0.985).opacity(0.92)
                            )
                        }

                        subShape.stroke(
                            isSubHovered
                                ? Color.white.opacity(isHighContrast ? 1.0 : 0.88)
                                : (isHighContrast
                                    ? Color.primary.opacity(0.55)
                                    : (colorScheme == .dark ? Color.white.opacity(0.24) : Color.black.opacity(0.16))),
                            lineWidth: isHighContrast ? 1.55 : (isSubHovered ? 1.35 : 0.9)
                        )

                        if isSubHovered || isSubConfirmed {
                            RadialSubmenuDwellArcOverlay(
                                session: session,
                                isSubHovered: isSubHovered,
                                isSubConfirmed: isSubConfirmed,
                                subStartDeg: subStartDeg,
                                subEndDeg: subEndDeg,
                                subArcRadius: submenuOuterRadius + 4.5,
                                centerCoord: centerCoord,
                                subTint: subTint,
                                colorScheme: colorScheme,
                                reduceMotion: reduceMotion
                            )
                        }

                        VStack(spacing: 3) {
                            Image(systemName: isSubConfirmed ? "checkmark.circle.fill" : subAction.symbolName)
                                .font(.system(size: isSubHovered || isSubConfirmed ? 15.0 : 13.5, weight: .semibold))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(isSubHovered || isSubConfirmed ? .white : subTint)
                                .nativeSymbolMagicReplace()
                            Text(subAction.shortLabel)
                                .font(.system(size: 10.2 * labelScale, weight: isSubHovered ? .bold : .semibold))
                                .foregroundStyle(isSubHovered || isSubConfirmed ? .white : ColorTokens.primaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.80)
                        }
                        .frame(width: 78)
                        .position(
                            x: centerCoord + cos(subMidRad) * subLabelR,
                            y: centerCoord + sin(subMidRad) * subLabelR
                        )
                    }
                    .frame(width: canvasSize, height: canvasSize)
                    .offset(x: cos(subMidRad) * subPopOut, y: sin(subMidRad) * subPopOut)
                    .opacity((session.confirmedSubmenuIndex != nil && !isSubConfirmed) ? 0.34 : 1.0)
                    .scaleEffect(isSubConfirmed ? 1.05 : ((session.confirmedSubmenuIndex != nil && !isSubConfirmed) ? 0.93 : 1.0))
                    .contentShape(subShape)
                    .onHover { hovering in
                        guard session.isPreviewMode else { return }
                        if hovering {
                            if session.hoveredSubmenuIndex != subIdx {
                                session.hoveredSubmenuIndex = subIdx
                                HapticDetentEngine.scrubTick()
                            }
                        } else if session.hoveredSubmenuIndex == subIdx {
                            session.hoveredSubmenuIndex = nil
                        }
                    }
                    .onTapGesture {
                        guard session.isPreviewMode else { return }
                        onSelectPreviewSubAction(subIdx)
                    }
                    .transition(.scale(scale: 0.78).combined(with: .opacity))
                }
            }

            // Center Floating Glass Core Hub with slice-matched Undo Dwell Ring & Photon Orb
            centerHubView(count: count, hasSubSlicesByActionID: hasSubSlicesByActionID)
                .scaleEffect(
                    session.isAppeared
                        ? (session.didJustUndoInHub ? 1.10 : (session.isHoveringCenterUndo ? 1.08 : (session.appliedAction != nil ? 1.03 : (session.hoveredIndex != nil ? 1.04 : 1.0))))
                        : 0.68
                )
                .opacity(session.isAppeared ? 1.0 : 0.0)
                .onTapGesture {
                    if session.isPreviewMode {
                        onDismissPreview()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(session.appliedAction != nil ? "Center Hub: Undo applied transform" : "Shake Wheel Center Hub")
                .accessibilityAddTraits(.isButton)
        }
        .frame(width: canvasSize, height: canvasSize)
        .background(Color.clear)
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.36, dampingFraction: 0.80), value: session.isAppeared)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.80), value: session.activeSubmenuParentIndex)
        .animation(ProMotionPhysics.tactileMorph(reduceMotion: reduceMotion), value: session.hoveredIndex)
        .animation(ProMotionPhysics.tactileMorph(reduceMotion: reduceMotion), value: session.hoveredSubmenuIndex)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: session.confirmedIndex)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: session.confirmedSubmenuIndex)
        .animation(ProMotionPhysics.tactileMorph(reduceMotion: reduceMotion), value: session.isHoveringCenterUndo)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: session.didJustUndoInHub)
    }

    @ViewBuilder
    private func sliceSurface(
        startAngle: Angle,
        endAngle: Angle,
        tintColor: Color,
        isHovered: Bool,
        isConfirmed: Bool
    ) -> some View {
        let shape = RoundedAnnularSlice(
            startAngle: startAngle,
            endAngle: endAngle,
            innerRadius: innerRadius,
            outerRadius: outerRadius,
            cornerRadius: 13
        )

        ZStack {
            if isHovered || isConfirmed {
                shape
                    .fill(
                        LinearGradient(
                            colors: isConfirmed
                                ? [Color(nsColor: .systemGreen).opacity(0.95), tintColor.opacity(0.85)]
                                : [tintColor.opacity(0.90), tintColor.opacity(0.74)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            } else if isSolid {
                shape
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.96))
            } else {
                shape
                    .fill(
                        colorScheme == .dark
                            ? Color(red: 0.14, green: 0.15, blue: 0.17).opacity(0.90)
                            : Color(red: 0.97, green: 0.975, blue: 0.985).opacity(0.92)
                    )
            }

            shape
                .stroke(
                    LinearGradient(
                        colors: isHighContrast
                            ? [
                                isHovered ? Color.white : Color.primary.opacity(0.65),
                                isHovered ? Color.white.opacity(0.85) : Color.primary.opacity(0.42)
                            ]
                            : [
                                isHovered
                                    ? Color.white.opacity(0.88)
                                    : (colorScheme == .dark ? Color.white.opacity(0.28) : Color.white.opacity(0.88)),
                                isHovered
                                    ? tintColor.opacity(0.55)
                                    : (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.14))
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: isHighContrast ? 1.6 : (isHovered ? 1.4 : 0.95)
                )
        }
        .shadow(
            color: isHovered ? tintColor.opacity(colorScheme == .dark ? 0.32 : 0.22) : .clear,
            radius: isHovered ? 8 : 0,
            y: isHovered ? 3 : 0
        )
    }

    private func centerHubView(count: Int, hasSubSlicesByActionID: Set<String>) -> some View {
        let activeAction = session.hoveredAction
        let isConfirmed = session.confirmedIndex != nil || session.confirmedSubmenuIndex != nil
        let isHoveringUndo = session.isHoveringCenterUndo
        let undoTint = Color(nsColor: .systemOrange)
        let hubTint: Color = isHoveringUndo
            ? undoTint
            : (session.didJustUndoInHub
                ? ColorTokens.accent
                : (session.isMorphProcessing
                    ? (session.appliedAction.map { RadialTintResolver.color(for: $0.tint) } ?? ColorTokens.accent)
                    : (isConfirmed
                        ? Color(nsColor: .systemGreen)
                        : (activeAction.map { RadialTintResolver.color(for: $0.tint) } ?? ColorTokens.accent))))
        let hoveredAngleRad: Double? = session.hoveredIndex.map { idx in
            (-90.0 + Double(idx) * (360.0 / Double(max(count, 1)))) * .pi / 180.0
        }
        let rimStart: UnitPoint = hoveredAngleRad.map { rad in
            UnitPoint(x: 0.5 + 0.5 * cos(rad), y: 0.5 + 0.5 * sin(rad))
        } ?? .topLeading

        let hubContent = ZStack {
            // Active tactile fill when hovering Center Hub to Undo (matches slice hover fill!)
            if isHoveringUndo {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [undoTint.opacity(0.92), undoTint.opacity(0.74)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            } else if session.didJustUndoInHub {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [ColorTokens.accent.opacity(0.90), ColorTokens.accent.opacity(0.72)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }

            // Synchronized delicate inner progress ring inside the hub during slice dwell (isolated leaf)
            if !isConfirmed && !isHoveringUndo {
                RadialHubInnerDwellRing(session: session, hubTint: hubTint)
            }

            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: isHighContrast
                            ? [
                                (isHoveringUndo || session.didJustUndoInHub) ? Color.white : Color.primary.opacity(0.70),
                                hubTint.opacity(0.95)
                            ]
                            : [
                                Color.white.opacity((isHoveringUndo || session.didJustUndoInHub) ? 0.92 : (colorScheme == .dark ? 0.50 : 0.92)),
                                hubTint.opacity((isHoveringUndo || activeAction != nil) ? 0.72 : 0.24)
                            ],
                        startPoint: rimStart,
                        endPoint: UnitPoint(x: 1.0 - rimStart.x, y: 1.0 - rimStart.y)
                    ),
                    lineWidth: isHighContrast ? 1.7 : ((isHoveringUndo || activeAction != nil) ? 1.45 : 0.95)
                )

            // Precision magnetic directional pip pointing gently toward the active slice
            if let rad = hoveredAngleRad, !isConfirmed, !isHoveringUndo {
                Circle()
                    .fill(hubTint)
                    .frame(width: 4.5, height: 4.5)
                    .shadow(color: hubTint.opacity(0.65), radius: 3)
                    .offset(x: CGFloat(cos(rad)) * 39.5, y: CGFloat(sin(rad)) * 39.5)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }

            VStack(spacing: 3) {
                if session.didJustUndoInHub {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .nativeSymbolMagicReplace()
                    Text("Undone")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                    Text("Original")
                        .font(.system(size: 8.8, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                } else if isHoveringUndo {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .nativeSymbolMagicReplace()
                    Text("Undo")
                        .font(.system(size: 10.8, weight: .bold))
                        .foregroundStyle(.white)
                    RadialHubCenterUndoSubtitle(session: session)
                } else if session.isMorphProcessing, let applied = session.appliedAction {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.84)
                        .frame(width: 19, height: 19)
                    Text(applied.shortLabel)
                        .font(.system(size: 10.0, weight: .bold))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    Text("Morphing…")
                        .font(.system(size: 8.6, weight: .semibold))
                        .foregroundStyle(hubTint)
                } else if isConfirmed, let applied = session.appliedAction {
                    let canUndo = applied.producesClipboardPayload || applied == .universalPinToAir
                    Image(systemName: canUndo ? "arrow.uturn.backward.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 19.5, weight: .bold))
                        .foregroundStyle(Color(nsColor: .systemGreen))
                        .nativeSymbolMagicReplace()
                    Text(applied.shortLabel)
                        .font(.system(size: 10.0, weight: .bold))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    Text(canUndo ? "Center = Undo" : "Done · Center")
                        .font(.system(size: 8.6, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .systemGreen))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                } else if let action = activeAction {
                    let isGateway = (session.hoveredSubmenuIndex == nil)
                        && hasSubSlicesByActionID.contains(action.id)
                    Image(systemName: action.symbolName)
                        .font(.system(size: 19.5, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(hubTint)
                        .nativeSymbolMagicReplace()
                    Text(action.shortLabel)
                        .font(.system(size: 10.6, weight: .bold))
                        .contentTransition(.interpolate)
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    RadialHubActionHintLabel(
                        session: session,
                        isGateway: isGateway,
                        hubTint: hubTint
                    )
                } else if let item = session.draggedItem {
                    let hubCategory = RadialWheelCategory.from(item: item)
                    hubItemPreview(for: item)
                    Text(hubCategory.displayName)
                        .font(.system(size: 10.4, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    Text(session.isPreviewMode ? "Close" : "Cancel")
                        .font(.system(size: 9.0, weight: .medium))
                        .foregroundStyle(ColorTokens.secondaryText)
                }
            }
            .padding(7)
        }
        .frame(width: 86, height: 86)

        return ZStack {
            Group {
                if isSolid {
                    hubContent
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                        .clipShape(Circle())
                } else {
                    // Crisp GPU-composited frosted specular Core Hub (zero live .glassEffect shader reallocation on scale/hover)
                    hubContent
                        .background {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: colorScheme == .dark
                                            ? [Color(red: 0.17, green: 0.18, blue: 0.21).opacity(0.95), Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.96)]
                                            : [Color.white.opacity(0.96), Color(red: 0.94, green: 0.95, blue: 0.97).opacity(0.94)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        }
                        .clipShape(Circle())
                }
            }
            .shadow(
                color: (isHoveringUndo ? undoTint : (session.didJustUndoInHub ? ColorTokens.accent : Color.black))
                    .opacity((isHoveringUndo || session.didJustUndoInHub) ? 0.40 : (colorScheme == .dark ? 0.40 : 0.16)),
                radius: (isHoveringUndo || session.didJustUndoInHub) ? 14 : 10,
                y: 4
            )

            // Slice-matched Outer Luminous Undo Progress Ring + Leading Photon Orb around the Center Hub (isolated leaf)
            if isHoveringUndo || session.didJustUndoInHub {
                RadialHubOuterUndoRingOverlay(
                    session: session,
                    isHoveringUndo: isHoveringUndo,
                    undoTint: undoTint,
                    colorScheme: colorScheme,
                    reduceMotion: reduceMotion
                )
            }
        }
    }

    @ViewBuilder
    private func hubItemPreview(for item: ClipItem) -> some View {
        if item.kind == .image, let thumb = coordinator.thumbnail(for: item, maxPixelSize: 84) {
            Image(nsImage: thumb)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else if item.kind == .color, let color = coordinator.analyzer.detectColor(in: item.plainTextPreview) {
            Circle()
                .fill(Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha))
                .frame(width: 26, height: 26)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.6), lineWidth: 1))
        } else {
            Image(systemName: RadialWheelCategory.from(item: item).symbolName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(ColorTokens.accent)
        }
    }

    private func handlePreviewSliceHover(hovering: Bool, idx: Int, action: RadialMorphAction) {
        guard session.isPreviewMode else { return }
        if hovering {
            if session.hoveredIndex != idx {
                session.hoveredIndex = idx
                session.hoveredSubmenuIndex = nil
                let subs: [RadialMorphAction]
                if let item = session.draggedItem {
                    subs = coordinator.radialWheelConfig.resolvedSubSlices(for: action, item: item)
                } else {
                    subs = coordinator.radialWheelConfig.subSlices(for: action, in: nil as RadialWheelCategory?)
                }
                if !subs.isEmpty {
                    session.activeSubmenuParentIndex = idx
                    session.activeSubmenuActions = subs
                } else {
                    session.activeSubmenuParentIndex = nil
                    session.activeSubmenuActions = []
                }
                HapticDetentEngine.scrubTick()
            }
        } else if session.hoveredIndex == idx && session.hoveredSubmenuIndex == nil && session.activeSubmenuParentIndex != idx {
            session.hoveredIndex = nil
        }
    }
}
