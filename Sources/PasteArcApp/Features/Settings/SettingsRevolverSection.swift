import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices

/// Dedicated Revolver & Sticky Text-Box Hook settings:
/// master enable/disable, outer-lip micro-notch appearance mode, and per-app mute controls.
struct SettingsRevolverSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scale: CGFloat { coordinator.userFontScale }

    private var revolverShortcutDisplay: String {
        coordinator.shortcutConfig.bindings[.inlineGhostPaste]?.displayString ?? "⌃⌥V"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if AccessibilityPermissionHelper.isDirectBuild && coordinator.revolverEnabled && !coordinator.isAccessibilityGranted {
                SettingsAccessibilityRequirementCard(
                    coordinator: coordinator,
                    state: state,
                    featureName: "Revolver Text-Box Button & Cursor Anchoring",
                    missingReason: "Grant Accessibility access in System Settings → Privacy & Security → Accessibility so the Text-Box Quick Button appears beside text fields and Revolver anchors right at your cursor.",
                    isSolid: isSolid,
                    fontScale: scale
                )
            }

            SettingsGroupCard(
                title: "3D Quick-Paste Cylinder",
                footer: "Turning off Revolver frees its global shortcut (\(revolverShortcutDisplay)) and hides Revolver buttons from the Command Bar.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsToggleRow(
                    "Enable Revolver",
                    subtitle: "3D revolving quick-paste dial anchored right at your cursor or active text box.",
                    isOn: $coordinator.revolverEnabled,
                    fontScale: scale
                )

                if coordinator.revolverEnabled {
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Show Item Icons",
                        subtitle: "Display app, file, color swatch, or thumbnail icons on the left side of Revolver items.",
                        isOn: $coordinator.revolverShowItemIcons,
                        fontScale: scale
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))

                    SettingsRowDivider()
                    SettingsControlRow(
                        "Quick Controls",
                        subtitle: "Scroll or ↑/↓ to spin · Click or Return to paste · ⇧Return plain text · ⌘⌫ remove.",
                        fontScale: scale
                    ) {
                        Button("Shortcut (\(revolverShortcutDisplay))") {
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                coordinator.selectedSettingsSection = .shortcuts
                            }
                            HapticDetentEngine.scrubTick()
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .accessibilityLabel("Customize Revolver keyboard shortcut, currently \(revolverShortcutDisplay)")
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.revolverEnabled)

            if AccessibilityPermissionHelper.isDirectBuild {
                SettingsGroupCard(
                    title: "Sticky Text-Box Hook",
                    footer: "Shows a small quick-launch button on the outside edge of active text fields so you can open Revolver with one click. Automatically hidden in password fields, terminals, and Ignored Apps.",
                    isSolid: isSolid,
                    fontScale: scale
                ) {
                    SettingsToggleRow(
                        "Enable Text-Box Quick Button",
                        subtitle: coordinator.revolverEnabled
                            ? "Show a subtle quick-launch button on the outside edge of focused text boxes."
                            : "Requires Revolver to be enabled above.",
                        isOn: Binding(
                            get: { coordinator.revolverEnabled && coordinator.inlineTextHookEnabled },
                            set: { coordinator.inlineTextHookEnabled = $0 }
                        ),
                        fontScale: scale
                    )
                    .disabled(!coordinator.revolverEnabled)
                    .opacity(coordinator.revolverEnabled ? 1.0 : 0.55)

                    if coordinator.revolverEnabled && coordinator.inlineTextHookEnabled {
                        SettingsRowDivider()
                        SettingsControlRow(
                            "When to Show Button",
                            subtitle: coordinator.inlineTextHookMode == .smart
                                ? "Appears on active text boxes and automatically fades out while you type or scroll."
                                : "Appears only when the focused text box is empty.",
                            fontScale: scale
                        ) {
                            Picker("When to Show Text-Box Button", selection: $coordinator.inlineTextHookMode) {
                                Text("Empty Only").tag(InlineTextHookMode.emptyFieldsOnly)
                                Text("Smart").tag(InlineTextHookMode.smart)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 196)
                            .accessibilityLabel("When to show Revolver Text-Box button")
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    if coordinator.revolverEnabled && !coordinator.inlineHookMutedBundleIDs.isEmpty {
                        SettingsRowDivider()
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Muted Hook Apps (\(coordinator.inlineHookMutedBundleIDs.count))")
                                .font(.system(size: 11 * scale, weight: .semibold))
                                .foregroundStyle(ColorTokens.secondaryText)
                            VStack(spacing: 4) {
                                ForEach(coordinator.inlineHookMutedBundleIDs, id: \.self) { bundleID in
                                    HStack(spacing: 8) {
                                        Text(bundleID)
                                            .font(.system(size: 11 * scale, design: .monospaced))
                                            .foregroundStyle(ColorTokens.primaryText)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        Button("Unmute") {
                                            coordinator.unmuteInlineHook(forBundleID: bundleID)
                                            state.showStatus("Unmuted Inline Hook for \(bundleID)")
                                        }
                                        .buttonStyle(.borderless)
                                        .font(.system(size: 11 * scale, weight: .medium))
                                        .foregroundStyle(ColorTokens.accent)
                                        .accessibilityLabel("Unmute Text-Box Quick Button for \(bundleID)")
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                            }
                        }
                        .padding(12)
                    }
                }
                .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.revolverEnabled)
                .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.inlineTextHookEnabled)
            }
        }
    }
}
