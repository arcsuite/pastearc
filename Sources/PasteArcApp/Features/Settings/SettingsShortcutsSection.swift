import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Shortcuts settings: shortcut hint visibility, global hotkey recorders, and scannable in-app cheat sheet.
struct SettingsShortcutsSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool
    var onShortcutsUpdated: () -> [ShortcutAction]

    @Environment(\.colorScheme) private var colorScheme

    private var scale: CGFloat { coordinator.userFontScale }

    private func isActionModuleDisabled(_ action: ShortcutAction) -> Bool {
        switch action {
        case .inlineGhostPaste:
            return !coordinator.revolverEnabled
        case .copyNextQueued, .toggleSequenceRecord, .skipSequenceStep:
            return !coordinator.pasteSequenceEnabled
        case .pinLatestToAir, .toggleAirGhostMode:
            return !coordinator.airClipConfig.isEnabled
        case .burnCopy:
            return !coordinator.burnCopyEnabled
        default:
            return false
        }
    }

    private static let inAppShortcuts: [(key: String, label: String)] = [
        ("↑ ↓ ← →", "Navigate Clips"),
        ("↵", "Paste Clip"),
        ("⇧↵", "Paste Plain Text"),
        ("⌘C", "Copy (Keep Open)"),
        ("⌘⇧C", "Copy Plain Text"),
        ("⌘1–⌘9", "Instant Paste"),
        ("⌥⌘1–9", "Sequence Step"),
        ("⌘F / ⌘K", "Focus Search"),
        ("⌘⇧S", "Paste Sequence"),
        ("⌘T", "Time Machine"),
        ("⌘L", "Pin Window"),
        ("⇧⌘P", "Pin Clip to Air"),
        ("⌘N", "New Snippet"),
        ("Space", "Quick Look"),
        ("⌘I", "Inspect Clip"),
        ("⌘E", "Edit Clip"),
        ("⌘Z", "Multi-Undo"),
        ("Esc", "Close Window")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroupCard(title: "Discoverability", isSolid: isSolid, fontScale: scale) {
                SettingsToggleRow(
                    "Show Keyboard Shortcut Hints",
                    subtitle: "Display keycap badges (⌘1–⌘9, ↵, ⇧↵) across PasteArc. Shortcuts always work even when hidden.",
                    isOn: $coordinator.showShortcutHints,
                    fontScale: scale
                )
            }

            SettingsGroupCard(
                title: "Global Hotkeys",
                footer: "Click any shortcut to record a new key combination (Command, Control, Option, or F1–F19). Press Esc to cancel.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                ForEach(Array(ShortcutAction.allCases.enumerated()), id: \.element.id) { index, action in
                    if index > 0 {
                        SettingsRowDivider()
                    }
                    let isModuleDisabled = isActionModuleDisabled(action)
                    let disabledReason: String? = {
                        guard isModuleDisabled else { return nil }
                        if action == .inlineGhostPaste {
                            return "Disabled in Workflow → Revolver."
                        }
                        if action == .pinLatestToAir || action == .toggleAirGhostMode {
                            return "Disabled in Workflow → Pin to Air."
                        }
                        if action == .burnCopy {
                            return "Disabled in Privacy → Burn Copy."
                        }
                        return "Disabled in General → Paste Behavior."
                    }()
                    SettingsControlRow(
                        action.displayName,
                        subtitle: disabledReason,
                        fontScale: scale
                    ) {
                        HStack(spacing: 8) {
                            if isModuleDisabled {
                                Text("Off")
                                    .font(.system(size: 10 * scale, weight: .semibold, design: .rounded))
                                    .foregroundStyle(ColorTokens.secondaryText)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.06))
                                    .clipShape(Capsule())
                            }
                            let combo = coordinator.shortcutConfig.bindings[action] ?? KeyCombo.defaultCombo(for: action)
                            ShortcutRecorderControl(
                                currentCombo: combo,
                                onRecordingStateChanged: { active in
                                    coordinator.shortcutManager.setSuspended(active)
                                }
                            ) { newCombo in
                                if !newCombo.isValidGlobalHotkey {
                                    state.showStatus("Shortcut must include Command, Control, Option, or be a Function key (F1–F19).")
                                } else if newCombo.isRestrictedOnModernMacOS {
                                    state.showStatus("macOS 15+ blocks Option+Shift-only hotkeys. Include Command or Control.")
                                } else if let systemConflict = SystemShortcutConflictDetector.conflictDescription(for: newCombo) {
                                    state.showStatus("Conflicts with macOS: \(systemConflict).")
                                } else if let conflict = coordinator.shortcutConfig.conflictingAction(for: newCombo, excluding: action) {
                                    state.showStatus("Conflicts with \"\(conflict.displayName)\".")
                                } else {
                                    coordinator.shortcutConfig.bindings[action] = newCombo
                                    let failed = onShortcutsUpdated()
                                    if failed.contains(action) {
                                        state.showStatus("macOS rejected \(newCombo.displayString) — reserved by another app.")
                                    } else {
                                        state.showStatus("Updated \(action.displayName) to \(newCombo.displayString).")
                                    }
                                }
                            }
                            .disabled(isModuleDisabled)
                            .opacity(isModuleDisabled ? 0.5 : 1.0)
                            .accessibilityLabel("\(action.displayName) shortcut, currently \(combo.displayString)")
                        }
                    }
                }

                SettingsRowDivider()
                SettingsControlRow(
                    "Default Keybindings",
                    subtitle: "Restore PasteArc's ergonomic global hotkeys.",
                    fontScale: scale
                ) {
                    HStack(spacing: 6) {
                        if state.confirmingResetShortcuts {
                            Button("Cancel") {
                                state.confirmingResetShortcuts = false
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)

                            Button("Confirm Reset", role: .destructive) {
                                state.executeResetShortcuts(
                                    coordinator: coordinator,
                                    onShortcutsUpdated: onShortcutsUpdated
                                )
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                        } else {
                            Button("Reset Defaults", role: .destructive) {
                                state.clearInlineConfirmations()
                                state.confirmingResetShortcuts = true
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .accessibilityLabel("Reset all global shortcuts to defaults")
                        }
                    }
                    .fixedSize()
                }
            }

            SettingsGroupCard(title: "In-App Keyboard Navigation", isSolid: isSolid, fontScale: scale) {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(minimum: 180), spacing: 10),
                        GridItem(.flexible(minimum: 180), spacing: 10)
                    ],
                    spacing: 8
                ) {
                    ForEach(Self.inAppShortcuts, id: \.key) { entry in
                        HStack(spacing: 8) {
                            Text(entry.label)
                                .font(.system(size: 11.5 * scale))
                                .foregroundStyle(ColorTokens.primaryText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            KeycapBadge(entry.key, fontScale: scale)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(12)
            }
        }
        .onDisappear {
            coordinator.shortcutManager.setSuspended(false)
        }
    }
}
