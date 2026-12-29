import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PlatformServices

/// Dedicated Finder Cut (`⌘X` → `⌘V` Move) Settings section:
/// brings zero-friction Windows-style file cutting to macOS Finder using Finder's native Move engine,
/// with customizable 6-anchor HUD placement, 3 capsule sizes, and sticky mini-pill mode.
struct SettingsFinderCutSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scale: CGFloat { coordinator.userFontScale }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if AccessibilityPermissionHelper.isDirectBuild && !coordinator.isAccessibilityGranted {
                SettingsGroupCard(
                    title: "Accessibility Permission Required",
                    footer: "macOS requires Accessibility access so PasteArc can translate ⌘X and ⌘V exclusively inside Finder.",
                    isSolid: isSolid,
                    fontScale: scale
                ) {
                    SettingsControlRow(
                        "Grant Accessibility Access",
                        subtitle: "Same permission used by Direct Auto-Paste and Revolver's Text-Box Quick Button.",
                        fontScale: scale
                    ) {
                        HStack(spacing: 6) {
                            Button {
                                coordinator.refreshAccessibilityStatus()
                                state.accessibilityGranted = coordinator.isAccessibilityGranted
                                if coordinator.isAccessibilityGranted {
                                    state.showStatus("Accessibility permission verified.")
                                }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .help("Re-check Accessibility permission")

                            Button("Grant…") {
                                coordinator.requestAccessibilityForAutoPaste()
                                state.showStatus("Enable PasteArc in Privacy & Security → Accessibility.")
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                        }
                        .fixedSize()
                    }
                }
            }

            SettingsGroupCard(
                title: "Windows-Style Cut & Move in Finder",
                footer: "Active strictly inside Finder when files are selected (0% CPU elsewhere). Renaming files and Finder Search fields are automatically bypassed so text editing works normally.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsToggleRow(
                    "Enable Finder Cut (⌘X → ⌘V)",
                    subtitle: "Cut files in Finder with ⌘X and move them natively with ⌘V — full Finder Undo (⌘Z) and conflict dialogs preserved.",
                    isOn: $coordinator.finderCutEnabled,
                    fontScale: scale
                )

                if coordinator.finderCutEnabled {
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Show Cut Status Capsule",
                        subtitle: "Display a whisper-quiet Liquid Glass capsule confirming cut items and move status.",
                        isOn: $coordinator.finderCutShowHUD,
                        fontScale: scale
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))

                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Tactile Haptic Feedback",
                        subtitle: "Subtle Force Touch tick when cutting files and confirming native move.",
                        isOn: $coordinator.finderCutHapticFeedback,
                        fontScale: scale
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))

                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Cancel Cut with Escape (Esc)",
                        subtitle: "Pressing Esc in Finder clears the pending Cut state immediately, just like Windows Explorer.",
                        isOn: $coordinator.finderCutCancelOnEscape,
                        fontScale: scale
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))

                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Skip Cut-Only Files in History",
                        subtitle: "Avoid logging temporary cut-and-move file paths in clipboard history before they relocate.",
                        isOn: $coordinator.finderCutSkipHistory,
                        fontScale: scale
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.finderCutEnabled)

            if coordinator.finderCutEnabled && coordinator.finderCutShowHUD {
                SettingsGroupCard(
                    title: "Status Capsule Position & Size",
                    footer: "Click any corner or edge to reposition the capsule and see a live preview on screen. Pending cuts automatically expire after 10 minutes or on Mac sleep.",
                    isSolid: isSolid,
                    fontScale: scale
                ) {
                    SettingsToggleRow(
                        "Keep Mini-Pill Until Moved",
                        subtitle: "Shrinks into a tiny unobtrusive indicator while Finder is active so you always know Cut mode is armed.",
                        isOn: $coordinator.finderCutStickyMiniPill,
                        fontScale: scale
                    )

                    SettingsRowDivider()

                    SettingsControlRow(
                        "Capsule Size",
                        subtitle: "Choose Micro for a single-line pill, Compact for a tighter badge, or Standard.",
                        fontScale: scale
                    ) {
                        Picker("", selection: $coordinator.finderCutHUDSize) {
                            ForEach(FinderCutHUDSize.allCases, id: \.self) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    SettingsRowDivider()

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text("Screen Position")
                                    .font(.system(size: 12.5 * scale, weight: .medium))
                                    .foregroundStyle(ColorTokens.primaryText)
                                Text("Current: \(coordinator.finderCutHUDPosition.displayName)")
                                    .font(.system(size: 11 * scale))
                                    .foregroundStyle(ColorTokens.secondaryText)
                            }
                            Spacer()
                            Button("Preview") {
                                coordinator.onPreviewFinderCutHUDRequested?()
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                        }

                        screenPositionGrid
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            SettingsGroupCard(
                title: "How It Works",
                footer: "Files are never modified or deleted when you press ⌘X. On ⌘V, PasteArc invokes Finder's native Move Item Here (⌥⌘V), keeping iCloud Drive, external drives, and native ⌘Z Undo 100% intact.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                workflowStepRow(key: "⌘X", title: "Cut Selected Files", detail: "Marks selected files to move without modifying or deleting anything on disk.")
                SettingsRowDivider()
                workflowStepRow(key: "⌘V", title: "Move Here Natively", detail: "Translates cleanly to Finder's native Move (⌥⌘V) — press ⌘Z in Finder anytime to Undo.")
                SettingsRowDivider()
                workflowStepRow(key: "Esc", title: "Cancel Anytime", detail: "Press Esc, copy anything else (⌘C), or cancel from the Menu Bar to disarm instantly.")
            }
        }
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.finderCutShowHUD)
    }

    private var screenPositionGrid: some View {
        let topRow: [FinderCutHUDPosition] = [.topLeft, .topCenter, .topRight]
        let bottomRow: [FinderCutHUDPosition] = [.bottomLeft, .bottomCenter, .bottomRight]

        return VStack(spacing: 16) {
            HStack(spacing: 10) {
                ForEach(topRow, id: \.self) { pos in
                    positionAnchorChip(pos)
                }
            }
            HStack(spacing: 10) {
                ForEach(bottomRow, id: \.self) { pos in
                    positionAnchorChip(pos)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09), lineWidth: 0.8)
        )
    }

    private func positionAnchorChip(_ position: FinderCutHUDPosition) -> some View {
        let isSelected = coordinator.finderCutHUDPosition == position
        let accent = Color(nsColor: .systemOrange)
        return Button {
            coordinator.finderCutHUDPosition = position
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(isSelected ? accent : ColorTokens.secondaryText.opacity(0.35))
                    .frame(width: 6, height: 6)
                Text(position.displayName)
                    .font(.system(size: 11 * scale, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? accent : ColorTokens.primaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .padding(.horizontal, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected
                          ? accent.opacity(colorScheme == .dark ? 0.22 : 0.14)
                          : Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isSelected ? accent.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.0 : 0.7)
            )
        }
        .buttonStyle(.plain)
    }

    private func workflowStepRow(key: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Text(key)
                .font(.system(size: 11.5 * scale, weight: .bold, design: .rounded))
                .foregroundStyle(Color(nsColor: .systemOrange))
                .frame(width: 44, height: 24)
                .background(Color(nsColor: .systemOrange).opacity(colorScheme == .dark ? 0.20 : 0.13))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .systemOrange).opacity(0.35), lineWidth: 0.75)
                )

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12.5 * scale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                Text(detail)
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(ColorTokens.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
