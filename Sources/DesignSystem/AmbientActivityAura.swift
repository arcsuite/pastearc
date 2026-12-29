import SwiftUI
import Observation

/// Activity-synchronized ambient state driving PasteArc's living Liquid Glass aura.
public enum AmbientActivityMode: Equatable, Sendable {
    case idle
    case selectionHint(red: Double, green: Double, blue: Double)
    case searching
    case paused
    case scrubbingTimeline
    case ocrScanning
    case capturePulse(red: Double, green: Double, blue: Double)
    case pasteSuccess

    public var tintColor: Color {
        switch self {
        case .idle:
            return Color.clear
        case .selectionHint(let r, let g, let b):
            return Color(red: r, green: g, blue: b)
        case .searching:
            return ColorTokens.accent
        case .paused:
            return ColorTokens.sensitiveWarning
        case .scrubbingTimeline:
            return Color(nsColor: .systemIndigo)
        case .ocrScanning:
            return Color(nsColor: .systemPurple)
        case .capturePulse(let r, let g, let b):
            return Color(red: r, green: g, blue: b)
        case .pasteSuccess:
            return Color(nsColor: .systemGreen)
        }
    }

    public var isBreathing: Bool {
        switch self {
        case .paused, .ocrScanning, .scrubbingTimeline:
            return true
        case .idle, .selectionHint, .searching, .capturePulse, .pasteSuccess:
            return false
        }
    }
}

@MainActor
@Observable
final class AmbientRimLocalState {
    var pulseOpacity: Double = 0
    var breathePhase: Bool = false
}

/// Subtle, Apple-grade 120Hz activity-synchronized top rim glow & glass sheen.
/// Runs with 0% CPU when idle and automatically respects Reduce Motion.
public struct AmbientActivityRimOverlay: View {
    public let mode: AmbientActivityMode
    public let cornerRadius: CGFloat
    public let pulseTrigger: Int
    public let isWindowVisible: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var localState = AmbientRimLocalState()

    public init(
        mode: AmbientActivityMode,
        cornerRadius: CGFloat = 20,
        pulseTrigger: Int = 0,
        isWindowVisible: Bool = true
    ) {
        self.mode = mode
        self.cornerRadius = cornerRadius
        self.pulseTrigger = pulseTrigger
        self.isWindowVisible = isWindowVisible
    }

    public var body: some View {
        ZStack {
            if mode != .idle {
                let baseOpacity: Double = switch mode {
                case .idle: 0
                case .selectionHint: colorScheme == .dark ? 0.22 : 0.16
                case .searching: colorScheme == .dark ? 0.42 : 0.34
                case .paused: localState.breathePhase ? 0.56 : 0.24
                case .scrubbingTimeline: localState.breathePhase ? 0.54 : 0.26
                case .ocrScanning: localState.breathePhase ? 0.52 : 0.24
                case .capturePulse: localState.pulseOpacity
                case .pasteSuccess: localState.pulseOpacity
                }

                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: mode.tintColor.opacity(baseOpacity), location: 0.0),
                                .init(color: mode.tintColor.opacity(baseOpacity * 0.45), location: 0.30),
                                .init(color: Color.clear, location: 0.72)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.5
                    )
                    .allowsHitTesting(false)

                LinearGradient(
                    colors: [
                        mode.tintColor.opacity(baseOpacity * (colorScheme == .dark ? 0.14 : 0.09)),
                        Color.clear
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.26), value: mode)
        .onAppear {
            updateBreathing()
        }
        .onChange(of: mode) { _, _ in
            updateBreathing()
        }
        .onChange(of: isWindowVisible) { _, _ in
            updateBreathing()
        }
        .onChange(of: controlActiveState) { _, _ in
            updateBreathing()
        }
        .onChange(of: pulseTrigger) { _, _ in
            triggerPulse()
        }
    }

    private func updateBreathing() {
        guard !reduceMotion, isWindowVisible, controlActiveState != .inactive, mode.isBreathing else {
            withAnimation(.linear(duration: 0.01)) {
                localState.breathePhase = true
            }
            return
        }
        localState.breathePhase = false
        withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
            localState.breathePhase = true
        }
    }

    private func triggerPulse() {
        guard !reduceMotion else {
            localState.pulseOpacity = 0.45
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                localState.pulseOpacity = 0
            }
            return
        }
        localState.pulseOpacity = 0.80
        withAnimation(.easeOut(duration: 0.85)) {
            localState.pulseOpacity = 0.0
        }
    }
}

/// Delicate 120Hz Vision OCR laser-scan line gliding smoothly across an image thumbnail strictly while OCR is active (0% idle CPU).
public struct OCRScanLaserOverlay: View {
    public let isActive: Bool
    public let cornerRadius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(isActive: Bool, cornerRadius: CGFloat = 10) {
        self.isActive = isActive
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        Group {
            if isActive && !reduceMotion {
                TimelineView(.animation) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    // Smooth ping-pong cosine sweep (0...1...0 over 1.6s)
                    let progress = 0.5 - 0.5 * cos(t * .pi * 1.25)
                    GeometryReader { geo in
                        let yPos = geo.size.height * CGFloat(progress)
                        ZStack(alignment: .top) {
                            LinearGradient(
                                colors: [
                                    Color.clear,
                                    ColorTokens.accent.opacity(0.24),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 28)
                            .offset(y: yPos - 14)

                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [Color.clear, ColorTokens.accent.opacity(0.95), Color.white.opacity(0.95), ColorTokens.accent.opacity(0.95), Color.clear],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(height: 1.8)
                                .shadow(color: ColorTokens.accent.opacity(0.85), radius: 5)
                                .offset(y: yPos)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: isActive)
    }
}
