import SwiftUI

/// Spotlight-clean hover & selection surface modifier for list rows and bento cards.
/// Transparent when unselected so native Liquid Glass breathes; subtle frosted pill on hover/selection.
public struct SpecularGlassCardModifier: ViewModifier {
    let isSelected: Bool
    let accentColor: Color
    let isBento: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.pasteArcIsSolidSurface) private var isSolidSurface

    private let hoverState = HoverTrackerState()

    private var useSolid: Bool { isSolidSurface || reduceTransparency }

    public init(isSelected: Bool, accentColor: Color = ColorTokens.accent, isBento: Bool = false) {
        self.isSelected = isSelected
        self.accentColor = accentColor
        self.isBento = isBento
    }

    public func body(content: Content) -> some View {
        let radius: CGFloat = isBento ? 14 : 10
        content
            .background(rowSurface)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(rimOverlay)
            .offset(y: (isBento && hoverState.isHovering && !reduceMotion) ? -1.5 : 0)
            .shadow(
                color: cardShadowColor,
                radius: (isBento && (isSelected || hoverState.isHovering)) ? 5 : 0,
                y: (isBento && (isSelected || hoverState.isHovering)) ? 2 : 0
            )
            .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: hoverState.isHovering)
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isSelected)
            .onHover { hovering in
                hoverState.isHovering = hovering
            }
    }

    private var cardShadowColor: Color {
        guard isBento, (isSelected || hoverState.isHovering) else { return .clear }
        if isSelected {
            return accentColor.opacity(colorScheme == .dark ? 0.26 : 0.16)
        }
        return Color.black.opacity(colorScheme == .dark ? 0.20 : 0.07)
    }

    @ViewBuilder
    private var rowSurface: some View {
        if isSelected {
            ZStack {
                if isBento {
                    if useSolid {
                        colorScheme == .dark ? Color(nsColor: .controlBackgroundColor) : Color.white
                    } else {
                        colorScheme == .dark ? Color.white.opacity(0.09) : Color.white.opacity(0.84)
                    }
                }
                accentColor.opacity(useSolid ? (colorScheme == .dark ? 0.22 : 0.13) : (colorScheme == .dark ? 0.22 : 0.14))
            }
        } else if hoverState.isHovering {
            if isBento {
                if useSolid {
                    colorScheme == .dark ? Color.white.opacity(0.115) : Color.white
                } else {
                    colorScheme == .dark ? Color.white.opacity(0.115) : Color.white.opacity(0.88)
                }
            } else {
                Color.primary.opacity(0.08)
            }
        } else if isBento {
            if useSolid {
                colorScheme == .dark ? Color.white.opacity(0.075) : Color(nsColor: .controlBackgroundColor)
            } else {
                colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.68)
            }
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var rimOverlay: some View {
        let radius: CGFloat = isBento ? 14 : 10
        if isSelected {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(accentColor.opacity(colorScheme == .dark ? 0.58 : 0.52), lineWidth: 1.25)
                .allowsHitTesting(false)
        } else if isBento {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    hoverState.isHovering
                        ? accentColor.opacity(0.40)
                        : (useSolid
                            ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11))
                            : (colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.10))),
                    lineWidth: hoverState.isHovering ? 1.0 : 0.8
                )
                .allowsHitTesting(false)
        }
    }
}

@MainActor
@Observable
private final class HoverTrackerState {
    var isHovering: Bool = false
}

/// Crisp, tactile macOS keyboard shortcut cap (`⌘1`, `↵`, `⇧↵`, `Esc`).
public struct KeycapBadge: View {
    public let text: String
    public let fontScale: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    public init(_ text: String, fontScale: CGFloat = 1.0) {
        self.text = text
        self.fontScale = fontScale
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 10 * fontScale, weight: .semibold, design: .rounded))
            .foregroundStyle(ColorTokens.primaryText.opacity(colorScheme == .dark ? 0.78 : 0.72))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.76))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.15),
                        lineWidth: 0.7
                    )
            )
    }
}

/// 120Hz tactile button press style with subtle spring scale detent.
public struct TactilePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Zero-layout-shift floating glass toast pill with optional integrated modern action button (e.g. Undo).
public struct FloatingGlassToast: View {
    public let message: String
    public let fontScale: CGFloat
    public let actionTitle: String?
    public let actionSymbol: String?
    public let actionShortcut: String?
    public let onAction: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.pasteArcIsSolidSurface) private var isSolidSurface
    private let hoverState = HoverTrackerState()

    private var useSolid: Bool { isSolidSurface || reduceTransparency }

    public init(
        message: String,
        fontScale: CGFloat = 1.0,
        actionTitle: String? = nil,
        actionSymbol: String? = nil,
        actionShortcut: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.message = message
        self.fontScale = fontScale
        self.actionTitle = actionTitle
        self.actionSymbol = actionSymbol
        self.actionShortcut = actionShortcut
        self.onAction = onAction
    }

    public var body: some View {
        let label = HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: actionTitle != nil ? "trash.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 13 * fontScale, weight: .semibold))
                    .foregroundStyle(actionTitle != nil ? ColorTokens.sensitiveWarning : ColorTokens.accent)
                Text(message)
                    .font(.system(size: 12 * fontScale, weight: .medium))
                    .contentTransition(.interpolate)
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(1)
            }

            if let actionTitle, let onAction {
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12))
                    .frame(width: 0.75, height: 14)

                Button(action: onAction) {
                    HStack(spacing: 4.5) {
                        if let actionSymbol {
                            Image(systemName: actionSymbol)
                                .font(.system(size: 10.5 * fontScale, weight: .bold))
                        }
                        Text(actionTitle)
                            .font(.system(size: 11.5 * fontScale, weight: .semibold))
                        if let actionShortcut, !actionShortcut.isEmpty {
                            Text(actionShortcut)
                                .font(.system(size: 9.5 * fontScale, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.24))
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(
                        Capsule().fill(
                            LinearGradient(
                                colors: [
                                    ColorTokens.accent.opacity(hoverState.isHovering ? 1.0 : 0.92),
                                    ColorTokens.accent.opacity(hoverState.isHovering ? 0.88 : 0.78)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.28 : 0.45), lineWidth: 0.75)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .onHover { hovering in
                    hoverState.isHovering = hovering
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, actionTitle != nil ? 6 : 12)
        .padding(.vertical, actionTitle != nil ? 5 : 6.5)

        Group {
            if useSolid {
                label
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(Capsule())
            } else if #available(macOS 26.0, *) {
                let scrim = colorScheme == .dark ? Color(nsColor: .windowBackgroundColor).opacity(0.70) : Color.white.opacity(0.78)
                label
                    .clipShape(Capsule())
                    .glassEffect(.regular.tint(scrim), in: Capsule())
            } else {
                label
                    .background {
                        ZStack {
                            SurfaceMaterialView(material: colorScheme == .dark ? .hudWindow : .popover)
                            colorScheme == .dark ? Color.black.opacity(0.46) : Color.white.opacity(0.66)
                        }
                    }
                    .clipShape(Capsule())
            }
        }
        .overlay(
            ZStack {
                if !useSolid {
                    Capsule()
                        .inset(by: 1.0)
                        .strokeBorder(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.32), Color.white.opacity(0.09)]
                                    : [Color.white.opacity(0.95), Color.white.opacity(0.40)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                }
                Capsule()
                    .strokeBorder(
                        useSolid
                            ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.18))
                            : (colorScheme == .dark ? Color.black.opacity(0.66) : Color.black.opacity(0.24)),
                        lineWidth: 1.05
                    )
            }
            .allowsHitTesting(false)
        )
        .shadow(
            color: useSolid ? Color.black.opacity(colorScheme == .dark ? 0.36 : 0.14) : .clear,
            radius: useSolid ? 10 : 0,
            y: useSolid ? 3 : 0
        )
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: message)
    }
}

/// Modern unified Liquid Glass prominent capsule button style matching PasteArc's visual identity.
public struct PasteArcProminentCapsuleButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        PasteArcProminentCapsuleBody(
            configuration: configuration,
            colorScheme: colorScheme,
            controlSize: controlSize,
            reduceMotion: reduceMotion,
            isEnabled: isEnabled
        )
    }
}

private struct PasteArcProminentCapsuleBody: View {
    let configuration: ButtonStyleConfiguration
    let colorScheme: ColorScheme
    let controlSize: ControlSize
    let reduceMotion: Bool
    let isEnabled: Bool
    private let hoverState = HoverTrackerState()

    private var hPad: CGFloat {
        switch controlSize {
        case .mini: 9
        case .small: 11
        default: 14
        }
    }

    private var minHeight: CGFloat {
        switch controlSize {
        case .mini: 22
        case .small: 26
        default: 30
        }
    }

    private var fontSize: CGFloat {
        switch controlSize {
        case .mini: 10.5
        case .small: 11.5
        default: 12.5
        }
    }

    var body: some View {
        let baseTint: Color = (configuration.role == .destructive)
            ? Color(nsColor: .systemRed)
            : ColorTokens.accent

        configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(.white.opacity(isEnabled ? 1.0 : 0.65))
            .padding(.horizontal, hPad)
            .frame(minHeight: minHeight)
            .background(
                Capsule().fill(
                    LinearGradient(
                        colors: [
                            baseTint.opacity(hoverState.isHovering ? 1.0 : 0.92),
                            baseTint.opacity(hoverState.isHovering ? 0.88 : 0.78)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .overlay(
                ZStack {
                    Capsule()
                        .inset(by: 0.75)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.34 : 0.50),
                                    Color.white.opacity(0.06)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                    Capsule()
                        .strokeBorder(
                            Color.black.opacity(colorScheme == .dark ? 0.42 : 0.16),
                            lineWidth: 0.85
                        )
                }
                .allowsHitTesting(false)
            )
            .clipShape(Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.86 : 1.0) : 0.55)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1.0)
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: hoverState.isHovering)
            .onHover { hoverState.isHovering = $0 }
    }
}

/// Modern unified Liquid Glass secondary capsule button style matching PasteArc's visual identity.
public struct PasteArcGlassCapsuleButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        PasteArcGlassCapsuleBody(
            configuration: configuration,
            colorScheme: colorScheme,
            controlSize: controlSize,
            reduceMotion: reduceMotion,
            isEnabled: isEnabled
        )
    }
}

private struct PasteArcGlassCapsuleBody: View {
    let configuration: ButtonStyleConfiguration
    let colorScheme: ColorScheme
    let controlSize: ControlSize
    let reduceMotion: Bool
    let isEnabled: Bool
    private let hoverState = HoverTrackerState()

    private var hPad: CGFloat {
        switch controlSize {
        case .mini: 9
        case .small: 11
        default: 13
        }
    }

    private var minHeight: CGFloat {
        switch controlSize {
        case .mini: 22
        case .small: 26
        default: 30
        }
    }

    private var fontSize: CGFloat {
        switch controlSize {
        case .mini: 10.5
        case .small: 11.5
        default: 12.0
        }
    }

    var body: some View {
        let isDestructive = configuration.role == .destructive
        let fillColor: Color = isDestructive
            ? Color(nsColor: .systemRed).opacity(hoverState.isHovering ? 0.22 : 0.13)
            : (colorScheme == .dark
                ? Color.white.opacity(hoverState.isHovering ? 0.16 : 0.10)
                : Color.black.opacity(hoverState.isHovering ? 0.10 : 0.055))
        let fgColor: Color = isDestructive ? Color(nsColor: .systemRed) : ColorTokens.primaryText
        let borderColor: Color = isDestructive
            ? Color(nsColor: .systemRed).opacity(hoverState.isHovering ? 0.55 : 0.35)
            : (colorScheme == .dark
                ? Color.white.opacity(hoverState.isHovering ? 0.28 : 0.16)
                : Color.black.opacity(hoverState.isHovering ? 0.18 : 0.12))

        configuration.label
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(fgColor.opacity(isEnabled ? 1.0 : 0.55))
            .padding(.horizontal, hPad)
            .frame(minHeight: minHeight)
            .background(Capsule().fill(fillColor))
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 0.85)
                    .allowsHitTesting(false)
            )
            .clipShape(Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1.0) : 0.55)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1.0)
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: hoverState.isHovering)
            .onHover { hoverState.isHovering = $0 }
    }
}

/// Refined architectural ambient depth layer behind translucent macOS panels.
public struct AmbientGlassBackdrop: View {
    public init() {}

    public var body: some View {
        SurfaceMaterialView(material: .popover)
    }
}

public extension View {
    func specularGlassCard(isSelected: Bool, accentColor: Color = ColorTokens.accent, isBento: Bool = false) -> some View {
        modifier(SpecularGlassCardModifier(isSelected: isSelected, accentColor: accentColor, isBento: isBento))
    }

    /// Unified modern PasteArc prominent Liquid Glass capsule button.
    func nativeProminentCapsuleButton() -> some View {
        self.buttonStyle(PasteArcProminentCapsuleButtonStyle())
    }

    /// Unified modern PasteArc secondary Liquid Glass capsule button.
    func nativeGlassCapsuleButton() -> some View {
        self.buttonStyle(PasteArcGlassCapsuleButtonStyle())
    }
}
