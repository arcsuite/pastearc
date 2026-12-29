import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Leaf observer for a primary Shake Wheel slice's hover-dwell outer arc and leading photon orb.
struct RadialSliceDwellArcOverlay: View {
    let session: RadialMorphSessionState
    let sliceIndex: Int
    let isConfirmed: Bool
    let startDeg: Double
    let endDeg: Double
    let arcRadius: CGFloat
    let centerCoord: CGFloat
    let tintColor: Color
    let colorScheme: ColorScheme
    let reduceMotion: Bool

    var body: some View {
        let isDwelling = (session.hoveredSubmenuIndex == nil && session.dwellSliceIndex == sliceIndex && session.dwellProgress > 0.005)
        if isDwelling || isConfirmed {
            let arcInsetDeg = 3.0
            let arcStart = startDeg + arcInsetDeg
            let arcEnd = endDeg - arcInsetDeg
            let progress = isConfirmed ? 1.0 : session.dwellProgress
            let tipDeg = arcStart + (arcEnd - arcStart) * progress
            let tipRad = tipDeg * .pi / 180.0

            SliceOuterProgressArc(
                startAngle: .degrees(arcStart),
                endAngle: .degrees(arcEnd),
                radius: arcRadius
            )
            .stroke(
                Color.white.opacity(colorScheme == .dark ? 0.16 : 0.35),
                style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
            )

            SliceOuterProgressArc(
                startAngle: .degrees(arcStart),
                endAngle: .degrees(arcEnd),
                radius: arcRadius
            )
            .trim(from: 0, to: progress)
            .stroke(
                LinearGradient(
                    colors: isConfirmed
                        ? [Color(nsColor: .systemGreen), Color.white]
                        : [tintColor.opacity(0.85), Color.white],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                style: StrokeStyle(lineWidth: 3.4, lineCap: .round)
            )
            .shadow(
                color: (isConfirmed ? Color(nsColor: .systemGreen) : Color.white).opacity(0.75),
                radius: 6
            )

            if !isConfirmed && progress > 0.03 && !reduceMotion {
                Circle()
                    .fill(Color.white)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(color: tintColor, radius: 5)
                    .shadow(color: Color.white.opacity(0.9), radius: 3)
                    .position(
                        x: centerCoord + cos(tipRad) * arcRadius,
                        y: centerCoord + sin(tipRad) * arcRadius
                    )
            }
        }
    }
}

/// Leaf observer for a Level-2 submenu slice's hover-dwell outer arc and leading photon orb.
struct RadialSubmenuDwellArcOverlay: View {
    let session: RadialMorphSessionState
    let isSubHovered: Bool
    let isSubConfirmed: Bool
    let subStartDeg: Double
    let subEndDeg: Double
    let subArcRadius: CGFloat
    let centerCoord: CGFloat
    let subTint: Color
    let colorScheme: ColorScheme
    let reduceMotion: Bool

    var body: some View {
        if (isSubHovered && session.dwellProgress > 0.005) || isSubConfirmed {
            let subArcStart = subStartDeg + 2.0
            let subArcEnd = subEndDeg - 2.0
            let progress = isSubConfirmed ? 1.0 : session.dwellProgress
            let subTipDeg = subArcStart + (subArcEnd - subArcStart) * progress
            let subTipRad = subTipDeg * .pi / 180.0

            SliceOuterProgressArc(
                startAngle: .degrees(subArcStart),
                endAngle: .degrees(subArcEnd),
                radius: subArcRadius
            )
            .stroke(
                Color.white.opacity(colorScheme == .dark ? 0.16 : 0.35),
                style: StrokeStyle(lineWidth: 2.6, lineCap: .round)
            )

            SliceOuterProgressArc(
                startAngle: .degrees(subArcStart),
                endAngle: .degrees(subArcEnd),
                radius: subArcRadius
            )
            .trim(from: 0, to: progress)
            .stroke(
                isSubConfirmed ? Color(nsColor: .systemGreen) : Color.white,
                style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
            )
            .shadow(color: (isSubConfirmed ? Color(nsColor: .systemGreen) : subTint).opacity(0.75), radius: 5)

            if !isSubConfirmed && progress > 0.03 && !reduceMotion {
                Circle()
                    .fill(Color.white)
                    .frame(width: 6.0, height: 6.0)
                    .shadow(color: subTint, radius: 4.5)
                    .position(
                        x: centerCoord + cos(subTipRad) * subArcRadius,
                        y: centerCoord + sin(subTipRad) * subArcRadius
                    )
            }
        }
    }
}

/// Leaf observer for the Center Hub's delicate inner dwell progress ring.
struct RadialHubInnerDwellRing: View {
    let session: RadialMorphSessionState
    let hubTint: Color

    var body: some View {
        if session.dwellProgress > 0.005 {
            Circle()
                .trim(from: 0, to: session.dwellProgress)
                .stroke(hubTint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(1.5)
        }
    }
}

/// Leaf observer for the Center Hub's Undo subtitle (`Undoing…` vs `Hold / Release`).
struct RadialHubCenterUndoSubtitle: View {
    let session: RadialMorphSessionState

    var body: some View {
        let scale = min(max(session.fontScale, 0.90), 1.12)
        Text(session.centerUndoProgress > 0.05 ? "Undoing…" : "Hold to Undo")
            .font(.system(size: 8.6 * scale, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .foregroundStyle(.white.opacity(0.90))
    }
}

/// Leaf observer for the Center Hub's action hint subtitle (`Applying…` vs `Hold / Release`).
struct RadialHubActionHintLabel: View {
    let session: RadialMorphSessionState
    let isGateway: Bool
    let hubTint: Color

    var body: some View {
        let scale = min(max(session.fontScale, 0.90), 1.12)
        Text(isGateway ? (session.isPreviewMode ? "Click / Sub" : "Slide Out →") : (session.isPreviewMode ? "Click" : (session.dwellProgress > 0.05 ? "Applying…" : "Hold to Apply")))
            .font(.system(size: 8.8 * scale, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.80)
            .foregroundStyle(isGateway ? hubTint : ColorTokens.secondaryText)
    }
}

/// Leaf observer for the Center Hub's outer luminous Undo progress ring and photon orb.
struct RadialHubOuterUndoRingOverlay: View {
    let session: RadialMorphSessionState
    let isHoveringUndo: Bool
    let undoTint: Color
    let colorScheme: ColorScheme
    let reduceMotion: Bool

    var body: some View {
        if (isHoveringUndo && session.centerUndoProgress > 0.005) || session.didJustUndoInHub {
            let ringDiameter: CGFloat = 96
            let ringRadius = ringDiameter / 2.0
            let progress = session.didJustUndoInHub ? 1.0 : session.centerUndoProgress
            let tipRad = (-90.0 + progress * 360.0) * .pi / 180.0

            Circle()
                .stroke(
                    Color.white.opacity(colorScheme == .dark ? 0.16 : 0.35),
                    style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
                )
                .frame(width: ringDiameter, height: ringDiameter)

            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    LinearGradient(
                        colors: session.didJustUndoInHub
                            ? [ColorTokens.accent, Color.white]
                            : [undoTint.opacity(0.88), Color.white],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    style: StrokeStyle(lineWidth: 3.4, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: ringDiameter, height: ringDiameter)
                .shadow(
                    color: (session.didJustUndoInHub ? ColorTokens.accent : Color.white).opacity(0.75),
                    radius: 6
                )

            if !session.didJustUndoInHub && progress > 0.03 && !reduceMotion {
                Circle()
                    .fill(Color.white)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(color: undoTint, radius: 5)
                    .shadow(color: Color.white.opacity(0.92), radius: 3)
                    .offset(x: cos(tipRad) * ringRadius, y: sin(tipRad) * ringRadius)
            }
        }
    }
}

/// Compact static mini-preview of the Radial Wheel rendered inside Settings so users see
/// their customized rounded slices update live as they add, remove, or reorder actions.
struct RadialMiniPreviewView: View {
    let actions: [RadialMorphAction]
    let category: RadialWheelCategory
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.pasteArcIsSolidSurface) private var isSolidSurface

    var body: some View {
        let count = max(actions.count, 1)
        let span = 360.0 / Double(count)
        let innerR: CGFloat = 26
        let outerR: CGFloat = 68

        ZStack {
            ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
                let centerDeg = -90.0 + Double(idx) * span
                let startDeg = centerDeg - span / 2.0 + 2.6
                let endDeg = centerDeg + span / 2.0 - 2.6
                let midRad = centerDeg * .pi / 180.0
                let tint = RadialTintResolver.color(for: action.tint)

                ZStack {
                    RoundedAnnularSlice(
                        startAngle: .degrees(startDeg),
                        endAngle: .degrees(endDeg),
                        innerRadius: innerR,
                        outerRadius: outerR,
                        cornerRadius: 7
                    )
                    .fill(tint.opacity(colorScheme == .dark ? 0.24 : 0.16))
                    .overlay(
                        RoundedAnnularSlice(
                            startAngle: .degrees(startDeg),
                            endAngle: .degrees(endDeg),
                            innerRadius: innerR,
                            outerRadius: outerR,
                            cornerRadius: 7
                        )
                        .stroke(tint.opacity(0.45), lineWidth: 0.8)
                    )

                    Image(systemName: action.symbolName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tint)
                        .position(
                            x: 78 + cos(midRad) * ((innerR + outerR) / 2.0),
                            y: 78 + sin(midRad) * ((innerR + outerR) / 2.0)
                        )
                }
                .frame(width: 156, height: 156)
            }

            Circle()
                .fill((isSolidSurface || reduceTransparency) ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(.regularMaterial))
                .frame(width: 44, height: 44)
                .overlay(
                    Circle().strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.8)
                )
                .overlay(
                    Image(systemName: category.symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                )
        }
        .frame(width: 156, height: 156)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: actions)
    }
}
