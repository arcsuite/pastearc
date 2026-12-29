import AppKit
import SwiftUI
import AppCore
import DesignSystem

/// Compact, zero-shift License & 14-Day Trial card rendered inside `SettingsGeneralSection`.
/// Keeps PasteArc's offline promise intact: zero network calls, local Ed25519 signature verification,
/// and a restrained "Cryptographic Seal" activation moment (haptic detent, single-pass hairline ring,
/// subtle specular sheen, and engraved ownership metadata).
struct SettingsLicenseCard: View {
    @Bindable var state: SettingsViewState
    let isSolid: Bool
    let fontScale: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var licenseManager = LicenseManager.shared
    @State private var licenseKeyDraft: String = ""
    @State private var showKeyInput: Bool = false
    @State private var clipboardCandidateKey: String? = nil
    @State private var showRemoveConfirmation: Bool = false

    // Single-pass activation ceremony states (zero loops, zero clutter)
    @State private var sealPulseActive: Bool = false
    @State private var ringProgress: CGFloat = 0
    @State private var sheenProgress: CGFloat = -0.6
    @State private var showCeremonyReceipt: Bool = false
    @State private var sealScale: CGFloat = 1.0

    private static let issuedDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    private var statusInfo: (title: String, subtitle: String, badge: String, tint: Color, symbol: String) {
        switch licenseManager.status {
        case .licensed(let payload):
            let ownerLine: String
            if payload.licensee.isEmpty && payload.email.isEmpty {
                ownerLine = "Owned forever on this Mac · Offline Ed25519 verified."
            } else {
                ownerLine = "Licensed to \(payload.licensee) (\(payload.email)) · Offline Ed25519 verified."
            }
            return (
                "PasteArc Lifetime",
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
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ZStack {
                        // Razor-thin single-pass verification wave (no loops)
                        if sealPulseActive && !reduceMotion {
                            Circle()
                                .stroke(
                                    info.tint.opacity(Double(max(0, 1 - ringProgress)) * 0.65),
                                    lineWidth: 1.25
                                )
                                .frame(width: 34 + ringProgress * 44, height: 34 + ringProgress * 44)
                        }

                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(info.tint.opacity(licenseManager.status.isLicensed ? 0.18 : 0.15))
                            .frame(width: 34, height: 34)
                            .overlay {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(info.tint.opacity(licenseManager.status.isLicensed ? 0.30 : 0), lineWidth: 0.75)
                            }

                        Image(systemName: info.symbol)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(info.tint)
                            .scaleEffect(sealScale)
                    }
                    .frame(width: 34, height: 34)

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

                    if case .licensed(let payload) = licenseManager.status {
                        Menu {
                            Button {
                                PasteboardCoordinator.shared.writeData(
                                    Data(payload.keyID.utf8),
                                    forType: .string
                                )
                                state.showStatus("Copied License ID \(payload.keyID).")
                            } label: {
                                Label("Copy License ID (\(payload.keyID))", systemImage: "doc.on.doc")
                            }
                            Divider()
                            Button(role: .destructive) {
                                showRemoveConfirmation = true
                            } label: {
                                Label("Remove License from This Mac…", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(ColorTokens.secondaryText)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .labelStyle(.titleAndIcon)
                        .fixedSize()
                        .help("License options")
                    } else {
                        Button(showKeyInput ? "Hide" : "Activate…") {
                            withAnimation(.easeOut(duration: 0.18)) {
                                showKeyInput.toggle()
                                if showKeyInput {
                                    detectClipboardKey()
                                }
                            }
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                    }
                }
                .padding(14)

                // Engraved Ownership Strip when licensed
                if case .licensed(let payload) = licenseManager.status {
                    SettingsRowDivider()
                    engravedOwnershipStrip(payload: payload, tint: info.tint)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if showKeyInput && !licenseManager.status.isLicensed {
                    SettingsRowDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("Paste key (PA2.… or PA1.…)", text: $licenseKeyDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5 * fontScale, design: .monospaced))
                                .onSubmit {
                                    performActivation()
                                }

                            Button("Verify") {
                                performActivation()
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                            .disabled(licenseKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if let candidate = clipboardCandidateKey, licenseKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.system(size: 10.5 * fontScale))
                                    .foregroundStyle(ColorTokens.accent)
                                Text("Detected a PasteArc key in your clipboard.")
                                    .font(.system(size: 10.5 * fontScale))
                                    .foregroundStyle(ColorTokens.secondaryText)
                                Button("Use Key") {
                                    licenseKeyDraft = candidate
                                    performActivation()
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 10.5 * fontScale, weight: .semibold))
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .transition(.opacity)
                }
            }
            .overlay {
                // Single-pass specular sheen across the card surface on activation
                if sealPulseActive && !reduceMotion {
                    GeometryReader { proxy in
                        let w = proxy.size.width
                        LinearGradient(
                            colors: [
                                .clear,
                                Color.white.opacity(colorScheme == .dark ? 0.14 : 0.34),
                                .clear
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: w * 0.42)
                        .rotationEffect(.degrees(14))
                        .offset(x: sheenProgress * w)
                        .allowsHitTesting(false)
                    }
                    .clipped()
                    .allowsHitTesting(false)
                }
            }
        }
        .alert("Remove License from This Mac?", isPresented: $showRemoveConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Remove License", role: .destructive) {
                withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.32, dampingFraction: 0.86)) {
                    showCeremonyReceipt = false
                    sealPulseActive = false
                    licenseManager.deactivate()
                }
                state.showStatus("License removed from this Mac.")
            }
        } message: {
            Text("Useful before selling or handing off this Mac. Your clipboard history stays safe, and you can re-activate anytime with the same key.")
        }
        .onAppear {
            licenseManager.refresh()
        }
        .onChange(of: licenseManager.activationCeremonyToken) { _, newValue in
            guard newValue > 0 else { return }
            licenseKeyDraft = ""
            clipboardCandidateKey = nil
            showKeyInput = false
            triggerActivationCeremony()
        }
    }

    @ViewBuilder
    private func engravedOwnershipStrip(payload: LicensePayload, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                ownershipMetaCell(label: "KEY ID", value: payload.keyID)
                ownershipMetaCell(label: "ISSUED", value: Self.issuedDateFormatter.string(from: payload.issuedAt))
                ownershipMetaCell(label: "VERIFICATION", value: "Ed25519 · Local")
                Spacer(minLength: 4)
            }

            if showCeremonyReceipt {
                Text("Built to stay on your Mac forever. Thank you for backing independent software.")
                    .font(.system(size: 10.5 * fontScale, weight: .medium))
                    .foregroundStyle(tint.opacity(0.92))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            LinearGradient(
                colors: [
                    tint.opacity(colorScheme == .dark ? 0.065 : 0.045),
                    Color.clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
    }

    private func ownershipMetaCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 8.5 * fontScale, weight: .semibold, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(ColorTokens.secondaryText.opacity(0.75))
            Text(value)
                .font(.system(size: 10.5 * fontScale, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(ColorTokens.primaryText.opacity(0.90))
        }
    }

    private func detectClipboardKey() {
        guard let raw = PasteboardCoordinator.shared.readCurrentString()?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              (raw.hasPrefix("PA2.") || raw.hasPrefix("PA1.")),
              raw.count >= 40,
              raw.count <= 400 else {
            clipboardCandidateKey = nil
            return
        }
        clipboardCandidateKey = raw
    }

    private func performActivation() {
        let candidate = licenseKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }

        switch licenseManager.activate(licenseKey: candidate) {
        case .success(let payload):
            let label = payload.licensee.isEmpty ? payload.keyID : payload.licensee
            state.showStatus("Lifetime seal verified (\(label)).")
        case .failure(let error):
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            state.showStatus(error.localizedDescription)
        }
    }

    private func triggerActivationCeremony() {
        // Tactile mechanical detent on Force Touch trackpads
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)

        if reduceMotion {
            withAnimation(.easeOut(duration: 0.25)) {
                showCeremonyReceipt = true
            }
            return
        }

        ringProgress = 0
        sheenProgress = -0.55
        sealScale = 0.72
        sealPulseActive = true

        withAnimation(.spring(response: 0.44, dampingFraction: 0.68)) {
            sealScale = 1.0
            showCeremonyReceipt = true
        }
        withAnimation(.easeOut(duration: 0.78)) {
            ringProgress = 1.0
        }
        withAnimation(.easeInOut(duration: 0.88).delay(0.08)) {
            sheenProgress = 1.45
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) {
            sealPulseActive = false
        }
    }
}
