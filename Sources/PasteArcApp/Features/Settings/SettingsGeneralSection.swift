import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch

/// General settings: Direct Paste & Accessibility status, paste behavior, startup/visibility,
/// context-aware auto-rules, sensory feedback, screenshots capture, and feature guide.
struct SettingsGeneralSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool
    var onReplayFeatureGuide: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scale: CGFloat { coordinator.userFontScale }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if AccessibilityPermissionHelper.isDirectBuild {
                accessibilityBannerCard
            }

            SettingsGroupCard(title: "Paste Behavior", isSolid: isSolid, fontScale: scale) {
                SettingsToggleRow(
                    "Auto-Paste into Active App",
                    subtitle: "Pressing Return or double-clicking pastes immediately into the previous app.",
                    isOn: $coordinator.autoPasteEnabled,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    "Plain Text by Default",
                    subtitle: "Strip web fonts, backgrounds, and rich formatting automatically.",
                    isOn: $coordinator.defaultPlainTextPaste,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    "Single-Click to Copy or Paste",
                    subtitle: "Act on a clip with one click instead of double-clicking.",
                    isOn: $coordinator.singleClickToCopy,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    "Paste Sequence",
                    subtitle: "Queue multiple clips to paste one by one, reuse Form-Fill templates, and control steps from a compact floating bar.",
                    isOn: $coordinator.pasteSequenceEnabled,
                    fontScale: scale
                )
                if coordinator.pasteSequenceEnabled && !coordinator.pasteQueue.savedPresets.isEmpty {
                    let formCount = coordinator.pasteQueue.savedPresets.filter(\.isFormFillTemplate).count
                    let seqCount = coordinator.pasteQueue.savedPresets.count - formCount
                    let badgeSummary: String = {
                        if formCount > 0 && seqCount > 0 { return "\(formCount) Form-Fill · \(seqCount) Sequence" }
                        if formCount > 0 { return "\(formCount) Form-Fill" }
                        return "\(seqCount) saved"
                    }()
                    SettingsRowDivider()
                    SettingsControlRow(
                        "Saved Form-Fill & Sequence Templates",
                        subtitle: "Available in the Paste Sequence rail and Menu Bar quick-launch.",
                        fontScale: scale
                    ) {
                        Text(badgeSummary)
                            .font(.system(size: 11 * scale, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(ColorTokens.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(ColorTokens.accent.opacity(0.13))
                            .clipShape(Capsule())
                            .accessibilityLabel("\(badgeSummary) templates saved")
                    }
                }
                SettingsRowDivider()
                SettingsToggleRow(
                    "Smart Pinboards",
                    subtitle: "Show automatic collections for Today's Links, Code & Terminal, Images & OCR, and Citations.",
                    isOn: $coordinator.showSmartPinboards,
                    fontScale: scale
                )
            }

            SettingsGroupCard(
                title: "Visibility & Startup",
                footer: (!coordinator.showInDock && !coordinator.showInMenuBar)
                    ? "Running silently. Reopen via global shortcut, Inline Hook, or Spotlight."
                    : "Choose where PasteArc appears in macOS, or hide both to run silently in the background.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsToggleRow("Show in Menu Bar", isOn: $coordinator.showInMenuBar, fontScale: scale)
                SettingsRowDivider()
                SettingsToggleRow("Show in Dock", isOn: $coordinator.showInDock, fontScale: scale)
                SettingsRowDivider()
                SettingsToggleRow(
                    "Launch at Login",
                    isOn: Binding(
                        get: { coordinator.launchAtLogin },
                        set: { newValue in
                            coordinator.setLaunchAtLogin(newValue)
                            if coordinator.launchAtLogin == newValue {
                                state.showStatus(newValue ? "PasteArc will launch at login." : "Launch at login disabled.")
                            } else {
                                state.showStatus("Allow PasteArc in System Settings → Login Items.")
                            }
                        }
                    ),
                    fontScale: scale
                )
            }

            SettingsGroupCard(
                title: "Smart App Rules",
                footer: "Automatically formats copied items for the app you paste into (e.g. safe file paths in Terminal, HEX colors in Figma, clean links in Slack) — 100% offline.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsToggleRow(
                    "Adapt Clips to Destination App",
                    isOn: $coordinator.contextAutoRulesEnabled,
                    fontScale: scale
                )

                if coordinator.contextAutoRulesEnabled {
                    SettingsRowDivider()
                    VStack(spacing: 6) {
                        ForEach($coordinator.contextPasteRules) { $rule in
                            HStack(spacing: 10) {
                                Toggle("", isOn: $rule.isEnabled)
                                    .labelsHidden()
                                    .toggleStyle(.checkbox)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(rule.appDisplayName)
                                        .font(.system(size: 12 * scale, weight: .medium))
                                        .foregroundStyle(ColorTokens.primaryText)
                                    Text("\(rule.targetKind.displayName) → \(rule.action.displayName)")
                                        .font(.system(size: 10.5 * scale))
                                        .foregroundStyle(ColorTokens.secondaryText)
                                }

                                Spacer(minLength: 8)

                                Text(rule.action.shortBadge)
                                    .font(.system(size: 10 * scale, weight: .semibold, design: .rounded))
                                    .foregroundStyle(ColorTokens.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2.5)
                                    .background(ColorTokens.accent.opacity(0.14))
                                    .clipShape(Capsule())
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .padding(12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.contextAutoRulesEnabled)

            SettingsGroupCard(title: "Sensory Feedback & Capture", isSolid: isSolid, fontScale: scale) {
                SettingsControlRow(
                    "Sound Effects Volume",
                    subtitle: coordinator.soundVolumePercent == 0
                        ? "Muted."
                        : "Subtle sound effects for clipboard, Revolver, Shake Wheel, Air Clips, Burn Copy, and Finder Cut.",
                    fontScale: scale
                ) {
                    Picker("", selection: Binding(
                        get: { coordinator.soundVolumePercent },
                        set: { newValue in
                            coordinator.soundVolumePercent = newValue
                            if newValue > 0 {
                                RevolverSoundEngine.shared.playVolumePreview()
                            }
                        }
                    )) {
                        ForEach(AppCoordinator.supportedSoundVolumeLevels, id: \.self) { level in
                            Text("\(level)%").tag(level)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 245)
                    .accessibilityLabel("Sound Effects Volume")
                }
                SettingsRowDivider()
                SettingsControlRow(
                    "Trackpad Haptic Feedback",
                    subtitle: coordinator.hapticFeedbackStrength.subtitle,
                    fontScale: scale
                ) {
                    Picker("", selection: Binding(
                        get: { coordinator.hapticFeedbackStrength },
                        set: { newLevel in
                            coordinator.hapticFeedbackStrength = newLevel
                            HapticDetentEngine.playPreview(for: newLevel)
                        }
                    )) {
                        ForEach(HapticFeedbackStrength.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 196)
                    .accessibilityLabel("Trackpad Haptic Feedback Strength")
                }
                SettingsRowDivider()
                SettingsToggleRow(
                    "Pause Clipboard Capture",
                    subtitle: {
                        if coordinator.isCapturePaused, let until = coordinator.pauseUntilDate {
                            return "Paused until \(until.formatted(date: .omitted, time: .shortened)) — toggle off to resume immediately."
                        }
                        return "Temporarily stop recording new clipboard items."
                    }(),
                    isOn: $coordinator.isCapturePaused,
                    fontScale: scale
                )
            }

            SettingsGroupCard(
                title: "Screenshots & Vision OCR",
                footer: "On-device Apple Vision extracts searchable text from images offline on Apple Silicon. Authorize your Screenshots folder to capture saved screenshots with zero polling CPU.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsToggleRow(
                    "Auto-Index Text in Images (OCR)",
                    subtitle: "Automatically extract searchable text from newly copied images and screenshots offline.",
                    isOn: $coordinator.autoOCREnabled,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsControlRow(
                    "Watched Screenshots Folder",
                    subtitle: coordinator.watchedScreenshotsPath ?? "Not configured",
                    fontScale: scale
                ) {
                    HStack(spacing: 8) {
                        if coordinator.watchedScreenshotsPath != nil {
                            Button("Stop") {
                                coordinator.stopWatchingScreenshots()
                                state.showStatus("Stopped watching screenshots folder.")
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                        }
                        Button(coordinator.watchedScreenshotsPath == nil ? "Choose Folder…" : "Change…") {
                            state.chooseScreenshotsFolder(coordinator: coordinator)
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                    }
                    .fixedSize()
                }
            }

            openSourceCard

            #if DIRECT_DISTRIBUTION
            softwareUpdatesCard
            #endif

            SettingsGroupCard(
                title: "Guide & Walkthrough",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsControlRow(
                    "Feature & Gesture Guide",
                    subtitle: "Replay the interactive tour of Revolver, Shake Wheel, Paste Sequence, and Privacy.",
                    fontScale: scale
                ) {
                    Button("Replay Guide…") {
                        onReplayFeatureGuide()
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
            }

        }
    }

    private var openSourceCard: some View {
        let updater = SparkleUpdaterController.shared
        return SettingsGroupCard(
            title: "Open Source & Community",
            footer: "PasteArc is free and open-source software licensed under GNU GPLv3 — 100% offline with zero telemetry, no accounts, and no subscriptions.",
            isSolid: isSolid,
            fontScale: scale
        ) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(ColorTokens.accent.opacity(0.15))
                        .frame(width: 34, height: 34)
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(ColorTokens.accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("PasteArc · ArcSuite")
                            .font(.system(size: 12.5 * scale, weight: .semibold))
                            .foregroundStyle(ColorTokens.primaryText)
                        Text("GPLv3")
                            .font(.system(size: 9.5 * scale, weight: .bold, design: .rounded))
                            .foregroundStyle(ColorTokens.accent)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 1.5)
                            .background(ColorTokens.accent.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    Text("Built natively in Swift 6 for Apple Silicon · \(updater.githubRepoSlug)")
                        .font(.system(size: 11 * scale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Button("GitHub") {
                        NSWorkspace.shared.open(updater.githubRepositoryURL)
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)

                    Button("Report Issue") {
                        NSWorkspace.shared.open(updater.githubIssuesURL)
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
                .fixedSize()
            }
            .padding(14)
        }
    }

    #if DIRECT_DISTRIBUTION
    private var softwareUpdatesCard: some View {
        let updater = SparkleUpdaterController.shared
        return SettingsGroupCard(
            title: "Software Updates",
            footer: updater.lastStatusMessage ?? (updater.isFeedConfigured
                ? "Signed Direct Edition updates delivered over HTTPS via Sparkle 2."
                : updater.unconfiguredUserMessage),
            isSolid: isSolid,
            fontScale: scale
        ) {
            SettingsControlRow(
                "Current Version",
                subtitle: "PasteArc · v\(updater.currentVersionString)",
                fontScale: scale
            ) {
                HStack(spacing: 6) {
                    if let pending = updater.availableUpdate {
                        Button("Update to v\(pending.version)…") {
                            updater.presentUpdateWindow()
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                    }
                    if updater.isCheckingGitHub {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    }
                    Button("Check for Updates…") {
                        updater.checkForUpdates { message in
                            state.showStatus(message)
                        }
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                    .disabled(updater.isCheckingGitHub || (updater.isFeedConfigured && !updater.canCheckForUpdates))
                }
                .fixedSize()
            }
            SettingsRowDivider()
            SettingsToggleRow(
                "Automatically Check for Updates",
                subtitle: "Quietly checks GitHub Releases once per day (ETag cached, zero telemetry).",
                isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.automaticallyChecksForUpdates = $0 }
                ),
                fontScale: scale
            )
            SettingsRowDivider()
            SettingsControlRow(
                "Homebrew Upgrade",
                subtitle: updater.homebrewUpgradeCommand,
                fontScale: scale
            ) {
                Button("Copy Command") {
                    updater.copyHomebrewUpgradeCommand()
                    state.showStatus("Copied Homebrew upgrade command.")
                }
                .nativeGlassCapsuleButton()
                .controlSize(.small)
            }
        }
    }
    #endif

    private var accessibilityBannerCard: some View {
        let granted = coordinator.isAccessibilityGranted
        let isReset = coordinator.isAccessibilityPermissionReset
        let tint = granted ? Color(nsColor: .systemGreen) : ColorTokens.sensitiveWarning
        return SettingsGroupCard(isSolid: isSolid, fontScale: scale) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tint.opacity(0.16))
                        .frame(width: 34, height: 34)
                    Image(systemName: granted ? "checkmark.seal.fill" : "exclamationmark.shield.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                        .contentTransition(.symbolEffect(.replace))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(granted
                         ? "Direct Auto-Paste, Revolver & Finder Cut Active"
                         : (isReset ? "Accessibility Permission Was Reset" : "Grant Accessibility for Direct Auto-Paste"))
                        .font(.system(size: 12.5 * scale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Text(granted
                        ? "PasteArc can paste directly into apps, show Revolver beside text fields, and enable Finder Cut (⌘X → ⌘V)."
                        : (isReset
                           ? "macOS reset PasteArc's Accessibility permission (common after an update). Open Accessibility Settings, remove PasteArc (−), add it back (+), and relaunch."
                           : "Enable PasteArc in System Settings → Privacy & Security → Accessibility for Auto-Paste, Revolver Text-Box Button, and Finder Cut."))
                        .font(.system(size: 11 * scale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if !granted {
                    HStack(spacing: 6) {
                        Button {
                            coordinator.refreshAccessibilityStatus()
                            state.accessibilityGranted = coordinator.isAccessibilityGranted
                            if coordinator.isAccessibilityGranted {
                                state.showStatus("Accessibility permission verified.")
                            } else if isReset {
                                state.showStatus("Still not trusted — remove PasteArc (−), re-add (+), and relaunch.")
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .accessibilityLabel("Refresh Accessibility Permission Status")
                        .accessibilityHint("Re-checks whether macOS Accessibility permission is now enabled.")
                        .help("Re-check Accessibility permission")

                        Button(isReset ? "Fix…" : "Grant…") {
                            coordinator.requestAccessibilityForAutoPaste()
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                        .accessibilityLabel(isReset ? "Fix Accessibility Permission" : "Grant Accessibility Permission")
                        .accessibilityHint("Opens macOS Accessibility settings for Direct Auto-Paste and Caret Anchoring.")
                    }
                    .fixedSize()
                } else {
                    Button("Refresh") {
                        coordinator.refreshAccessibilityStatus()
                        state.accessibilityGranted = coordinator.isAccessibilityGranted
                        state.showStatus("Accessibility permission verified.")
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                    .accessibilityLabel("Refresh Accessibility Permission Status")
                    .accessibilityHint("Re-verifies that macOS Accessibility permission is active.")
                }
            }
            .padding(14)
        }
    }
}
