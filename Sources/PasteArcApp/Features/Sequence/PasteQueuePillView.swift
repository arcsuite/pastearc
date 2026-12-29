import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem

@MainActor
@Observable
final class QueuePillEffectState {
    var isHovered: Bool = false
    var copyShimmerTrigger: Int = 0
}

/// Crystal-clear, zero-collapse floating **Paste Sequence** mini-HUD:
/// - Fixed capsule geometry across Active, Paused, Recording, and Complete states (zero collapse, zero clipping, zero jump)
/// - Clear eyebrow label ("NEXT TO PASTE" / "RECORDING" / "PAUSED") + unmistakable primary "Paste Next" CTA
/// - Single-pass Liquid Glass surface with bottom Liquid Progress bar.
struct PasteQueuePillView: View {
    @Bindable var queue: PasteSequenceController
    let fontScale: CGFloat
    var directAutoPasteReady: Bool = true
    let onPasteNext: () -> Void
    let onPasteAll: () -> Void
    var onOpenDrawer: () -> Void = {}
    let onClear: () -> Void

    @State private var fx = QueuePillEffectState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isCompact: Bool {
        queue.hudDensity == .compact
    }

    private var capsuleWidth: CGFloat {
        isCompact ? 260 : 420
    }

    private var capsuleHeight: CGFloat {
        isCompact ? 44 : 50
    }

    private var accentStatusColor: Color {
        if queue.justCompleted { return Color(nsColor: .systemGreen) }
        if queue.isRecording { return Color(nsColor: .systemRed) }
        if queue.isPaused { return ColorTokens.sensitiveWarning }
        return ColorTokens.accent
    }

    var body: some View {
        let innerBody = ZStack {
            if queue.justCompleted {
                quietDonePill
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                activeSequencePill
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, isCompact ? 10 : 13)
        .frame(width: capsuleWidth, height: capsuleHeight)
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                let progress = CGFloat(min(1.0, max(0.06, queue.progressFraction)))
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [accentStatusColor.opacity(0.72), accentStatusColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(16, geo.size.width * progress))
                        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: queue.progressFraction)
                }
            }
            .frame(height: 2.5)
            .allowsHitTesting(false)
        }

        Group {
            if #available(macOS 26.0, *), !reduceTransparency {
                let scrim = colorScheme == .dark
                    ? Color(nsColor: .windowBackgroundColor).opacity(0.74)
                    : Color.white.opacity(0.82)
                innerBody
                    .clipShape(Capsule())
                    .glassEffect(.regular.tint(scrim), in: Capsule())
            } else {
                innerBody
                    .background(AmbientGlassBackdrop())
                    .clipShape(Capsule())
            }
        }
        .overlay(
            ZStack {
                Capsule()
                    .inset(by: 1.0)
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.32), Color.white.opacity(0.08)]
                                : [Color.white.opacity(0.95), Color.white.opacity(0.42)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
                Capsule()
                    .strokeBorder(
                        queue.justCompleted
                            ? Color(nsColor: .systemGreen).opacity(colorSchemeContrast == .increased ? 0.90 : 0.65)
                            : (queue.isRecording
                                ? Color(nsColor: .systemRed).opacity(colorSchemeContrast == .increased ? 0.90 : 0.65)
                                : (queue.isPaused
                                    ? ColorTokens.sensitiveWarning.opacity(colorSchemeContrast == .increased ? 0.90 : 0.65)
                                    : (colorSchemeContrast == .increased
                                        ? Color.primary.opacity(0.55)
                                        : (colorScheme == .dark ? Color.black.opacity(0.62) : Color.black.opacity(0.22))))),
                        lineWidth: colorSchemeContrast == .increased ? 1.6 : 1.1
                    )
            }
            .allowsHitTesting(false)
        )
        .overlay(GentlemanActionShimmerOverlay(trigger: fx.copyShimmerTrigger, tint: ColorTokens.accent, cornerRadius: 26))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 10, y: 4)
        .opacity((queue.autoDimHUD && !fx.isHovered && !queue.justCompleted) ? 0.90 : 1.0)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: queue.justCompleted)
        .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: fx.isHovered)
        .onHover { hovering in
            fx.isHovered = hovering
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var quietDonePill: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(nsColor: .systemGreen))
            Text("All steps pasted")
                .font(.system(size: 12.5 * fontScale, weight: .semibold))
                .foregroundStyle(ColorTokens.primaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var activeSequencePill: some View {
        HStack(spacing: 9) {
            // Step Counter Badge (click to expand full Sequence Drawer)
            Button(action: onOpenDrawer) {
                HStack(spacing: 4) {
                    if queue.isRecording {
                        LiveBeaconDot(color: .white, size: 5, isPulsing: true)
                    } else {
                        Image(systemName: "list.number")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    Text(queue.removeAfterPaste ? "\(queue.count)" : "\(queue.activeStepNumber)/\(queue.count)")
                        .font(TypographyTokens.metadata(scale: fontScale).weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(accentStatusColor)
                .clipShape(Capsule())
            }
            .buttonStyle(TactilePressButtonStyle())
            .fixedSize()
            .accessibilityLabel("Paste Sequence Drawer")
            .accessibilityValue(queue.removeAfterPaste ? "\(queue.count) steps remaining" : "Step \(queue.activeStepNumber) of \(queue.count)")
            .accessibilityHint("Opens the full Paste Sequence Drawer.")
            .help("Open Paste Sequence Drawer")

            // Crystal-clear 2-line preview: Eyebrow ("NEXT TO PASTE") + upcoming clip text
            if !isCompact {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(eyebrowLabel)
                        .font(.system(size: 9 * fontScale, weight: .bold, design: .rounded))
                        .foregroundStyle(queue.isRecording ? Color(nsColor: .systemRed) : (queue.isPaused ? ColorTokens.sensitiveWarning : ColorTokens.secondaryText))
                        .lineLimit(1)

                    let nextText = queue.nextStep?.displayPreview ?? "Copy items to build sequence…"
                    let isNextRTL = BilingualFontEngine.prefersRightToLeft(nextText)
                    Text(nextText)
                        .id(queue.nextStep?.id)
                        .font(BilingualFontEngine.font(for: nextText, size: 12 * fontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .bilingualTextLayout(isRTL: isNextRTL)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)
                        ))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
                .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: queue.nextStep?.id)
            } else {
                Spacer(minLength: 4)
            }

            // Clean, unambiguous action controls
            HStack(spacing: 5) {
                if !queue.isEmpty {
                    Button {
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            queue.skipNext()
                        }
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055))
                            .clipShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Skip Next Step")
                    .accessibilityHint("Advances the Paste Sequence without pasting the current step.")
                    .help("Skip this step")

                    if queue.isPaused {
                        Button("Resume") {
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                queue.isPaused = false
                            }
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityLabel("Resume Paste Sequence")
                    } else {
                        Button(directAutoPasteReady ? "Paste Next" : "Copy Next") {
                            fx.copyShimmerTrigger += 1
                            onPasteNext()
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityLabel(directAutoPasteReady ? "Paste Next Step" : "Copy Next Step")
                        .accessibilityHint("Triggers the next queued step in the Paste Sequence.")
                        .help(directAutoPasteReady ? "Paste this step now (⌃⇧V)" : "Copy this step to clipboard (⌃⇧V)")
                    }
                }

                Button(action: onClear) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 22, height: 22)
                        .gentlemanHoverIcon(tint: Color(nsColor: .systemRed), diameter: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .accessibilityLabel("Close and Clear Paste Sequence")
                .help("Close & Clear Sequence")
            }
            .fixedSize()
        }
    }

    private var eyebrowLabel: String {
        if queue.isRecording { return L10n.tr("RECORDING · COPY TO ADD") }
        if queue.isPaused { return L10n.tr("SEQUENCE PAUSED") }
        let sep = queue.delimiter == .none ? "" : " · THEN \(queue.delimiter.shortBadge(customString: queue.customDelimiterString).uppercased())"
        return "\(L10n.tr("NEXT TO PASTE"))\(sep)"
    }
}
