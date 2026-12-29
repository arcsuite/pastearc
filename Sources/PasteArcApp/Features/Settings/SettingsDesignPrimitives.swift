import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Grouped macOS settings container with consistent breathing space, subtle hairline borders,
/// and seamless adaptation between Liquid Glass and Solid modes (plus Light & Dark appearances).
struct SettingsGroupCard<Content: View>: View {
    let title: String?
    let footer: String?
    let isSolid: Bool
    let fontScale: CGFloat
    let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var useSolidSurface: Bool {
        isSolid || reduceTransparency
    }

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    init(
        title: String? = nil,
        footer: String? = nil,
        isSolid: Bool,
        fontScale: CGFloat = 1.0,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.isSolid = isSolid
        self.fontScale = fontScale
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 12 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardFill)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(cardStroke)

            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 11 * fontScale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var cardFill: Color {
        if useSolidSurface {
            return colorScheme == .dark
                ? Color(nsColor: .controlBackgroundColor).opacity(0.85)
                : Color(nsColor: .controlBackgroundColor)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.075)
            : Color.white.opacity(0.72)
    }

    private var cardStroke: some View {
        let strokeOpacity: Double = isHighContrast
            ? (colorScheme == .dark ? 0.34 : 0.30)
            : (useSolidSurface ? (colorScheme == .dark ? 0.11 : 0.09) : (colorScheme == .dark ? 0.12 : 0.085))
        return RoundedRectangle(cornerRadius: 13, style: .continuous)
            .strokeBorder(
                (colorScheme == .dark ? Color.white : Color.black).opacity(strokeOpacity),
                lineWidth: isHighContrast ? 1.15 : 0.75
            )
            .allowsHitTesting(false)
    }
}

/// Hairline horizontal divider aligned cleanly inside a `SettingsGroupCard`.
struct SettingsRowDivider: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let isHighContrast = colorSchemeContrast == .increased
        Rectangle()
            .fill((colorScheme == .dark ? Color.white : Color.black).opacity(isHighContrast ? 0.22 : (colorScheme == .dark ? 0.08 : 0.07)))
            .frame(height: isHighContrast ? 1.0 : 0.75)
            .padding(.horizontal, 14)
    }
}

/// Apple System Settings-style toggle row: clear title + optional subtitle on the left, native switch on the right.
struct SettingsToggleRow: View {
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool
    let fontScale: CGFloat
    var isDisabled: Bool = false

    init(
        _ title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        fontScale: CGFloat = 1.0,
        isDisabled: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.fontScale = fontScale
        self.isDisabled = isDisabled
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13 * fontScale, weight: .regular))
                    .foregroundStyle(isDisabled ? ColorTokens.secondaryText : ColorTokens.primaryText)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isDisabled)
                .accessibilityLabel(title)
                .accessibilityHint(subtitle ?? "")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// Apple System Settings-style row with title/subtitle on the left and a custom trailing control on the right.
struct SettingsControlRow<Control: View>: View {
    let title: String
    let subtitle: String?
    let fontScale: CGFloat
    let control: Control

    init(
        _ title: String,
        subtitle: String? = nil,
        fontScale: CGFloat = 1.0,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.subtitle = subtitle
        self.fontScale = fontScale
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13 * fontScale, weight: .regular))
                    .foregroundStyle(ColorTokens.primaryText)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Signature visual Surface Appearance Switcher (**Liquid Glass** vs. **Solid**).
/// Renders two tactile side-by-side miniature stage previews over an abstract desktop wallpaper
/// with instant 120Hz selection morphing and haptic feedback.
struct SurfaceAppearanceSwitcherCard: View {
    @Binding var selection: SurfaceAppearanceStyle
    let fontScale: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var switcherNamespace

    var body: some View {
        HStack(spacing: 14) {
            ForEach(SurfaceAppearanceStyle.allCases) { style in
                SurfaceOptionTile(
                    style: style,
                    isSelected: selection == style,
                    fontScale: fontScale,
                    namespace: switcherNamespace
                ) {
                    guard selection != style else { return }
                    withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                        selection = style
                    }
                    HapticDetentEngine.scrubTick()
                }
            }
        }
        .padding(14)
    }
}

/// Tactile 3-way Color Theme selector (**System**, **Light**, **Dark**) for Settings → Appearance.
/// Drives `NSApp.appearance` globally across every PasteArc surface with 0% idle CPU.
struct ColorThemeModePicker: View {
    @Binding var selection: ColorThemeMode
    let fontScale: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var themeNamespace

    var body: some View {
        HStack(spacing: 3) {
            ForEach(ColorThemeMode.allCases) { mode in
                let isSelected = selection == mode
                Button {
                    guard selection != mode else { return }
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        selection = mode
                    }
                    HapticDetentEngine.scrubTick()
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: mode.symbolName)
                            .font(.system(size: 10.5 * fontScale, weight: .semibold))
                        Text(mode.displayName)
                            .font(.system(size: 11.5 * fontScale, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? ColorTokens.accent : ColorTokens.secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background {
                        if isSelected {
                            if reduceMotion {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(ColorTokens.accent.opacity(colorScheme == .dark ? 0.22 : 0.14))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(ColorTokens.accent.opacity(0.45), lineWidth: 0.75)
                                    )
                            } else {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(ColorTokens.accent.opacity(colorScheme == .dark ? 0.22 : 0.14))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(ColorTokens.accent.opacity(0.45), lineWidth: 0.75)
                                    )
                                    .matchedGeometryEffect(id: "ColorThemeSelectionPill", in: themeNamespace)
                            }
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(mode.displayName) theme")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), lineWidth: 0.6)
        )
    }
}

private struct SurfaceOptionTile: View {
    let style: SurfaceAppearanceStyle
    let isSelected: Bool
    let fontScale: CGFloat
    let namespace: Namespace.ID
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = SettingsTileHoverState()

    private var isGlass: Bool { style == .liquidGlass }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                // Live miniature PasteArc stage preview
                ZStack {
                    wallpaperBackdrop
                    miniStagePreview
                        .padding(10)
                }
                .frame(height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? ColorTokens.accent.opacity(0.85)
                                : (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)),
                            lineWidth: isSelected ? 2.0 : 0.8
                        )
                )

                // Label + active checkmark badge
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 5) {
                            Image(systemName: style.symbolName)
                                .font(.system(size: 11.5 * fontScale, weight: .semibold))
                                .foregroundStyle(isSelected ? ColorTokens.accent : ColorTokens.secondaryText)
                            Text(style.displayName)
                                .font(.system(size: 13 * fontScale, weight: .semibold))
                                .foregroundStyle(ColorTokens.primaryText)
                        }
                        Text(isGlass ? "Translucent optical glass" : "Crisp high-contrast opaque")
                            .font(.system(size: 11 * fontScale))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    ZStack {
                        Circle()
                            .strokeBorder(
                                isSelected ? ColorTokens.accent : Color.primary.opacity(0.22),
                                lineWidth: 1.4
                            )
                            .frame(width: 18, height: 18)

                        if isSelected {
                            Circle()
                                .fill(ColorTokens.accent)
                                .frame(width: 18, height: 18)
                                .overlay(
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.white)
                                )
                                .matchedGeometryEffect(id: "SurfaceActiveCheck", in: namespace)
                        }
                    }
                    .padding(.top, 1)
                }
                .padding(.horizontal, 2)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        isSelected
                            ? ColorTokens.accent.opacity(colorScheme == .dark ? 0.14 : 0.08)
                            : (hover.isHovering
                                ? Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.04)
                                : Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.02))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? ColorTokens.accent.opacity(0.55)
                            : (hover.isHovering ? Color.primary.opacity(0.18) : Color.primary.opacity(0.08)),
                        lineWidth: isSelected ? 1.25 : 0.75
                    )
            )
            .scaleEffect(hover.isHovering && !reduceMotion ? 1.01 : 1.0)
            .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: hover.isHovering)
            .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: isSelected)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .accessibilityLabel("\(style.displayName) appearance")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Subtle macOS-style abstract desktop wallpaper behind the mini preview so Glass refraction is unmistakable.
    private var wallpaperBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.10, green: 0.15, blue: 0.28), Color(red: 0.18, green: 0.11, blue: 0.24)]
                    : [Color(red: 0.76, green: 0.87, blue: 0.99), Color(red: 0.89, green: 0.82, blue: 0.98)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color.cyan.opacity(colorScheme == .dark ? 0.45 : 0.55), .clear],
                        center: .center,
                        startRadius: 2,
                        endRadius: 48
                    )
                )
                .frame(width: 96, height: 96)
                .offset(x: -44, y: -22)

            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color.indigo.opacity(colorScheme == .dark ? 0.50 : 0.42), .clear],
                        center: .center,
                        startRadius: 2,
                        endRadius: 52
                    )
                )
                .frame(width: 104, height: 104)
                .offset(x: 48, y: 26)
        }
    }

    /// Stylized miniature PasteArc stage demonstrating Liquid Glass translucency vs Solid crispness.
    private var miniStagePreview: some View {
        VStack(spacing: 6) {
            // Mini search bar pill
            HStack(spacing: 5) {
                Circle()
                    .fill(ColorTokens.accent.opacity(0.85))
                    .frame(width: 6, height: 6)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.primary.opacity(0.28))
                    .frame(width: 58, height: 4.5)
                Spacer()
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 18, height: 6)
            }
            .padding(.horizontal, 8)
            .frame(height: 18)
            .background(miniSurfaceFill(elevated: true))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(miniBorderColor, lineWidth: 0.7)
            )

            // Mini clip cards
            HStack(spacing: 6) {
                miniClipCard(highlighted: true)
                miniClipCard(highlighted: false)
            }
        }
        .padding(8)
        .background(miniSurfaceFill(elevated: false))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(miniOuterRimColor, lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.12), radius: 6, y: 3)
    }

    private func miniClipCard(highlighted: Bool) -> some View {
        let cardFill: Color = {
            if highlighted {
                return ColorTokens.accent.opacity(isGlass ? 0.22 : 0.16)
            }
            if isGlass {
                return colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.45)
            }
            return colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
        }()
        let borderColor: Color = highlighted ? ColorTokens.accent.opacity(0.55) : miniBorderColor

        return VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(highlighted ? ColorTokens.accent.opacity(0.75) : Color.primary.opacity(0.28))
                .frame(width: highlighted ? 44 : 36, height: 4.5)
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.primary.opacity(0.16))
                .frame(maxWidth: .infinity)
                .frame(height: 4)
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.primary.opacity(0.12))
                .frame(width: 32, height: 4)
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(borderColor, lineWidth: highlighted ? 0.9 : 0.6)
        )
    }

    @ViewBuilder
    private func miniSurfaceFill(elevated: Bool) -> some View {
        if isGlass {
            ZStack {
                (colorScheme == .dark
                    ? Color.black.opacity(elevated ? 0.32 : 0.36)
                    : Color.white.opacity(elevated ? 0.62 : 0.50))
                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.16 : 0.45),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        } else {
            Color(nsColor: .windowBackgroundColor)
        }
    }

    private var miniBorderColor: Color {
        if isGlass {
            return colorScheme == .dark ? Color.white.opacity(0.22) : Color.white.opacity(0.78)
        }
        return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.12)
    }

    private var miniOuterRimColor: Color {
        if isGlass {
            return colorScheme == .dark ? Color.white.opacity(0.32) : Color.white.opacity(0.92)
        }
        return colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.16)
    }
}

@MainActor
@Observable
private final class SettingsTileHoverState {
    var isHovering: Bool = false
}

/// Unified, reset-aware Accessibility permission warning card for Settings sections
/// whose features rely on macOS Accessibility (Revolver, Finder Cut, Direct Auto-Paste, Burn Copy).
struct SettingsAccessibilityRequirementCard: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let featureName: String
    let missingReason: String
    let isSolid: Bool
    let fontScale: CGFloat

    var body: some View {
        let isReset = coordinator.isAccessibilityPermissionReset
        let tint = ColorTokens.sensitiveWarning
        SettingsGroupCard(isSolid: isSolid, fontScale: fontScale) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tint.opacity(0.16))
                        .frame(width: 34, height: 34)
                    Image(systemName: isReset ? "exclamationmark.shield.fill" : "bolt.shield.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(isReset
                         ? "Accessibility Permission Was Reset"
                         : "\(featureName) Needs Accessibility")
                        .font(.system(size: 12.5 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Text(isReset
                         ? "macOS reset PasteArc's Accessibility permission (common after an update), so \(featureName) is paused. Open Accessibility Settings, remove PasteArc (−), add it back (+), and relaunch."
                         : missingReason)
                        .font(.system(size: 11 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Button {
                        coordinator.refreshAccessibilityStatus()
                        state.accessibilityGranted = coordinator.isAccessibilityGranted
                        if coordinator.isAccessibilityGranted {
                            state.showStatus("Accessibility permission verified.")
                        } else if isReset {
                            state.showStatus("Still not trusted — remove PasteArc (−), re-add (+), and relaunch.")
                        } else {
                            state.showStatus("Accessibility is still off in System Settings.")
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                    .accessibilityLabel("Refresh Accessibility Permission Status")
                    .help("Re-check Accessibility permission")

                    Button(isReset ? "Fix…" : "Grant…") {
                        coordinator.requestAccessibilityForAutoPaste()
                        state.showStatus(isReset
                            ? "Remove PasteArc (−) and re-add (+) in Privacy & Security → Accessibility."
                            : "Enable PasteArc in Privacy & Security → Accessibility.")
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)
                }
                .fixedSize()
            }
            .padding(14)
        }
    }
}
