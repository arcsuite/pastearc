import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Dedicated **Pin to Air** (Tear-Off Clips) settings section.
/// Configures default & ghost opacity, gesture behaviors, tear-off drag, and global hotkeys.
struct SettingsAirClipsSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scale: CGFloat { coordinator.userFontScale }

    private var pinShortcutDisplay: String {
        coordinator.shortcutConfig.bindings[.pinLatestToAir]?.displayString ?? "⌥⌘A"
    }

    private var ghostShortcutDisplay: String {
        coordinator.shortcutConfig.bindings[.toggleAirGhostMode]?.displayString ?? "⌃⌥⌘G"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroupCard(
                title: "Tear-Off Floating Clips",
                footer: "Pin any clipboard item (text, code, screenshot, image, or color) above every window so you never have to Cmd+Tab back and forth.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsToggleRow(
                    "Enable Pin to Air",
                    subtitle: "Float borderless clips on top of every window for quick reference while you work.",
                    isOn: $coordinator.airClipConfig.isEnabled,
                    fontScale: scale
                )

                if coordinator.airClipConfig.isEnabled {
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Drag Out of PasteArc to Float",
                        subtitle: "Drag any clip outside the PasteArc window and drop it on your desktop to pin it on screen.",
                        isOn: $coordinator.airClipConfig.tearOffDragEnabled,
                        fontScale: scale
                    )

                    SettingsRowDivider()
                    SettingsControlRow(
                        "External Drag-to-Air Key",
                        subtitle: "Hold this key while dragging text, links, images, or files from any app to float as an Air Clip and save to clipboard history.",
                        fontScale: scale
                    ) {
                        Picker("", selection: $coordinator.airClipConfig.dragHoldKey) {
                            ForEach(AirDragHoldKey.allCases) { key in
                                Text(key.displayName).tag(key)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 210)
                        .accessibilityLabel("External Drag-to-Air Key")
                    }

                    SettingsRowDivider()
                    SettingsControlRow(
                        "Active Air Clips",
                        subtitle: coordinator.activeAirClipCount == 0
                            ? "No floating clips currently on screen. Press \(pinShortcutDisplay) or ⇧⌘P in PasteArc."
                            : "\(coordinator.activeAirClipCount) floating clip\(coordinator.activeAirClipCount == 1 ? "" : "s") currently on screen.",
                        fontScale: scale
                    ) {
                        Button("Close All (\(coordinator.activeAirClipCount))") {
                            coordinator.closeAllAirClips()
                            state.showStatus("Closed all floating Air Clips.")
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .disabled(coordinator.activeAirClipCount == 0)
                    }
                }
            }
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.airClipConfig.isEnabled)

            if coordinator.airClipConfig.isEnabled {
                SettingsGroupCard(
                    title: "Opacity & Ghost Click-Through",
                    footer: "In Ghost Mode, mouse clicks and typing pass directly through the card to the window underneath. Hold Option (⌥) anytime to temporarily grab or exit Ghost Mode, or press \(ghostShortcutDisplay).",
                    isSolid: isSolid,
                    fontScale: scale
                ) {
                    SettingsControlRow(
                        "Default Card Opacity",
                        subtitle: "Starting transparency for newly pinned Air Clips (\(Int((coordinator.airClipConfig.defaultOpacity * 100).rounded()))%).",
                        fontScale: scale
                    ) {
                        Slider(
                            value: $coordinator.airClipConfig.defaultOpacity,
                            in: AirClipConfiguration.minOpacity...AirClipConfiguration.maxOpacity,
                            step: 0.02
                        )
                        .frame(width: 150)
                        .accessibilityLabel("Default Card Opacity")
                        .accessibilityValue("\(Int((coordinator.airClipConfig.defaultOpacity * 100).rounded())) percent")
                    }

                    SettingsRowDivider()
                    SettingsControlRow(
                        "Ghost Mode Opacity",
                        subtitle: "Automatic dim level when Click-Through Ghost Mode is active (\(Int((coordinator.airClipConfig.ghostModeOpacity * 100).rounded()))%).",
                        fontScale: scale
                    ) {
                        Slider(
                            value: $coordinator.airClipConfig.ghostModeOpacity,
                            in: AirClipConfiguration.minGhostOpacity...AirClipConfiguration.maxGhostOpacity,
                            step: 0.02
                        )
                        .frame(width: 150)
                        .accessibilityLabel("Ghost Mode Opacity")
                        .accessibilityValue("\(Int((coordinator.airClipConfig.ghostModeOpacity * 100).rounded())) percent")
                    }

                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Scroll Over Card to Adjust Opacity",
                        subtitle: "Tune card transparency smoothly with two-finger scroll or mouse wheel.",
                        isOn: $coordinator.airClipConfig.scrollToAdjustOpacity,
                        fontScale: scale
                    )

                    if coordinator.airClipConfig.scrollToAdjustOpacity {
                        SettingsRowDivider()
                        SettingsControlRow(
                            "Scroll Opacity Behavior",
                            subtitle: coordinator.airClipConfig.scrollOpacityMode == .smartAuto
                                ? "Long text scrolls naturally; use Option (⌥) + Scroll or scroll the top header strip for opacity. Images & short cards adjust directly."
                                : "Normal scroll always scrolls content; hold Option (⌥) + Scroll anywhere on a card to adjust opacity.",
                            fontScale: scale
                        ) {
                            Picker("", selection: $coordinator.airClipConfig.scrollOpacityMode) {
                                ForEach(AirScrollOpacityMode.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 200)
                            .accessibilityLabel("Scroll Opacity Behavior")
                        }
                    }
                }

                SettingsGroupCard(
                    title: "Dismiss Gestures & Shortcuts",
                    footer: "Closing an Air Clip never deletes the item from your PasteArc clipboard history.",
                    isSolid: isSolid,
                    fontScale: scale
                ) {
                    SettingsToggleRow(
                        "Double-Click Card to Close",
                        subtitle: "Quickly dismiss any Air Clip with a double-click.",
                        isOn: $coordinator.airClipConfig.doubleClickToClose,
                        fontScale: scale
                    )

                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Toss / Flick to Dismiss",
                        subtitle: "Briskly flick a floating card or push it past a screen edge to dismiss it with momentum.",
                        isOn: $coordinator.airClipConfig.tossToDismiss,
                        fontScale: scale
                    )

                    SettingsRowDivider()
                    SettingsControlRow(
                        "Global Shortcuts",
                        subtitle: "Pin Latest (\(pinShortcutDisplay)) · Toggle Ghost Mode (\(ghostShortcutDisplay)) · In-Stage Pin (⇧⌘P).",
                        fontScale: scale
                    ) {
                        Button("Customize Shortcuts") {
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                coordinator.selectedSettingsSection = .shortcuts
                            }
                            HapticDetentEngine.scrubTick()
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}
