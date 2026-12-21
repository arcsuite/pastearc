import AppKit
import SwiftUI
import DesignSystem
import StorageEngine

/// Accessibility settings: typography scale with live bilingual sample, live macOS accessibility status,
/// and offline diagnostics log access.
struct SettingsAccessibilitySection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var scale: CGFloat { coordinator.userFontScale }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroupCard(
                title: "Typography & Bilingual Script Engine",
                footer: "Latin text uses native Apple SF Pro. Persian, Arabic, and Urdu automatically cascade to Vazirmatn with native RTL alignment.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsControlRow("Interface Text Scale", fontScale: scale) {
                    Picker("Text Scale", selection: $coordinator.userFontScale) {
                        Text("90%").tag(CGFloat(0.9))
                        Text("100%").tag(CGFloat(1.0))
                        Text("115%").tag(CGFloat(1.15))
                        Text("130%").tag(CGFloat(1.3))
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }

                SettingsRowDivider()

                // Live bilingual typography sample (fixed single-line height prevents vertical shift at 130% scale)
                HStack(spacing: 12) {
                    Text("The quick brown fox jumps cleanly.")
                        .font(TypographyTokens.cardBody(scale: scale))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 8)
                    Text("نمونه متن فارسی با خوانایی بالا")
                        .font(TypographyTokens.cardBody(scale: scale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .environment(\.layoutDirection, .rightToLeft)
                }
                .frame(minHeight: 24)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }

            SettingsGroupCard(
                title: "macOS System Accessibility",
                footer: "PasteArc automatically adapts to your macOS System Settings accessibility preferences.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                HStack(spacing: 10) {
                    systemStatusPill(title: "Reduce Motion", active: reduceMotion)
                    systemStatusPill(title: "Reduce Transparency", active: reduceTransparency)
                    systemStatusPill(title: "Increase Contrast", active: colorSchemeContrast == .increased)
                }
                .padding(14)

                SettingsRowDivider()

                SettingsControlRow(
                    "Display Accessibility",
                    subtitle: "Adjust Reduce Motion, Transparency, and Contrast in System Settings.",
                    fontScale: scale
                ) {
                    Button("Open Display Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?Seeing_Display") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
            }

            SettingsGroupCard(
                title: "Offline Diagnostics & Local Signing",
                footer: "Rolling local log (last 200 sanitized events, zero clip content, 100% offline). Run Scripts/setup_local_signing.sh once for a stable local certificate.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsControlRow(
                    "Diagnostic Log",
                    subtitle: "Reveal the local sanitized diagnostic log in Finder.",
                    fontScale: scale
                ) {
                    Button("Reveal in Finder") {
                        Task {
                            await LocalDiagnosticLogger.shared.log("Diagnostics", "User opened diagnostic log from Settings")
                            let url = LocalDiagnosticLogger.shared.logURL
                            await MainActor.run {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
            }
        }
    }

    private func systemStatusPill(title: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? Color(nsColor: .systemGreen) : ColorTokens.secondaryText.opacity(0.55))
            Text(title)
                .font(.system(size: 11 * scale, weight: .medium))
                .foregroundStyle(active ? ColorTokens.primaryText : ColorTokens.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    colorSchemeContrast == .increased
                        ? (colorScheme == .dark ? Color.white.opacity(0.28) : Color.black.opacity(0.24))
                        : Color.clear,
                    lineWidth: 1.0
                )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(active ? "On" : "Off")
    }
}
