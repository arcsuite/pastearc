import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Shake-to-Morph Radial Wheel settings and Spatial Studio launcher.
struct SettingsShakeWheelSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool
    var onTestRadialWheel: (RadialWheelCategory) -> Void
    var onOpenShakeWheelStudio: (RadialWheelCategory) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var radialKindNamespace

    private var scale: CGFloat { coordinator.userFontScale }

    var body: some View {
        let category = state.selectedRadialCategory
        let activeSlices = coordinator.radialWheelConfig.slices(for: category)
        let subCount = activeSlices.reduce(0) { $0 + coordinator.radialWheelConfig.subSlices(for: $1, in: category).count }
        let categoryLabel = category.displayName

        VStack(alignment: .leading, spacing: 20) {
            SettingsGroupCard(
                title: "Gesture & Trigger",
                footer: "Shake your cursor while dragging any clip — or tap Option (⌥) — to open the radial menu of quick actions, with one-click Undo in the center.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsToggleRow(
                    "Enable Shake-to-Morph Wheel",
                    isOn: $coordinator.radialWheelConfig.isEnabled,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsControlRow("Shake Sensitivity", fontScale: scale) {
                    Picker("Sensitivity", selection: $coordinator.radialWheelConfig.sensitivity) {
                        ForEach(RadialShakeSensitivity.allCases) { sens in
                            Text(sens.displayName).tag(sens)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 190)
                    .accessibilityLabel("Shake Wheel trigger sensitivity")
                }
                .disabled(!coordinator.radialWheelConfig.isEnabled)
                .opacity(coordinator.radialWheelConfig.isEnabled ? 1.0 : 0.55)
            }

            SettingsGroupCard(title: "Spatial Shake Wheel Studio", isSolid: isSolid, fontScale: scale) {
                VStack(alignment: .leading, spacing: 14) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(RadialWheelCategory.allCases) { itemCategory in
                                let isChosen = state.selectedRadialCategory == itemCategory
                                Button {
                                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                        state.selectedRadialCategory = itemCategory
                                    }
                                    HapticDetentEngine.scrubTick()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: itemCategory.symbolName)
                                            .font(.system(size: 11, weight: isChosen ? .semibold : .regular))
                                        Text(itemCategory.displayName)
                                            .font(.system(size: 12 * scale, weight: isChosen ? .semibold : .medium))
                                    }
                                    .padding(.horizontal, 11)
                                    .frame(height: 28)
                                    .background {
                                        if isChosen {
                                            Capsule()
                                                .fill(ColorTokens.accent.opacity(0.18))
                                                .overlay(Capsule().strokeBorder(ColorTokens.accent.opacity(0.45), lineWidth: 0.8))
                                                .matchedGeometryEffect(id: "SettingsRadialKindPill", in: radialKindNamespace)
                                        } else {
                                            Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045))
                                        }
                                    }
                                    .foregroundStyle(isChosen ? ColorTokens.accent : ColorTokens.primaryText)
                                }
                                .buttonStyle(TactilePressButtonStyle())
                                .accessibilityLabel("\(itemCategory.displayName) Shake Wheel category")
                                .accessibilityAddTraits(isChosen ? .isSelected : [])
                            }
                        }
                    }

                    HStack(alignment: .center, spacing: 18) {
                        RadialMiniPreviewView(actions: activeSlices, category: category)
                            .padding(8)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 10) {
                            Text("\(categoryLabel) Wheel · \(activeSlices.count) slices · \(subCount) sub-actions")
                                .font(.system(size: 13.5 * scale, weight: .semibold))
                                .foregroundStyle(ColorTokens.primaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            Text("Customize main actions and sub-actions visually with drag-and-drop and an interactive Live Test Mode.")
                                .font(.system(size: 11.5 * scale))
                                .foregroundStyle(ColorTokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 8) {
                                Button {
                                    onOpenShakeWheelStudio(category)
                                } label: {
                                    Label("Open Studio…", systemImage: "slider.horizontal.3")
                                }
                                .nativeProminentCapsuleButton()
                                .controlSize(.small)
                                .accessibilityLabel("Open Shake Wheel Studio for \(categoryLabel)")

                                Button {
                                    onTestRadialWheel(category)
                                } label: {
                                    Label("Preview", systemImage: "sparkles")
                                }
                                .nativeGlassCapsuleButton()
                                .controlSize(.small)
                                .accessibilityLabel("Preview \(categoryLabel) Shake Wheel")

                                if state.confirmingResetShakeWheel {
                                    Button("Cancel") {
                                        state.confirmingResetShakeWheel = false
                                    }
                                    .nativeGlassCapsuleButton()
                                    .controlSize(.small)

                                    Button("Confirm Reset", role: .destructive) {
                                        state.executeResetShakeWheel(
                                            category: category,
                                            coordinator: coordinator
                                        )
                                    }
                                    .nativeProminentCapsuleButton()
                                    .controlSize(.small)
                                } else {
                                    Button("Reset", role: .destructive) {
                                        state.clearInlineConfirmations()
                                        state.confirmingResetShakeWheel = true
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.system(size: 11.5 * scale, weight: .medium))
                                    .foregroundStyle(ColorTokens.secondaryText)
                                    .accessibilityLabel("Reset \(categoryLabel) Shake Wheel to defaults")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
            }
        }
    }
}
