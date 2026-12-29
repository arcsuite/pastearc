import AppKit
import SwiftUI

@MainActor
@Observable
public final class LivingSurfaceTracker {
    public var isHovering: Bool = false

    public init() {}
}

/// Restrained, gentleman cursor-tracking specular catchlight for cards, pills, and floating surfaces.
/// - 0% idle CPU: only tracks pointer during `.onContinuousHover`.
/// - Adapts automatically to Light & Dark Mode, Reduce Motion, and Reduce Transparency.
public struct LivingSpecularSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color
    let intensity: Double
    let enableLift: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var tracker = LivingSurfaceTracker()

    public init(
        cornerRadius: CGFloat = 14,
        tint: Color = ColorTokens.accent,
        intensity: Double = 1.0,
        enableLift: Bool = false
    ) {
        self.cornerRadius = cornerRadius
        self.tint = tint
        self.intensity = intensity
        self.enableLift = enableLift
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .overlay {
                if tracker.isHovering && !reduceTransparency && intensity > 0.01 {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity((colorScheme == .dark ? 0.28 : 0.72) * intensity),
                                    tint.opacity(0.28 * intensity),
                                    Color.clear
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .offset(y: (enableLift && tracker.isHovering && !reduceMotion) ? -1.5 : 0)
            .scaleEffect((enableLift && tracker.isHovering && !reduceMotion) ? 1.006 : 1.0)
            .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: tracker.isHovering)
            .onHover { hovering in
                tracker.isHovering = hovering
            }
    }
}

@MainActor
@Observable
public final class PowerStateMonitor {
    public static let shared = PowerStateMonitor()
    public private(set) var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }
}

@MainActor
@Observable
private final class BeaconPulseState {
    var breathe: Bool = false
}

/// Precision micro-beacon dot indicating live, active system states without distraction.
/// Uses pure CoreAnimation GPU opacity/scale breathing (zero SwiftUI TimelineView CPU overhead)
/// and automatically pauses breathing in macOS Low Power Mode or Reduce Motion.
public struct LiveBeaconDot: View {
    let color: Color
    let size: CGFloat
    let isPulsing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var pulseState = BeaconPulseState()
    private let powerMonitor = PowerStateMonitor.shared

    private var shouldAnimatePulse: Bool {
        isPulsing && !reduceMotion && !powerMonitor.isLowPowerMode && controlActiveState != .inactive
    }

    public init(color: Color = Color(nsColor: .systemGreen), size: CGFloat = 6, isPulsing: Bool = true) {
        self.color = color
        self.size = size
        self.isPulsing = isPulsing
    }

    public var body: some View {
        ZStack {
            if shouldAnimatePulse {
                Circle()
                    .fill(color)
                    .frame(width: size * 2.2, height: size * 2.2)
                    .opacity(pulseState.breathe ? 0.34 : 0.12)
                    .scaleEffect(pulseState.breathe ? 1.05 : 0.78)
                    .onAppear {
                        pulseState.breathe = false
                        withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                            pulseState.breathe = true
                        }
                    }
                    .onDisappear {
                        withAnimation(.linear(duration: 0.01)) {
                            pulseState.breathe = false
                        }
                    }
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.4, height: size * 2.4)
        .allowsHitTesting(false)
        .onChange(of: shouldAnimatePulse) { _, active in
            if !active {
                withAnimation(.linear(duration: 0.01)) {
                    pulseState.breathe = false
                }
            }
        }
    }
}

/// Tactile, restrained hover surface for list rows (Split List, Compact List)
/// with 0% idle CPU cursor-tracking specular catchlight when hovering unselected rows.
public struct LivingRowHoverModifier: ViewModifier {
    let isSelected: Bool
    let tint: Color
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tracker = LivingSurfaceTracker()

    public init(isSelected: Bool, tint: Color = ColorTokens.accent, cornerRadius: CGFloat = 10) {
        self.isSelected = isSelected
        self.tint = tint
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if !isSelected && tracker.isHovering {
                    shape
                        .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045))
                        .overlay(
                            shape.strokeBorder(tint.opacity(colorScheme == .dark ? 0.22 : 0.18), lineWidth: 0.75)
                        )
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: tracker.isHovering)
            .onHover { hovering in
                tracker.isHovering = hovering
            }
    }
}

/// Restrained circular glass pill bloom behind icon-only toolbar & header buttons on hover.
public struct GentlemanHoverIconModifier: ViewModifier {
    let tint: Color
    let diameter: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tracker = LivingSurfaceTracker()

    public init(tint: Color = ColorTokens.accent, diameter: CGFloat = 30) {
        self.tint = tint
        self.diameter = diameter
    }

    public func body(content: Content) -> some View {
        content
            .background {
                if tracker.isHovering {
                    Circle()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.065))
                        .overlay(
                            Circle()
                                .strokeBorder(tint.opacity(colorScheme == .dark ? 0.34 : 0.28), lineWidth: 0.75)
                        )
                        .frame(width: diameter, height: diameter)
                        .transition(.scale(scale: 0.82).combined(with: .opacity))
                }
            }
            .scaleEffect(tracker.isHovering && !reduceMotion ? 1.06 : 1.0)
            .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: tracker.isHovering)
            .onHover { hovering in
                tracker.isHovering = hovering
            }
    }
}

/// Subtle specular pill hover lift for action buttons, transform chips, and tabs.
public struct GentlemanHoverPillModifier: ViewModifier {
    let tint: Color
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tracker = LivingSurfaceTracker()

    public init(tint: Color = ColorTokens.accent, isActive: Bool = false) {
        self.tint = tint
        self.isActive = isActive
    }

    public func body(content: Content) -> some View {
        content
            .overlay {
                if tracker.isHovering {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.42 : 0.80),
                                    tint.opacity(isActive ? 0.75 : 0.45)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .offset(y: (tracker.isHovering && !reduceMotion) ? -1.0 : 0)
            .shadow(
                color: tracker.isHovering ? tint.opacity(colorScheme == .dark ? 0.24 : 0.14) : .clear,
                radius: tracker.isHovering ? 6 : 0,
                y: tracker.isHovering ? 2 : 0
            )
            .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: tracker.isHovering)
            .onHover { hovering in
                tracker.isHovering = hovering
            }
    }
}

public extension View {
    /// Applies restrained cursor-tracking specular catchlight & optional micro-lift with 0% idle CPU.
    func livingSpecularSurface(
        cornerRadius: CGFloat = 14,
        tint: Color = ColorTokens.accent,
        intensity: Double = 1.0,
        enableLift: Bool = false
    ) -> some View {
        modifier(LivingSpecularSurfaceModifier(
            cornerRadius: cornerRadius,
            tint: tint,
            intensity: intensity,
            enableLift: enableLift
        ))
    }

    /// Applies cursor-tracking liquid-glass hover catchlight to list rows when not selected.
    func livingRowSurface(
        isSelected: Bool,
        tint: Color = ColorTokens.accent,
        cornerRadius: CGFloat = 10
    ) -> some View {
        modifier(LivingRowHoverModifier(
            isSelected: isSelected,
            tint: tint,
            cornerRadius: cornerRadius
        ))
    }

    /// Blooms a subtle frosted circular pill behind icon-only buttons on hover.
    func gentlemanHoverIcon(tint: Color = ColorTokens.accent, diameter: CGFloat = 30) -> some View {
        modifier(GentlemanHoverIconModifier(tint: tint, diameter: diameter))
    }

    /// Adds a subtle specular border & micro-lift on hover for capsule pills and action buttons.
    func gentlemanHoverPill(tint: Color = ColorTokens.accent, isActive: Bool = false) -> some View {
        modifier(GentlemanHoverPillModifier(tint: tint, isActive: isActive))
    }
}
