import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

@MainActor
@Observable
final class InteractiveOnboardingState {
    // Step 0: Revolver & Inline Hook playground
    var demoRevolverIndex: Int = 1
    var demoRevolverStamped: Bool = false
    var demoHookActivated: Bool = false

    // Step 1: Pin to Air interactive playground
    var demoAirOpacity: Double = 0.92
    var demoAirGhost: Bool = false

    // Step 2: Shake-to-Morph Radial Wheel playground
    var demoWheelHovered: Int? = nil
    var demoWheelApplied: (label: String, result: String)? = nil
    var demoWheelUndone: Bool = false

    // Step 3: Paste Sequence mini-simulator
    var demoSequenceDispatched: Int = 0

    // Step 4: Burn Copy interactive mini-demo (0 = ready, 1 = armed, 2 = burned)
    var demoBurnStage: Int = 0
}

/// Interactive 5-step Apple-HIG Feature & Gesture Guide shown automatically on first launch
/// and replayable anytime from the 3-dot Workspace menu or Settings → General.
/// Every interaction and shortcut shown mirrors PasteArc's live, real-world behavior.
struct OnboardingView: View {
    static let totalSteps = 5

    @Bindable var coordinator: AppCoordinator
    let state: InteractiveOnboardingState
    var onOpenRevolver: () -> Void = {}
    var onOpenShakeWheelSettings: () -> Void = {}
    var onComplete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var scale: CGFloat { coordinator.userFontScale }

    private var step: Int {
        min(max(coordinator.featureGuideStep, 0), Self.totalSteps - 1)
    }

    private let stepLabels: [String] = [
        "Revolver",
        "Pin to Air",
        "Shake Wheel",
        "Workflows",
        "Privacy"
    ]

    private let demoRevolverClips: [(icon: String, tint: Color, app: String, text: String)] = [
        ("doc.text.fill", Color(nsColor: .systemBlue), "Notes", "Launch Checklist — Ready for Mac"),
        ("paintpalette.fill", Color(nsColor: .systemPurple), "Figma", "#0A84FF · Liquid Glass Accent"),
        ("link", Color(nsColor: .systemTeal), "Safari", "example.com/release-notes")
    ]

    private let demoWheelSlices: [(icon: String, label: String, result: String, tint: Color)] = [
        ("arrow.down.right.and.arrow.up.left", "50% Size", "IMG → 50%", Color(nsColor: .systemBlue)),
        ("sparkles", "Strip Trackers", "URL → Clean", Color(nsColor: .systemTeal)),
        ("curlybraces", "Format JSON", "JSON → Pretty", Color(nsColor: .systemPurple)),
        ("eye.slash.fill", "Redact PII", "PII → Masked", Color(nsColor: .systemOrange)),
        ("list.number", "Add to Queue", "Queued #1", Color(nsColor: .systemPink)),
        ("doc.plaintext", "Plain Text", "Rich → Plain", Color(nsColor: .systemGreen))
    ]

    private let demoSequenceSteps: [(label: String, value: String, icon: String)] = [
        ("Recipient", "Alex Rivera", "person.fill"),
        ("Email", "alex@studio.dev", "envelope.fill"),
        ("Order ID", "ARC-2026-4819", "number")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerBar

            Group {
                switch step {
                case 0: revolverAndHookStep
                case 1: pinToAirStep
                case 2: shakeWheelStep
                case 3: workflowsStep
                default: privacyAndReadyStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.98)),
                removal: .opacity
            ))
            .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: step)

            footerBar
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - Header & Interactive Stepper

    private var headerBar: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ColorTokens.accent.opacity(0.16))
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ColorTokens.accent)
            }
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(coordinator.hasCompletedFeatureGuide ? "Feature & Gesture Guide" : "Welcome to PasteArc")
                    .font(.system(size: 15 * scale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                Text("Try each interactive gesture below — use ← → or click any step.")
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                ForEach(0..<Self.totalSteps, id: \.self) { idx in
                    let active = step == idx
                    Button {
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            coordinator.featureGuideStep = idx
                        }
                        HapticDetentEngine.scrubTick()
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(active ? Color.white : (idx < step ? ColorTokens.accent : Color.primary.opacity(0.28)))
                                .frame(width: 5, height: 5)
                            if active {
                                Text(stepLabels[idx])
                                    .font(.system(size: 10 * scale, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, active ? 9 : 6)
                        .frame(height: 22)
                        .background(active ? ColorTokens.accent : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Step \(idx + 1) of \(Self.totalSteps): \(stepLabels[idx])")
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }

            Button(action: onComplete) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15.5))
                    .foregroundStyle(ColorTokens.secondaryText)
            }
            .buttonStyle(TactilePressButtonStyle())
            .help("Close Guide (Esc)")
            .accessibilityLabel("Close Feature Guide")
        }
    }

    // MARK: - Step 1: Tactile Revolver & Magnetic Inline Hook

    private var revolverAndHookStep: some View {
        let revolverKey = coordinator.shortcutConfig.bindings[.inlineGhostPaste]?.displayString ?? "⌃⌥V"
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Label("1. Tactile Revolver & Inline Hook", systemImage: "dial.medium.fill")
                    .font(.system(size: 13.5 * scale, weight: .semibold))
                    .foregroundStyle(ColorTokens.accent)

                Text("Press \(revolverKey) — or click the magnetic PasteArc pill beside any focused text box — to spin recent clips at your cursor and stamp with Return.")
                    .font(.system(size: 11.5 * scale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 7) {
                    Button {
                        spinDemoRevolver(by: -1)
                    } label: {
                        Label("Up", systemImage: "chevron.up")
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)

                    Button {
                        spinDemoRevolver(by: 1)
                    } label: {
                        Label("Down", systemImage: "chevron.down")
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)

                    if coordinator.revolverEnabled && !coordinator.recentUnfilteredItems.isEmpty {
                        Button {
                            onComplete()
                            onOpenRevolver()
                        } label: {
                            Label("Try Live Revolver", systemImage: "bolt.fill")
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 6) {
                // Interactive Magnetic Text-Box Hook preview
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Text(state.demoRevolverStamped ? demoRevolverClips[state.demoRevolverIndex].text : "Type or stamp here…")
                            .font(.system(size: 10.5 * scale))
                            .foregroundStyle(state.demoRevolverStamped ? ColorTokens.primaryText : ColorTokens.secondaryText)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(state.demoHookActivated ? ColorTokens.accent.opacity(0.6) : ColorTokens.hairlineBorder, lineWidth: 0.8)
                    )

                    Button {
                        state.demoHookActivated = true
                        spinDemoRevolver(by: state.demoRevolverIndex == demoRevolverClips.count - 1 ? -1 : 1)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "clipboard.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("3")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(ColorTokens.accent)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Try magnetic inline text-box hook")
                    .help("Click the magnetic hook to spin Revolver")
                }

                // 3-card vertical Revolver drum
                VStack(spacing: 4) {
                    ForEach(Array(demoRevolverClips.enumerated()), id: \.offset) { idx, clip in
                        let isCenter = idx == state.demoRevolverIndex
                        Button {
                            if isCenter {
                                state.demoRevolverStamped = true
                                HapticDetentEngine.stampConfirm()
                                FeedbackSoundPlayer.playCopyCue(enabled: coordinator.soundFeedbackEnabled)
                                Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(900))
                                    state.demoRevolverStamped = false
                                }
                            } else {
                                state.demoRevolverIndex = idx
                                HapticDetentEngine.revolverDetent()
                                RevolverSoundEngine.shared.playDetentTick(stepIndex: idx)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: isCenter && state.demoRevolverStamped ? "checkmark.circle.fill" : clip.icon)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isCenter && state.demoRevolverStamped ? Color(nsColor: .systemGreen) : clip.tint)
                                    .contentTransition(.symbolEffect(.replace))
                                VStack(alignment: .leading, spacing: 0.5) {
                                    Text(clip.app)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(ColorTokens.secondaryText)
                                    Text(clip.text)
                                        .font(.system(size: 11, weight: isCenter ? .semibold : .regular))
                                        .foregroundStyle(ColorTokens.primaryText)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if isCenter {
                                    Text(state.demoRevolverStamped ? "Stamped!" : "Stamp")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(state.demoRevolverStamped ? Color(nsColor: .systemGreen) : ColorTokens.accent)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, isCenter ? 7 : 5)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isCenter
                                        ? (colorScheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.92))
                                        : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isCenter ? clip.tint.opacity(0.55) : ColorTokens.hairlineBorder, lineWidth: isCenter ? 1.15 : 0.7)
                            )
                            .scaleEffect(isCenter ? 1.0 : 0.94)
                            .opacity(isCenter ? 1.0 : 0.62)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(clip.app): \(clip.text)")
                    }
                }
            }
            .frame(width: 290)
            .animation(ProMotionPhysics.tactileMorph(reduceMotion: reduceMotion), value: state.demoRevolverIndex)
        }
        .padding(14)
        .background(onboardingCardSurface)
    }

    private func spinDemoRevolver(by delta: Int) {
        let next = min(max(state.demoRevolverIndex + delta, 0), demoRevolverClips.count - 1)
        if next == state.demoRevolverIndex {
            HapticDetentEngine.boundaryStop()
            RevolverSoundEngine.shared.playBoundaryStop()
        } else {
            state.demoRevolverIndex = next
            HapticDetentEngine.revolverDetent()
            RevolverSoundEngine.shared.playDetentTick(stepIndex: next)
        }
    }

    // MARK: - Step 2: Pin to Air (Float Anywhere)

    private var pinToAirStep: some View {
        let pinKey = coordinator.shortcutConfig.bindings[.pinLatestToAir]?.displayString ?? "⌥⌘A"
        let dragKey = coordinator.airClipConfig.dragHoldKey.shortBadge
        let ghostKey = coordinator.shortcutConfig.bindings[.toggleAirGhostMode]?.displayString ?? "⌃⌥⌘G"
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Label("2. Pin to Air (Float Anywhere)", systemImage: "macwindow.on.rectangle")
                    .font(.system(size: 13.5 * scale, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemIndigo))

                Text("Float any clip above all apps without Cmd+Tab. Press \(pinKey), hold \(dragKey) while dragging from any app (auto-saves to PasteArc), or press ⇧⌘P in Revolver.")
                    .font(.system(size: 11.5 * scale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 7) {
                    Button {
                        state.demoAirOpacity = max(0.30, (state.demoAirOpacity - 0.15).roundedToTwoDecimals())
                        HapticDetentEngine.scrubTick()
                    } label: {
                        Label("Dim", systemImage: "sun.min")
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)

                    Button {
                        state.demoAirOpacity = min(1.0, (state.demoAirOpacity + 0.15).roundedToTwoDecimals())
                        HapticDetentEngine.scrubTick()
                    } label: {
                        Label("Bright", systemImage: "sun.max")
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)

                    Button {
                        state.demoAirGhost.toggle()
                        HapticDetentEngine.stampConfirm()
                    } label: {
                        HStack(spacing: 4) {
                            AirGhostGlyphView(isFilled: state.demoAirGhost, size: 11)
                            Text(state.demoAirGhost ? "Exit Ghost" : "Ghost Mode")
                        }
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)

                    if coordinator.airClipConfig.isEnabled && !coordinator.recentUnfilteredItems.isEmpty {
                        Button {
                            onComplete()
                            coordinator.pinLatestClipToAir()
                        } label: {
                            Label("Try Live", systemImage: "pin.fill")
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Interactive mini Air Clip preview card
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    if state.demoAirGhost {
                        AirGhostGlyphView(isFilled: true, size: 11.5)
                            .foregroundStyle(Color(nsColor: .systemCyan))
                    } else {
                        Image(systemName: "macwindow.on.rectangle")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(nsColor: .systemIndigo))
                    }
                    Text(state.demoAirGhost ? "Click-Through Ghost" : "Floating Air Clip")
                        .font(.system(size: 10 * scale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Spacer()
                    Text("\(Int(round(state.demoAirOpacity * 100)))%")
                        .font(.system(size: 9.5 * scale, weight: .bold, design: .monospaced))
                        .foregroundStyle(ColorTokens.secondaryText)
                }

                Text("PORT=8080 · MODE=production\nScroll top bar for opacity · \(ghostKey) for Ghost · Toss to dismiss.")
                    .font(.system(size: 10.5 * scale, design: .monospaced))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Label("Scroll: Opacity", systemImage: "arrow.up.and.down")
                    Text("·")
                    Label("Double-click: Close", systemImage: "xmark.circle")
                }
                .font(.system(size: 9 * scale))
                .foregroundStyle(ColorTokens.secondaryText)
                .lineLimit(1)
            }
            .padding(11)
            .frame(width: 286)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.white.opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        state.demoAirGhost ? Color(nsColor: .systemOrange).opacity(0.65) : Color(nsColor: .systemIndigo).opacity(0.50),
                        style: StrokeStyle(lineWidth: state.demoAirGhost ? 1.3 : 1.0, dash: state.demoAirGhost ? [5, 3] : [])
                    )
            )
            .opacity(state.demoAirGhost ? min(state.demoAirOpacity, 0.55) : state.demoAirOpacity)
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.demoAirOpacity)
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.demoAirGhost)
        }
        .padding(14)
        .background(onboardingCardSurface)
    }

    // MARK: - Step 3: Shake-to-Morph Radial Wheel

    private var shakeWheelStep: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Label("3. Shake-to-Morph Radial Wheel", systemImage: "circle.hexagongrid.fill")
                    .font(.system(size: 13.5 * scale, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemPurple))

                Text("Drag any clip from PasteArc or Finder, then shake your cursor — or tap ⌥ Option — to bloom a content-aware wheel. Release on a slice to morph & paste instantly.")
                    .font(.system(size: 11.5 * scale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    if coordinator.radialWheelConfig.isEnabled {
                        Button {
                            onComplete()
                            onOpenShakeWheelSettings()
                        } label: {
                            Label("Customize Wheel…", systemImage: "slider.horizontal.3")
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                    }

                    Text("Hover slices · Click center to Undo")
                        .font(.system(size: 10.5 * scale))
                        .foregroundStyle(ColorTokens.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                let count = demoWheelSlices.count
                let span = 360.0 / Double(count)
                ForEach(Array(demoWheelSlices.enumerated()), id: \.offset) { idx, slice in
                    let centerDeg = -90.0 + Double(idx) * span
                    let startDeg = centerDeg - span / 2.0 + 3.0
                    let endDeg = centerDeg + span / 2.0 - 3.0
                    let midRad = centerDeg * .pi / 180.0
                    let isHovered = state.demoWheelHovered == idx
                    let shape = RoundedAnnularSlice(
                        startAngle: .degrees(startDeg),
                        endAngle: .degrees(endDeg),
                        innerRadius: 31,
                        outerRadius: 76,
                        cornerRadius: 8
                    )

                    ZStack {
                        shape
                            .fill(isHovered ? slice.tint.opacity(0.90) : slice.tint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                        shape
                            .stroke(isHovered ? Color.white.opacity(0.85) : slice.tint.opacity(0.45), lineWidth: isHovered ? 1.3 : 0.85)
                        Image(systemName: slice.icon)
                            .font(.system(size: isHovered ? 14 : 12, weight: .semibold))
                            .foregroundStyle(isHovered ? .white : slice.tint)
                            .position(x: 86 + cos(midRad) * 53.5, y: 86 + sin(midRad) * 53.5)
                    }
                    .frame(width: 172, height: 172)
                    .offset(x: isHovered ? cos(midRad) * 4.5 : 0, y: isHovered ? sin(midRad) * 4.5 : 0)
                    .contentShape(shape)
                    .onHover { hovering in
                        if hovering {
                            if state.demoWheelHovered != idx {
                                state.demoWheelHovered = idx
                                HapticDetentEngine.scrubTick()
                                RevolverSoundEngine.shared.playDetentTick(stepIndex: idx)
                            }
                        } else if state.demoWheelHovered == idx {
                            state.demoWheelHovered = nil
                        }
                    }
                    .onTapGesture {
                        state.demoWheelApplied = (slice.label, slice.result)
                        state.demoWheelUndone = false
                        HapticDetentEngine.stampConfirm()
                        FeedbackSoundPlayer.playCopyCue(enabled: coordinator.soundFeedbackEnabled)
                    }
                    .accessibilityLabel("Demo wheel slice: \(slice.label)")
                    .accessibilityAddTraits(.isButton)
                }

                Circle()
                    .fill((coordinator.surfaceAppearance == .solid || reduceTransparency) ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(.regularMaterial))
                    .frame(width: 54, height: 54)
                    .overlay(Circle().strokeBorder(ColorTokens.hairlineBorder, lineWidth: 1))
                    .overlay {
                        VStack(spacing: 1) {
                            if state.demoWheelUndone {
                                Image(systemName: "arrow.uturn.backward.circle.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(ColorTokens.accent)
                                Text("Undone")
                                    .font(.system(size: 7.5, weight: .bold))
                            } else if let applied = state.demoWheelApplied {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(Color(nsColor: .systemGreen))
                                Text(applied.result)
                                    .font(.system(size: 7, weight: .bold))
                                    .lineLimit(1)
                                Text("Undo")
                                    .font(.system(size: 6.5, weight: .semibold))
                                    .foregroundStyle(Color(nsColor: .systemGreen))
                            } else if let idx = state.demoWheelHovered {
                                Text(demoWheelSlices[idx].label)
                                    .font(.system(size: 8, weight: .bold))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                            } else {
                                Image(systemName: "hand.point.up.left.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(ColorTokens.accent)
                                Text("Hover")
                                    .font(.system(size: 7.5, weight: .semibold))
                                    .foregroundStyle(ColorTokens.secondaryText)
                            }
                        }
                        .padding(3)
                    }
                    .onTapGesture {
                        guard state.demoWheelApplied != nil else { return }
                        state.demoWheelApplied = nil
                        state.demoWheelUndone = true
                        HapticDetentEngine.deleteSnap()
                        RevolverSoundEngine.shared.playUndoShimmer()
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(900))
                            state.demoWheelUndone = false
                        }
                    }
                    .accessibilityLabel(state.demoWheelApplied != nil ? "Center Hub Undo" : "Shake Wheel Center Hub")
                    .accessibilityAddTraits(.isButton)
            }
            .frame(width: 172, height: 172)
            .animation(ProMotionPhysics.tactileMorph(reduceMotion: reduceMotion), value: state.demoWheelHovered)
        }
        .padding(14)
        .background(onboardingCardSurface)
    }

    // MARK: - Step 4: Paste Sequence, Timeline & Content Lens

    private var workflowsStep: some View {
        let nextKey = coordinator.shortcutConfig.bindings[.copyNextQueued]?.displayString ?? "⌃⇧V"
        let isComplete = state.demoSequenceDispatched >= demoSequenceSteps.count

        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Label("4. Sequence, Timeline & Content Lens", systemImage: "list.number")
                    .font(.system(size: 13.5 * scale, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemTeal))

                workflowBullet(
                    symbol: "list.number",
                    tint: ColorTokens.accent,
                    title: "Paste Sequence (⌘⇧S)",
                    detail: "Queue clips in order and stamp step-by-step with \(nextKey) or save presets."
                )
                workflowBullet(
                    symbol: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                    tint: Color(nsColor: .systemOrange),
                    title: "Detached Timeline (⌘T)",
                    detail: "Scrub back 24h or 7d across your live clipboard activity histogram."
                )
                workflowBullet(
                    symbol: "sparkle.magnifyingglass",
                    tint: Color(nsColor: .systemPurple),
                    title: "Content Lens (⌘I) & Quick Look (Space)",
                    detail: "Run offline OCR, inspect Color DNA, edit inline, or preview instantly."
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Interactive mini Paste Sequence simulator
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Try Paste Sequence")
                        .font(.system(size: 10.5 * scale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Spacer()
                    Text("\(min(state.demoSequenceDispatched, demoSequenceSteps.count))/\(demoSequenceSteps.count)")
                        .font(.system(size: 10 * scale, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isComplete ? Color(nsColor: .systemGreen) : ColorTokens.accent)
                }

                VStack(spacing: 4) {
                    ForEach(Array(demoSequenceSteps.enumerated()), id: \.offset) { idx, item in
                        let pasted = idx < state.demoSequenceDispatched
                        let isNext = idx == state.demoSequenceDispatched
                        HStack(spacing: 7) {
                            Image(systemName: pasted ? "checkmark.circle.fill" : item.icon)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(pasted ? Color(nsColor: .systemGreen) : (isNext ? ColorTokens.accent : ColorTokens.secondaryText))
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 14)

                            Text(item.label)
                                .font(.system(size: 10 * scale, weight: .semibold))
                                .foregroundStyle(ColorTokens.secondaryText)
                                .frame(width: 58, alignment: .leading)

                            Text(item.value)
                                .font(.system(size: 10.5 * scale, weight: isNext ? .semibold : .regular))
                                .foregroundStyle(pasted ? ColorTokens.secondaryText : ColorTokens.primaryText)
                                .strikethrough(pasted)
                                .lineLimit(1)

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isNext
                                    ? ColorTokens.accent.opacity(colorScheme == .dark ? 0.16 : 0.10)
                                    : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isNext ? ColorTokens.accent.opacity(0.45) : Color.clear, lineWidth: 0.9)
                        )
                    }
                }

                HStack(spacing: 6) {
                    if isComplete {
                        Button {
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                state.demoSequenceDispatched = 0
                            }
                            HapticDetentEngine.scrubTick()
                        } label: {
                            Label("Reset Demo", systemImage: "arrow.counterclockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                    } else {
                        Button {
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                state.demoSequenceDispatched += 1
                            }
                            HapticDetentEngine.stampConfirm()
                            FeedbackSoundPlayer.playCopyCue(enabled: coordinator.soundFeedbackEnabled)
                        } label: {
                            Label("Paste Next (\(nextKey))", systemImage: "arrow.right.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                    }
                }
            }
            .padding(10)
            .frame(width: 280)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.7))
        }
        .padding(14)
        .background(onboardingCardSurface)
    }

    private func workflowBullet(symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .background(tint.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11.5 * scale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                Text(detail)
                    .font(.system(size: 10.5 * scale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Step 5: Zero-Leak Privacy, Burn Copy & Direct Auto-Paste

    private var privacyAndReadyStep: some View {
        let burnKey = coordinator.shortcutConfig.bindings[.burnCopy]?.displayString ?? "⌃⌥⌘C"
        return VStack(alignment: .leading, spacing: 10) {
            Label("5. Zero-Leak Privacy, Burn Copy & Direct Paste", systemImage: "lock.shield.fill")
                .font(.system(size: 13.5 * scale, weight: .semibold))
                .foregroundStyle(Color(nsColor: .systemGreen))

            HStack(spacing: 9) {
                // Interactive Burn Copy one-time paste tile
                Button {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        state.demoBurnStage = (state.demoBurnStage + 1) % 3
                    }
                    HapticDetentEngine.scrubTick()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: state.demoBurnStage == 2 ? "smoke.fill" : "flame.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(state.demoBurnStage == 2 ? Color(nsColor: .systemGray) : Color(nsColor: .systemOrange))
                                .contentTransition(.symbolEffect(.replace))
                            Spacer(minLength: 2)
                            Text(state.demoBurnStage == 0 ? burnKey : (state.demoBurnStage == 1 ? "1 left" : "Burned"))
                                .font(.system(size: 9 * scale, weight: .bold, design: .monospaced))
                                .foregroundStyle(state.demoBurnStage == 1 ? .white : Color(nsColor: .systemOrange))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(state.demoBurnStage == 1 ? Color(nsColor: .systemOrange) : Color(nsColor: .systemOrange).opacity(0.14))
                                .clipShape(Capsule())
                        }
                        Text("Burn Copy")
                            .font(.system(size: 11.5 * scale, weight: .semibold))
                            .foregroundStyle(ColorTokens.primaryText)
                        Text(state.demoBurnStage == 0
                            ? "Copy & paste once — auto-burns with zero history."
                            : (state.demoBurnStage == 1
                                ? "Armed! Click again to simulate ⌘V paste & wipe."
                                : "Clipboard cleared. Zero trace left behind."))
                            .font(.system(size: 10 * scale))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(
                        state.demoBurnStage == 1
                            ? Color(nsColor: .systemOrange).opacity(colorScheme == .dark ? 0.16 : 0.11)
                            : Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                state.demoBurnStage == 1 ? Color(nsColor: .systemOrange).opacity(0.65) : Color.clear,
                                lineWidth: 1.0
                            )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Burn Copy interactive demo, shortcut \(burnKey)")

                pillarTile(
                    symbol: "internaldrive.fill",
                    tint: ColorTokens.accent,
                    title: "Local-First",
                    subtitle: "Zero cloud sync or telemetry; optional GitHub update checks."
                )
                pillarTile(
                    symbol: "key.viewfinder",
                    tint: Color(nsColor: .systemOrange),
                    title: "RAM-Only Secrets",
                    subtitle: "API keys, passwords & OTPs auto-vaporize from memory."
                )
                pillarTile(
                    symbol: "accessibility",
                    tint: Color(nsColor: .systemPurple),
                    title: "Bilingual & Accessible",
                    subtitle: "Native RTL Persian/Arabic, VoiceOver & Reduce Motion."
                )
            }

            if AccessibilityPermissionHelper.isDirectBuild {
                HStack(spacing: 10) {
                    Image(systemName: coordinator.isAccessibilityGranted ? "checkmark.seal.fill" : "bolt.shield.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(coordinator.isAccessibilityGranted ? Color(nsColor: .systemGreen) : ColorTokens.sensitiveWarning)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(coordinator.isAccessibilityGranted ? "Direct Auto-Paste & Caret Anchoring Active" : "Enable Direct Auto-Paste (Optional)")
                            .font(.system(size: 11.5 * scale, weight: .semibold))
                            .foregroundStyle(ColorTokens.primaryText)
                        Text(coordinator.isAccessibilityGranted
                            ? "Pressing Return stamps directly into your active app, and Revolver anchors at your cursor."
                            : "Grant macOS Accessibility once to paste straight into active apps — this guide stays open.")
                            .font(.system(size: 10.5 * scale))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if !coordinator.isAccessibilityGranted {
                        Button("Grant…") {
                            coordinator.requestAccessibilityForAutoPaste()
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                        .accessibilityLabel("Grant macOS Accessibility permission for Direct Auto-Paste")
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(coordinator.isAccessibilityGranted ? Color(nsColor: .systemGreen).opacity(0.10) : ColorTokens.sensitiveWarning.opacity(0.12))
                )
            }

            HStack(spacing: 10) {
                Toggle(isOn: Binding(
                    get: { coordinator.launchAtLogin },
                    set: { coordinator.setLaunchAtLogin($0) }
                )) {
                    Label("Launch PasteArc at login", systemImage: "power")
                        .font(.system(size: 11 * scale, weight: .medium))
                        .foregroundStyle(ColorTokens.primaryText)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .accessibilityLabel("Launch PasteArc at login")
                .accessibilityHint("Automatically start PasteArc silently in the background when you log in to macOS.")

                Spacer(minLength: 8)

                Text("Dock & Menu Bar icons can be customized anytime in Settings.")
                    .font(.system(size: 10 * scale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .onAppear {
                coordinator.refreshLaunchAtLoginStatus()
            }
        }
        .padding(14)
        .background(onboardingCardSurface)
    }

    private func pillarTile(symbol: String, tint: Color, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 11.5 * scale, weight: .semibold))
                .foregroundStyle(ColorTokens.primaryText)
            Text(subtitle)
                .font(.system(size: 10 * scale))
                .foregroundStyle(ColorTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Footer Navigation

    private var footerBar: some View {
        let openKey = coordinator.shortcutConfig.bindings[.togglePanel]?.displayString ?? "⇧⌘V"
        let revolverKey = coordinator.shortcutConfig.bindings[.inlineGhostPaste]?.displayString ?? "⌃⌥V"

        return HStack(spacing: 10) {
            if step > 0 {
                Button("Back") {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        coordinator.featureGuideStep = max(0, step - 1)
                    }
                    HapticDetentEngine.scrubTick()
                }
                .nativeGlassCapsuleButton()
                .controlSize(.small)
            } else {
                Text(coordinator.revolverEnabled
                    ? "\(openKey) Open  ·  \(revolverKey) Revolver  ·  ⌘T Timeline  ·  ⌘, Settings"
                    : "\(openKey) Open  ·  ⌘T Timeline  ·  ⌘I Lens  ·  ⌘, Settings")
                    .font(.system(size: 10.5 * scale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .lineLimit(1)
            }

            Spacer()

            if step < Self.totalSteps - 1 {
                Button("Skip", action: onComplete)
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5 * scale))
                    .foregroundStyle(ColorTokens.secondaryText)

                Button("Next") {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        coordinator.featureGuideStep = min(Self.totalSteps - 1, step + 1)
                    }
                    HapticDetentEngine.scrubTick()
                }
                .nativeProminentCapsuleButton()
                .controlSize(.small)
            } else {
                Button(coordinator.hasCompletedFeatureGuide ? "Done" : "Start Using PasteArc", action: onComplete)
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)
            }
        }
    }

    private var onboardingCardSurface: some View {
        let isHighContrast = colorSchemeContrast == .increased
        let useSolid = coordinator.surfaceAppearance == .solid || reduceTransparency
        let fill: Color = useSolid
            ? (colorScheme == .dark ? Color(nsColor: .controlBackgroundColor).opacity(0.88) : Color(nsColor: .controlBackgroundColor))
            : (colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.72))
        let strokeOpacity: Double = isHighContrast
            ? (colorScheme == .dark ? 0.34 : 0.30)
            : (colorScheme == .dark ? 0.10 : 0.08)
        return RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(fill)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        (colorScheme == .dark ? Color.white : Color.black).opacity(strokeOpacity),
                        lineWidth: isHighContrast ? 1.15 : 0.8
                    )
            )
    }
}

private extension Double {
    func roundedToTwoDecimals() -> Double {
        (self * 100).rounded() / 100
    }
}
