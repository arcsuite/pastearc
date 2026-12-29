import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Appearance & Layout settings featuring the signature Liquid Glass vs. Solid visual switcher
/// and window/density controls.
struct SettingsAppearanceSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool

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
                    "Show Scrollbars While Scrolling",
                    subtitle: "Display slim native overlay scrollbars while scrolling through lists and previews.",
                    isOn: $coordinator.showScrollbars,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsControlRow(
                    "Window Position & Size",
                    subtitle: "Reset the main PasteArc window to its default centered size and position.",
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
