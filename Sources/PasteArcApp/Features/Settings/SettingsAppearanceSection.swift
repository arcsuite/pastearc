import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Appearance & Layout settings featuring the signature Liquid Glass vs. Solid visual switcher,
/// default clipboard view mode selector, and window/density controls.
struct SettingsAppearanceSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var viewModeNamespace

    private var scale: CGFloat { coordinator.userFontScale }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroupCard(
                title: "Interface Surface",
                footer: "Both Liquid Glass and Solid automatically follow your macOS Light & Dark Mode settings and honor Reduce Transparency.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SurfaceAppearanceSwitcherCard(
                    selection: $coordinator.surfaceAppearance,
                    fontScale: scale
                )
            }

            SettingsGroupCard(title: "Default Clipboard View", isSolid: isSolid, fontScale: scale) {
                HStack(spacing: 10) {
                    ForEach(ClipboardViewMode.allCases) { mode in
                        let isSelected = coordinator.viewMode == mode
                        Button {
                            guard coordinator.viewMode != mode else { return }
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                coordinator.viewMode = mode
                            }
                            HapticDetentEngine.scrubTick()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: mode.symbolName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(isSelected ? ColorTokens.accent : ColorTokens.secondaryText)
                                Text(mode.displayName)
                                    .font(.system(size: 12.5 * scale, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(ColorTokens.primaryText)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(ColorTokens.accent.opacity(colorScheme == .dark ? 0.20 : 0.12))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .strokeBorder(ColorTokens.accent.opacity(0.55), lineWidth: 1.1)
                                        )
                                        .matchedGeometryEffect(id: "DefaultViewModeCard", in: viewModeNamespace)
                                } else {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                                        )
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(TactilePressButtonStyle())
                    }
                }
                .padding(12)
            }

            SettingsGroupCard(title: "Window & Density", isSolid: isSolid, fontScale: scale) {
                SettingsToggleRow(
                    "Keep Window Open When Clicking Outside",
                    subtitle: "Pin the main stage so it stays visible while you work across apps.",
                    isOn: $coordinator.isWindowPinned,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    "Compact Row Density",
                    subtitle: "Show more clips at once with tighter vertical spacing.",
                    isOn: $coordinator.isCompactDensity,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    "Subtle Auto-Fading Scrollbars",
                    subtitle: "Show slim native overlay scrollbars while scrolling in lists, previews, and inspectors.",
                    isOn: $coordinator.showScrollbars,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsControlRow(
                    "Stage Position & Dimensions",
                    subtitle: "Restore PasteArc's floating panel to its default center-stage frame.",
                    fontScale: scale
                ) {
                    Button("Reset Frame") {
                        coordinator.onResetWindowPosition?()
                        state.showStatus("Window frame reset to Center-Stage default.")
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
            }
        }
    }
}
