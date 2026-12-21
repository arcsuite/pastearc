import SwiftUI
import AppCore
import DesignSystem

/// Compact, zero-shift License & 14-Day Trial card rendered inside `SettingsGeneralSection`.
/// Keeps PasteArc's offline promise intact: zero network calls, local Ed25519 signature verification.
struct SettingsLicenseCard: View {
    @Bindable var state: SettingsViewState
    let isSolid: Bool
    let fontScale: CGFloat

    @State private var licenseManager = LicenseManager.shared
    @State private var licenseKeyDraft: String = ""
    @State private var showKeyInput: Bool = false

    private var statusInfo: (title: String, subtitle: String, badge: String, tint: Color, symbol: String) {
        switch licenseManager.status {
        case .licensed(let payload):
            let ownerLine: String
            if payload.licensee.isEmpty && payload.email.isEmpty {
                ownerLine = "License ID \(payload.keyID) · Offline Ed25519 verified."
            } else {
                ownerLine = "Licensed to \(payload.licensee) (\(payload.email)) · Offline Ed25519 verified."
            }
            return (
                "PasteArc Lifetime Licensed",
                ownerLine,
                "Lifetime",
                Color(nsColor: .systemGreen),
                "checkmark.seal.fill"
            )
        case .trialActive(let daysRemaining, _):
            let dayWord = daysRemaining == 1 ? "day" : "days"
            return (
                "14-Day Free Trial Active",
                "\(daysRemaining) \(dayWord) remaining with all features unlocked. One-time lifetime license ($14.99 launch / $24.99 standard).",
                "\(daysRemaining)d left",
                daysRemaining <= 3 ? ColorTokens.sensitiveWarning : ColorTokens.accent,
                "hourglass"
            )
        case .trialExpired:
            return (
                "Trial Ended — Read-Only Mode",
                "Your history, search, pinning, and export remain fully accessible. Activate a Lifetime license to resume capturing new clips.",
                "Read-Only",
                ColorTokens.sensitiveWarning,
                "lock.circle.fill"
            )
        }
    }

    var body: some View {
        let info = statusInfo
        SettingsGroupCard(
            title: "License & Trial",
            footer: licenseManager.isPublicKeyConfigured
                ? "Verified locally on-device with Ed25519 (CryptoKit). Zero phone-home tracking."
                : "Offline Ed25519 verification is ready. Embed LicensePublicED25519Key in Info.plist before public launch.",
            isSolid: isSolid,
            fontScale: fontScale
        ) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(info.tint.opacity(0.16))
                        .frame(width: 34, height: 34)
                    Image(systemName: info.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(info.tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(info.title)
                            .font(.system(size: 12.5 * fontScale, weight: .semibold))
                            .foregroundStyle(ColorTokens.primaryText)
                        Text(info.badge)
                            .font(.system(size: 10 * fontScale, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(info.tint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(info.tint.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    Text(info.subtitle)
                        .font(.system(size: 11 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if licenseManager.status.isLicensed {
                    Button("Deactivate") {
                        licenseManager.deactivate()
                        state.showStatus("License removed from this Mac.")
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                } else {
                    Button(showKeyInput ? "Hide" : "Activate…") {
                        showKeyInput.toggle()
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)
                }
            }
            .padding(14)

            if showKeyInput && !licenseManager.status.isLicensed {
                SettingsRowDivider()
                HStack(spacing: 8) {
                    TextField("Paste key (PA2.… or PA1.…)", text: $licenseKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5 * fontScale, design: .monospaced))
                    Button("Verify") {
                        switch licenseManager.activate(licenseKey: licenseKeyDraft) {
                        case .success(let payload):
                            licenseKeyDraft = ""
                            showKeyInput = false
                            let label = payload.licensee.isEmpty ? payload.keyID : payload.licensee
                            state.showStatus("Activated Lifetime license (\(label)).")
                        case .failure(let error):
                            state.showStatus(error.localizedDescription)
                        }
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)
                    .disabled(licenseKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .onAppear {
            licenseManager.refresh()
        }
    }
}
