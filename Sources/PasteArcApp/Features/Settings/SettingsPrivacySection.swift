import AppKit
import SwiftUI
import DesignSystem
import PrivacyShield
import PlatformServices

/// Privacy Shield settings: screen sharing protection, secret auto-detection & expiry,
/// biometric lock, Spotlight indexing, and ignored apps with native app icons.
struct SettingsPrivacySection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var scale: CGFloat { coordinator.userFontScale }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroupCard(title: "Screen Sharing & Secrets", isSolid: isSolid, fontScale: scale) {
                SettingsToggleRow(
                    "Hide During Screen Sharing & Recording",
                    subtitle: "Keeps PasteArc invisible in Zoom, Meet, Screen Recording, and screenshots.",
                    isOn: $coordinator.hideInScreenSharing,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    "Auto-Detect API Keys, JWTs, OTPs & Cards",
                    subtitle: "Automatically flags sensitive secrets and keeps them in a RAM-only vault (never saved to disk).",
                    isOn: $coordinator.autoDetectSecretsEnabled,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsControlRow("Auto-Expire Detected Secrets", fontScale: scale) {
                    Picker("Auto-Expire", selection: $coordinator.secretAutoExpireSeconds) {
                        Text("15 Seconds").tag(15.0)
                        Text("45 Seconds (Default)").tag(45.0)
                        Text("90 Seconds").tag(90.0)
                        Text("Until Sleep / Quit").tag(0.0)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 180)
                }
                .disabled(!coordinator.autoDetectSecretsEnabled)
                .opacity(coordinator.autoDetectSecretsEnabled ? 1.0 : 0.55)
                SettingsRowDivider()
                SettingsToggleRow(
                    "Require \(BiometricAuthManager.biometryLabel) for Protected Secrets",
                    subtitle: BiometricAuthManager.isDeviceOwnerAuthAvailable
                        ? "Prompts native macOS authentication before copying or pasting vault-protected items."
                        : "Configure Touch ID or a login password in System Settings to enable.",
                    isOn: $coordinator.requireTouchIDForSecrets,
                    fontScale: scale,
                    isDisabled: !BiometricAuthManager.isDeviceOwnerAuthAvailable && !coordinator.requireTouchIDForSecrets
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    "Index Non-Sensitive Clips in Spotlight",
                    subtitle: "Find pinned and recent clips via ⌘Space. Secrets and trashed items are never indexed.",
                    isOn: $coordinator.spotlightIndexingEnabled,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsControlRow(
                    "System Clipboard",
                    subtitle: "Immediately wipe the current macOS pasteboard.",
                    fontScale: scale
                ) {
                    Button("Clear Now") {
                        coordinator.clearSystemClipboard()
                        state.showStatus("Cleared macOS system clipboard.")
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
            }

            SettingsGroupCard(
                title: "Burn Copy (One-Time Paste)",
                footer: "Copies selected content without saving to history, Spotlight, or Universal Clipboard, and wipes the clipboard right after one paste.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsToggleRow(
                    "Enable Burn Copy",
                    subtitle: "Use \(coordinator.shortcutConfig.bindings[.burnCopy]?.displayString ?? "⌃⌥⌘C") to copy sensitive text for a single zero-trace paste.",
                    isOn: $coordinator.burnCopyEnabled,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsControlRow(
                    "Auto-Clear Safety Timer",
                    subtitle: "Automatically wipes the clipboard if you don't paste within this time.",
                    fontScale: scale
                ) {
                    Picker("Auto-Burn Timeout", selection: $coordinator.burnCopyTimeoutSeconds) {
                        Text("30 Seconds").tag(30)
                        Text("45 Seconds (Default)").tag(45)
                        Text("60 Seconds").tag(60)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 180)
                }
                .disabled(!coordinator.burnCopyEnabled)
                .opacity(coordinator.burnCopyEnabled ? 1.0 : 0.55)
            }

            SettingsGroupCard(
                title: "App Compatibility & Continuity",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsToggleRow(
                    "Safe Mode for Adobe Creative Cloud & Excel",
                    subtitle: "Prevents lag and keeps Paste-in-Place and Paste Special working in Adobe apps and Excel by skipping heavy clipboard conversions.",
                    isOn: $coordinator.safeModeForCreativeApps,
                    fontScale: scale
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    "Ignore Universal Clipboard (iPhone / iPad)",
                    subtitle: "Skips clipboard items synced from nearby Apple devices via Handoff & Continuity.",
                    isOn: $coordinator.ignoreUniversalClipboard,
                    fontScale: scale
                )
            }

            SettingsGroupCard(
                title: "Ignored Apps (\(coordinator.excludedBundleIDs.count))",
                footer: "Clips copied from these applications are strictly ignored and never stored.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                VStack(spacing: 6) {
                    ForEach(coordinator.excludedBundleIDs, id: \.self) { bundleID in
                        ignoredAppRow(bundleID: bundleID)
                    }

                    HStack(spacing: 8) {
                        Button {
                            state.chooseAppToExclude(coordinator: coordinator)
                        } label: {
                            Label("Add Application…", systemImage: "plus")
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)

                        if state.confirmingResetIgnoredApps {
                            Button("Cancel") {
                                state.confirmingResetIgnoredApps = false
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)

                            Button("Confirm Reset", role: .destructive) {
                                state.executeResetIgnoredApps(coordinator: coordinator)
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                        } else {
                            Button("Reset Defaults", role: .destructive) {
                                state.clearInlineConfirmations()
                                state.confirmingResetIgnoredApps = true
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                        }

                        Spacer()
                    }
                    .padding(.top, 6)
                }
                .padding(12)
            }

            SettingsGroupCard(
                title: "Privacy Commitment",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsControlRow(
                    "Offline Privacy Policy",
                    subtitle: "100% local-first, zero telemetry, zero cloud sync, and RAM-only secrets.",
                    fontScale: scale
                ) {
                    Button("Read Policy…") {
                        state.showPrivacyPolicySheet = true
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { state.showPrivacyPolicySheet },
                set: { state.showPrivacyPolicySheet = $0 }
            )
        ) {
            PrivacyPolicySheetView(
                fontScale: scale,
                isSolid: isSolid,
                showScrollbars: coordinator.showScrollbars,
                onClose: { state.showPrivacyPolicySheet = false }
            )
        }
    }

    private func ignoredAppRow(bundleID: String) -> some View {
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let appName = appURL.map { $0.deletingPathExtension().lastPathComponent }
        let appIcon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }

        return HStack(spacing: 10) {
            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 22, height: 22)
                    Image(systemName: "app.dashed")
                        .font(.system(size: 11))
                        .foregroundStyle(ColorTokens.secondaryText)
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                if let appName {
                    Text(appName)
                        .font(.system(size: 12 * scale, weight: .medium))
                        .foregroundStyle(ColorTokens.primaryText)
                }
                Text(bundleID)
                    .font(.system(size: (appName != nil ? 10 : 11.5) * scale, design: .monospaced))
                    .foregroundStyle(appName != nil ? ColorTokens.secondaryText : ColorTokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Button {
                coordinator.removeExcludedApp(bundleID: bundleID)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color(nsColor: .systemRed).opacity(0.82))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove from ignore list")
            .help("Remove from ignore list")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Native offline Privacy Policy reader sheet presented from Settings → Privacy.
private struct PrivacyPolicySheetView: View {
    let fontScale: CGFloat
    let isSolid: Bool
    let showScrollbars: Bool
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var useSolidSurface: Bool {
        isSolid || reduceTransparency
    }

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var cardFill: Color {
        if useSolidSurface {
            return colorScheme == .dark
                ? Color(nsColor: .controlBackgroundColor).opacity(0.85)
                : Color(nsColor: .controlBackgroundColor)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.06)
            : Color.white.opacity(0.68)
    }

    private var cardStroke: Color {
        if isHighContrast {
            return (colorScheme == .dark ? Color.white : Color.black).opacity(colorScheme == .dark ? 0.34 : 0.30)
        }
        if useSolidSurface {
            return colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.09)
        }
        return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.085)
    }

    @ViewBuilder
    private var sheetBackdrop: some View {
        if useSolidSurface {
            Color(nsColor: .windowBackgroundColor)
        } else {
            ZStack {
                SurfaceMaterialView(material: colorScheme == .dark ? .hudWindow : .underWindowBackground)
                (colorScheme == .dark ? Color.black.opacity(0.28) : Color.white.opacity(0.36))
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color.white.opacity(0.05), Color.clear, Color.black.opacity(0.16)]
                        : [Color.white.opacity(0.26), Color.clear, Color.black.opacity(0.025)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    private static let sections: [(symbol: String, tint: Color, title: String, body: String)] = [
        (
            "lock.shield.fill",
            Color(nsColor: .systemGreen),
            "1. Core Privacy Commitment",
            "PasteArc is engineered from the ground up to keep your clipboard history strictly on your Mac. PasteArc does not collect, transmit, sell, or share your clipboard contents, personal data, usage analytics, or device identifiers with the developer or any third party."
        ),
        (
            "internaldrive.fill",
            Color(nsColor: .systemBlue),
            "2. Local-Only Storage",
            "Your clipboard history stays inside your local macOS user account in SQLite (WAL mode) under Application Support. Backup passphrases are stored in macOS Keychain, and preferences live in local UserDefaults. You can inspect, export, clear, or permanently delete your data at any time."
        ),
        (
            "key.viewfinder",
            Color(nsColor: .systemOrange),
            "3. RAM-Only Secrets & PrivacyShield",
            "PasteArc respects macOS concealed and transient pasteboard markers (such as password managers) and skips all Ignored Apps. Detected secrets (API keys, JWTs, OTPs, payment cards) stay strictly in volatile RAM—never written to SQLite, Spotlight, or Paste Sequence—and auto-expire after 45 seconds (configurable) or immediately when your Mac sleeps or locks."
        ),
        (
            "cpu",
            Color(nsColor: .systemPurple),
            "4. On-Device Processing & Network Transparency",
            "Apple Vision OCR, Color DNA extraction, bilingual RTL/LTR analysis, Shake-to-Morph transforms, and citation parsing run 100% on-device. PasteArc links zero analytics, crash-tracking, or advertising SDKs. The only network request PasteArc makes is an optional daily ETag-cached check against the GitHub Releases API for new open-source versions (zero personal data or device identifiers; disable anytime in Settings → General → Software Updates)."
        ),
        (
            "slider.horizontal.3",
            Color(nsColor: .systemTeal),
            "5. Optional Local Features (Off by Default)",
            "Spotlight Indexing (which strictly excludes secrets and Trash) and Screenshot Watcher are disabled by default and only operate locally if you enable them."
        ),
        (
            "doc.text.magnifyingglass",
            Color(nsColor: .systemIndigo),
            "6. Zero-PII Offline Diagnostics",
            "If you manually export a diagnostic report, PasteArc generates a local human-readable file architecturally stripped of all clipboard content and personal identifiers. Sharing it is entirely manual and opt-in."
        ),
        (
            "accessibility",
            Color(nsColor: .systemPink),
            "7. macOS System Permissions",
            "Accessibility is used solely to anchor Revolver/Inline Hook near your text caret and dispatch paste keystrokes when you trigger a paste. Biometrics (Touch ID) uses Apple's LocalAuthentication locally to unlock protected secrets when enabled."
        )
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(nsColor: .systemGreen).opacity(colorScheme == .dark ? 0.22 : 0.14))
                        .frame(width: 34, height: 34)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color(nsColor: .systemGreen).opacity(0.32), lineWidth: 0.75)
                        )
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .systemGreen))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("PasteArc Privacy Policy")
                        .font(.system(size: 15 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Text("Local-First  ·  Zero Telemetry  ·  Open Source (GPLv3)")
                        .font(.system(size: 11 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                }

                Spacer()

                Button("Done", action: onClose)
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Rectangle()
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08))
                .frame(height: 0.75)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Self.sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 7) {
                                Image(systemName: section.symbol)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(section.tint)
                                    .frame(width: 16)
                                Text(section.title)
                                    .font(.system(size: 12.5 * fontScale, weight: .semibold))
                                    .foregroundStyle(ColorTokens.primaryText)
                            }
                            Text(section.body)
                                .font(.system(size: 11.5 * fontScale))
                                .foregroundStyle(ColorTokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 23)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(cardFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(cardStroke, lineWidth: isHighContrast ? 1.15 : 0.75)
                        )
                    }
                }
                .padding(20)
                .background(ScrollViewPanBridge(axis: .vertical, showScrollbar: showScrollbars))
            }
        }
        .frame(width: 540, height: 500)
        .background(sheetBackdrop)
    }
}

