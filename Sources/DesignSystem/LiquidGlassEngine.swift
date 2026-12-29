import AppKit
import SwiftUI

/// 120Hz ProMotion spring & optical physics presets.
public enum ProMotionPhysics {
    /// Snappy Spotlight-grade spring detent for pill switches, buttons, and panel transitions.
    public static func snappyDetent(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.08)
            : .spring(response: 0.16, dampingFraction: 0.88)
    }

    /// Signature 120Hz spatial bloom for modular stage entrance & section activation.
    public static func stageBloom(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.10)
            : .spring(response: 0.20, dampingFraction: 0.88, blendDuration: 0.04)
    }

    /// Crisp fluid morph spring for drawer expansions, card focus shifts, and layout morphing.
    public static func morphFluid(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.10)
            : .spring(response: 0.22, dampingFraction: 0.88, blendDuration: 0.05)
    }

    /// Instantaneous micro-elevation spring for pointer hover & specular catchlights.
    public static func gentlemanHover(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.06)
            : .spring(response: 0.14, dampingFraction: 0.90)
    }

    /// Tactile physical detent for Revolver cards, Shake Wheel slices, and morphing rail indicators.
    public static func tactileMorph(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.08)
            : .interpolatingSpring(mass: 0.46, stiffness: 500, damping: 32)
    }
}


/// Unified Apple-standard modular stage container supporting both `Liquid Glass` and `Solid` appearances.
/// Automatically adapts to macOS System Light & Dark Mode, GPU-composited for 120Hz ProMotion,
/// 0% idle CPU when pointer is stationary, and honors Reduce Motion & Reduce Transparency.
public struct LiquidStageContainer<Content: View>: View {
    let cornerRadius: CGFloat
    let isSolid: Bool
    let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var useHighContrastSolid: Bool {
        isSolid || reduceTransparency || colorSchemeContrast == .increased
    }

    public init(
        cornerRadius: CGFloat = 20,
        isSolid: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.isSolid = isSolid
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if #available(macOS 26.0, *), !useHighContrastSolid {
                // Single-pass native Liquid Glass (no redundant NSVisualEffectView double-blur underneath!)
                let scrim = colorScheme == .dark
                    ? Color(nsColor: .windowBackgroundColor).opacity(0.66)
                    : Color.white.opacity(0.76)
                content
                    .clipShape(shape)
                    .glassEffect(.regular.tint(scrim), in: shape)
                    .overlay(opticalRimBorder)
            } else {
                content
                    .background(stageBackdrop)
                    .clipShape(shape)
                    .overlay(opticalRimBorder)
            }
        }
        .animation(.easeInOut(duration: 0.24), value: useHighContrastSolid)
    }

    @ViewBuilder
    private var stageBackdrop: some View {
        if useHighContrastSolid {
            Color(nsColor: .windowBackgroundColor)
        } else {
            ZStack {
                SurfaceMaterialView(material: colorScheme == .dark ? .hudWindow : .popover)

                // Adaptive frosted scrim preserves Apple Liquid Glass refraction while preventing busy text/wallpapers behind the window from bleeding through
                (colorScheme == .dark ? Color.black.opacity(0.42) : Color.white.opacity(0.62))

                LinearGradient(
                    colors: colorScheme == .dark
                        ? [
                            Color.white.opacity(0.09),
                            Color.clear,
                            Color.black.opacity(0.22)
                        ]
                        : [
                            Color.white.opacity(0.34),
                            Color.white.opacity(0.08),
                            Color.black.opacity(0.035)
                        ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .allowsHitTesting(false)
        }
    }

    private var opticalRimBorder: some View {
        let increased = colorSchemeContrast == .increased
        let innerRimColors: [Color] = if useHighContrastSolid {
            [Color.clear, Color.clear]
        } else if colorScheme == .dark {
            [
                Color.white.opacity(0.34),
                Color.white.opacity(0.13),
                Color.white.opacity(0.05),
                Color.white.opacity(0.20)
            ]
        } else {
            [
                Color.white.opacity(0.96),
                Color.white.opacity(0.44),
                Color.white.opacity(0.22),
                Color.white.opacity(0.68)
            ]
        }

        // Crisp 3-layer Apple Optical Separation Rim (strictly inside container bounds — zero outer shadow clipping):
        // 1) Outer Contrast Keyline carves a sharp silhouette against both pure white apps and dark wallpapers
        // 2) Inner Specular Catchlight Bevel gives physical Liquid Glass edge thickness and elevation
        // 3) Subtle Internal Top/Bottom Depth Framing anchors the stage visually without pixel bleed
        let outerContrastColor: Color = increased
            ? Color.primary.opacity(0.55)
            : (useHighContrastSolid
                ? (colorScheme == .dark ? Color.black.opacity(0.62) : Color.black.opacity(0.22))
                : (colorScheme == .dark ? Color.black.opacity(0.68) : Color.black.opacity(0.24)))

        return ZStack {
            // Subtle internal edge depth framing (strictly inside shape)
            if !useHighContrastSolid {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(colorScheme == .dark ? 0.06 : 0.22), location: 0.0),
                                .init(color: Color.clear, location: 0.045),
                                .init(color: Color.clear, location: 0.94),
                                .init(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.04), location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }

            // Inner specular catchlight bevel for authentic beveled Liquid Glass depth
            if !useHighContrastSolid {
                RoundedRectangle(cornerRadius: max(0, cornerRadius - 1.0), style: .continuous)
                    .inset(by: 1.0)
                    .strokeBorder(
                        LinearGradient(
                            colors: innerRimColors,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.95
                    )
            }

            // Crisp outer contrast keyline keeps edges razor-sharp over any background
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(outerContrastColor, lineWidth: increased ? 1.5 : 1.15)
        }
        .allowsHitTesting(false)
    }
}

/// Native macOS 26+ Liquid Glass transition style wrapper for cross-SDK compatibility.
public enum NativeGlassTransitionKind: Sendable {
    case matchedGeometry
    case materialize
    case identity
}

/// Detached floating modular pill supporting both `Liquid Glass` and `Solid` appearances.
/// Native macOS 26+ `GlassEffectContainer` wrapper for sibling Liquid Glass pills/circles
/// so WindowServer samples the backdrop in a single shared pass and enables native liquid morphing.
/// Pass `spacing: nil` to use Apple's system default blending threshold (keeps pills cleanly separated at rest).
public struct NativeGlassMorphContainer<Content: View>: View {
    let spacing: CGFloat?
    let isSolid: Bool
    let content: Content

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(
        spacing: CGFloat? = nil,
        isSolid: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.isSolid = isSolid
        self.content = content()
    }

    public var body: some View {
        if #available(macOS 26.0, *), !isSolid, !reduceTransparency, colorSchemeContrast != .increased {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

public extension View {
    /// Assigns a native macOS 26+ `.glassEffectID(_:in:)` + `.glassEffectTransition(_:)` for liquid morphing inside `NativeGlassMorphContainer`.
    @ViewBuilder
    func nativeGlassEffectID<ID: Hashable & Sendable>(
        _ id: ID,
        in namespace: Namespace.ID,
        transition: NativeGlassTransitionKind = .matchedGeometry
    ) -> some View {
        if #available(macOS 26.0, *) {
            switch transition {
            case .matchedGeometry:
                self
                    .glassEffectID(id, in: namespace)
                    .glassEffectTransition(.matchedGeometry)
            case .materialize:
                self
                    .glassEffectID(id, in: namespace)
                    .glassEffectTransition(.materialize)
            case .identity:
                self
                    .glassEffectID(id, in: namespace)
                    .glassEffectTransition(.identity)
            }
        } else {
            self
        }
    }

    /// Merges multiple sibling Liquid Glass shapes into a single cohesive glass surface via native macOS 26+ `.glassEffectUnion(id:namespace:)`.
    @ViewBuilder
    func nativeGlassEffectUnion<ID: Hashable & Sendable>(
        id: ID,
        namespace: Namespace.ID
    ) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffectUnion(id: id, namespace: namespace)
        } else {
            self
        }
    }
}

public struct FloatingGlassPill<Content: View>: View {
    let isActive: Bool
    let isSolid: Bool
    let isInteractive: Bool
    let activeTint: Color
    let glassID: String?
    let glassNamespace: Namespace.ID?
    let glassTransition: NativeGlassTransitionKind
    let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var useHighContrastSolid: Bool {
        isSolid || reduceTransparency || colorSchemeContrast == .increased
    }

    public init(
        isActive: Bool = false,
        isSolid: Bool = false,
        isInteractive: Bool = false,
        activeTint: Color = ColorTokens.accent,
        glassID: String? = nil,
        glassNamespace: Namespace.ID? = nil,
        glassTransition: NativeGlassTransitionKind = .matchedGeometry,
        @ViewBuilder content: () -> Content
    ) {
        self.isActive = isActive
        self.isSolid = isSolid
        self.isInteractive = isInteractive
        self.activeTint = activeTint
        self.glassID = glassID
        self.glassNamespace = glassNamespace
        self.glassTransition = glassTransition
        self.content = content()
    }

    public var body: some View {
        let increased = colorSchemeContrast == .increased
        return Group {
            if #available(macOS 26.0, *), !useHighContrastSolid {
                // Single-pass native Liquid Glass pill matching LiquidStageContainer optical density
                let pillTint: Color = isActive
                    ? activeTint.opacity(colorScheme == .dark ? 0.38 : 0.24)
                    : (colorScheme == .dark ? Color(nsColor: .windowBackgroundColor).opacity(0.66) : Color.white.opacity(0.76))
                let glassBase = content
                    .background {
                        if isActive {
                            activeTint.opacity(colorScheme == .dark ? 0.14 : 0.08)
                                .allowsHitTesting(false)
                        }
                    }
                    .clipShape(Capsule())
                    .glassEffect(isInteractive ? .regular.tint(pillTint).interactive() : .regular.tint(pillTint), in: Capsule())
                if let glassID, let glassNamespace {
                    glassBase
                        .nativeGlassEffectID(glassID, in: glassNamespace, transition: glassTransition)
                } else {
                    glassBase
                }
            } else {
                content
                    .background {
                        if useHighContrastSolid {
                            ZStack {
                                Color(nsColor: .windowBackgroundColor)
                                if isActive {
                                    activeTint.opacity(0.16)
                                }
                            }
                            .allowsHitTesting(false)
                        } else {
                            ZStack {
                                SurfaceMaterialView(material: colorScheme == .dark ? .hudWindow : .popover)
                                (colorScheme == .dark ? Color.black.opacity(0.46) : Color.white.opacity(0.66))
                                if isActive {
                                    activeTint.opacity(colorScheme == .dark ? 0.28 : 0.18)
                                } else {
                                    Color.white.opacity(colorScheme == .dark ? 0.06 : 0.26)
                                }
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .clipShape(Capsule())
            }
        }
        .overlay {
            ZStack {
                // Subtle internal top/bottom depth framing matching LiquidStageContainer
                if !useHighContrastSolid {
                    Capsule()
                        .fill(
                            LinearGradient(
                                stops: [
                                    .init(color: Color.white.opacity(colorScheme == .dark ? 0.06 : 0.20), location: 0.0),
                                    .init(color: Color.clear, location: 0.18),
                                    .init(color: Color.clear, location: 0.84),
                                    .init(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.045), location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
                // Inner specular catchlight bevel strictly inside the capsule
                if !useHighContrastSolid {
                    Capsule()
                        .inset(by: 1.0)
                        .strokeBorder(
                            LinearGradient(
                                colors: isActive
                                    ? [Color.white.opacity(colorScheme == .dark ? 0.36 : 0.88), activeTint.opacity(0.38)]
                                    : (colorScheme == .dark
                                        ? [Color.white.opacity(0.34), Color.white.opacity(0.12)]
                                        : [Color.white.opacity(0.96), Color.white.opacity(0.44)]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.95
                        )
                }
                // Crisp outer contrast keyline (zero outer shadow clipping)
                Capsule()
                    .strokeBorder(
                        isActive
                            ? activeTint.opacity(increased ? 0.88 : (colorScheme == .dark ? 0.72 : 0.60))
                            : (increased
                                ? Color.primary.opacity(0.55)
                                : (useHighContrastSolid
                                    ? (colorScheme == .dark ? Color.black.opacity(0.62) : Color.black.opacity(0.22))
                                    : (colorScheme == .dark ? Color.black.opacity(0.68) : Color.black.opacity(0.24)))),
                        lineWidth: increased ? 1.5 : 1.15
                    )
            }
            .allowsHitTesting(false)
        }
        .animation(.easeInOut(duration: 0.24), value: isSolid)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: isActive)
    }
}

private struct PasteArcSolidSurfaceKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    /// Propagates PasteArc's active surface mode (`Solid` vs. `Liquid Glass`) to deep child
    /// views (toasts, hover pills, badges, Bento cards, lightboxes) without prop-drilling.
    var pasteArcIsSolidSurface: Bool {
        get { self[PasteArcSolidSurfaceKey.self] }
        set { self[PasteArcSolidSurfaceKey.self] = newValue }
    }
}
