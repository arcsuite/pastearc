import AppKit
import SwiftUI
import CoreModels
import DesignSystem

/// Gentlemanly translucent floating morph chip that glides softly beside the dragged ghost item,
/// showing the Smart Morph Chain breadcrumb, live Before → After transformation delta, and morphed snippet.
struct MorphedDragBadgeView: View {
    @Bindable var session: RadialMorphSessionState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var chainTitle: String {
        if session.appliedActionChain.count > 1 {
            return session.appliedActionChain.suffix(3).map(\.shortLabel).joined(separator: " → ")
        }
        return session.appliedAction?.shortLabel ?? "Transformed"
    }

    var body: some View {
        let scale = session.fontScale
        let highContrast = colorSchemeContrast == .increased
        let isError = session.didLastMorphFail && !session.isMorphProcessing
        let statusTint: Color = isError ? Color(nsColor: .systemOrange) : Color(nsColor: .systemGreen)
        let tint = isError
            ? Color(nsColor: .systemOrange)
            : (session.appliedAction.map { RadialTintResolver.color(for: $0.tint) } ?? Color(nsColor: .systemGreen))
        let pillShape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let badgeContent = VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5.5) {
                if session.isMorphProcessing {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.72)
                        .frame(width: 11, height: 11)
                } else if isError {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11 * scale, weight: .bold))
                        .foregroundStyle(statusTint)
                } else {
                    Image(systemName: session.appliedActionChain.count > 1 ? "link.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11 * scale, weight: .bold))
                        .foregroundStyle(statusTint)
                }
                Text(chainTitle)
                    .font(.system(size: 10.5 * scale, weight: .bold, design: .rounded))
                    .contentTransition(.interpolate)
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.head)
                Text(
                    session.isMorphProcessing
                        ? "· Morphing…"
                        : (isError
                            ? "· Skipped"
                            : (session.appliedAction?.producesClipboardPayload == false ? "· Done" : "· Drop or ⌥ Chain"))
                )
                    .font(.system(size: 9.2 * scale, weight: .medium, design: .rounded))
                    .foregroundStyle(isError ? statusTint : ColorTokens.secondaryText)
                    .lineLimit(1)
            }
            if let delta = session.morphDeltaSummary, !delta.isEmpty, !isError {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 8.5 * scale, weight: .bold))
                        .foregroundStyle(statusTint)
                    Text(delta)
                        .font(.system(size: 9.8 * scale, weight: .semibold, design: .monospaced))
                        .contentTransition(.interpolate)
                        .foregroundStyle(statusTint)
                        .lineLimit(1)
                }
            } else if let snippet = session.morphedPreviewSnippet, !snippet.isEmpty {
                Text(snippet)
                    .font(.system(size: 10.5 * scale, weight: .medium, design: .monospaced))
                    .contentTransition(.interpolate)
                    .foregroundStyle(isError ? statusTint : ColorTokens.primaryText.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)

        Group {
            if #available(macOS 26.0, *) {
                let scrim = colorScheme == .dark ? Color(nsColor: .windowBackgroundColor).opacity(0.70) : Color.white.opacity(0.78)
                badgeContent
                    .background {
                        tint.opacity(colorScheme == .dark ? 0.10 : 0.06)
                            .allowsHitTesting(false)
                    }
                    .clipShape(pillShape)
                    .glassEffect(.regular.tint(scrim), in: pillShape)
            } else {
                badgeContent
                    .background {
                        ZStack {
                            SurfaceMaterialView(material: colorScheme == .dark ? .hudWindow : .popover)
                            (colorScheme == .dark ? Color.black.opacity(0.48) : Color.white.opacity(0.72))
                            tint.opacity(colorScheme == .dark ? 0.12 : 0.07)
                        }
                    }
                    .clipShape(pillShape)
            }
        }
        .overlay(
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .inset(by: 1.0)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(highContrast ? 0.85 : (colorScheme == .dark ? 0.36 : 0.92)),
                                Color(nsColor: .systemGreen).opacity(highContrast ? 0.90 : 0.55)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: highContrast ? 1.4 : 0.9
                    )
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.black.opacity(0.66) : Color.black.opacity(highContrast ? 0.45 : 0.22),
                        lineWidth: highContrast ? 1.5 : 1.1
                    )
            }
            .allowsHitTesting(false)
        )
        .overlay(GentlemanActionShimmerOverlay(trigger: session.morphFlashTrigger, tint: Color(nsColor: .systemGreen), cornerRadius: 13))
        .padding(8)
        .scaleEffect(session.isShowingMorphedPill || reduceMotion ? 1.0 : 0.78)
        .opacity(session.isShowingMorphedPill ? 1.0 : 0.0)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: session.isShowingMorphedPill)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: session.morphedPreviewSnippet)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: session.morphDeltaSummary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
