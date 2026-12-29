import AppKit
import SwiftUI
import AppCore
import CoreModels
import ContentIntelligence
import DesignSystem
import PasteDispatch
import PlatformServices

/// Shared live-updating display environment for all open **Pin to Air** panels so
/// Settings changes (Surface Appearance, Text Scale, Ghost Opacity) apply immediately.
@MainActor
@Observable
final class AirClipDisplayEnvironment {
    var isSolid: Bool = false
    var fontScale: CGFloat = 1.0
    var ghostModeOpacity: Double = 0.50
}

@MainActor
@Observable
private final class AirClipHoverBox {
    var isHovered: Bool = false
}

/// Ultra-minimal, borderless, 120Hz Liquid-Glass / Solid floating card for **Pin to Air**.
/// - **Zero wasteful re-renders**: Syntax tokens are pre-computed once in `init`; opacity HUD and
///   hover chrome live in isolated leaf views so 120Hz scroll-to-opacity & pointer hover never re-diff body content.
/// - **Unified Morphism**: Uses `LiquidStageContainer`, `FloatingGlassPill`, `livingSpecularSurface`,
///   and `LiveBeaconDot` with zero outer/inner shadow clipping.
/// - **Full Accessibility**: VoiceOver labels, adjustable opacity action, Reduce Motion, Reduce Transparency, High Contrast.
struct AirClipCardView: View {
    @Bindable var instance: AirClipInstance
    let displayEnv: AirClipDisplayEnvironment
    let decodedImage: NSImage?
    let colorDetected: ColorValue?
    let onCopy: () -> Void
    var onOpenURL: (() -> Void)? = nil
    let onToggleGhost: () -> Void
    let onToggleCollapse: () -> Void
    let onAdjustOpacity: (Double) -> Void
    let onClose: () -> Void

    private let detectedCodeLanguage: CodeLanguage
    private let codeDisplaySlice: String
    private let isCodeTruncated: Bool
    private let hoverBox = AirClipHoverBox()

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        instance: AirClipInstance,
        displayEnv: AirClipDisplayEnvironment,
        decodedImage: NSImage?,
        colorDetected: ColorValue?,
        onCopy: @escaping () -> Void,
        onOpenURL: (() -> Void)? = nil,
        onToggleGhost: @escaping () -> Void,
        onToggleCollapse: @escaping () -> Void,
        onAdjustOpacity: @escaping (Double) -> Void = { _ in },
        onClose: @escaping () -> Void
    ) {
        self.instance = instance
        self.displayEnv = displayEnv
        self.decodedImage = decodedImage
        self.colorDetected = colorDetected
        self.onCopy = onCopy
        self.onOpenURL = onOpenURL
        self.onToggleGhost = onToggleGhost
        self.onToggleCollapse = onToggleCollapse
        self.onAdjustOpacity = onAdjustOpacity
        self.onClose = onClose

        if instance.item.kind == .code && instance.item.sensitivity != .sensitiveSecret {
            let truncated = instance.fullText.count > 8_000
            let slice = truncated ? String(instance.fullText.prefix(8_000)) : instance.fullText
            self.isCodeTruncated = truncated
            self.codeDisplaySlice = slice
            self.detectedCodeLanguage = CodeLanguageDetector.detect(in: slice)
        } else {
            self.isCodeTruncated = false
            self.codeDisplaySlice = ""
            self.detectedCodeLanguage = .unknown
        }
    }

    private var item: ClipItem { instance.item }
    private var fontScale: CGFloat { displayEnv.fontScale }
    private var hudScale: CGFloat { min(max(fontScale, 0.9), 1.25) }
    private var effectiveSolid: Bool { displayEnv.isSolid || reduceTransparency }

    private var effectiveGhostVisual: Bool {
        instance.isGhostMode && !instance.isOptionPeekActive
    }

    private var cardAccessibilitySummary: String {
        if item.sensitivity == .sensitiveSecret {
            return "Floating Air Clip: Protected Secret"
        }
        let kindLabel = item.kind.displayName
        let source = item.sourceAppName.map { " from \($0)" } ?? ""
        let mode = instance.isGhostMode ? ", Ghost Click-Through active" : ""
        return "Floating Air Clip, \(kindLabel)\(source)\(mode)"
    }

    var body: some View {
        let cornerRadius: CGFloat = instance.isCollapsed ? 19 : 16
        LiquidStageContainer(
            cornerRadius: cornerRadius,
            isSolid: effectiveSolid
        ) {
            ZStack {
                if instance.isCollapsed {
                    collapsedPillContent
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    VStack(spacing: 0) {
                        AirClipHeaderBarView(
                            instance: instance,
                            hoverBox: hoverBox,
                            isGhostHidden: effectiveGhostVisual,
                            isSolid: effectiveSolid,
                            hudScale: hudScale,
                            onCopy: onCopy,
                            onOpenURL: onOpenURL,
                            onToggleGhost: onToggleGhost,
                            onToggleCollapse: onToggleCollapse,
                            onClose: onClose
                        )
                        expandedCardContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }

                // Isolated Bottom-Right Resize Grip (zero body re-diff on hover)
                if !instance.isCollapsed && !effectiveGhostVisual {
                    AirClipResizeGripView(hoverBox: hoverBox)
                }

                // Toss-to-Dismiss Edge Cue
                if instance.isNearDismissEdge {
                    VStack {
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10 * hudScale, weight: .semibold))
                            Text("Release to close")
                                .font(.system(size: 10 * hudScale, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color(nsColor: .systemRed).opacity(0.90)))
                        .padding(.bottom, 10)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                // Ghost Mode Subtle Status Indicator (Bottom-Left)
                if instance.isGhostMode && !instance.isCollapsed && !instance.isNearDismissEdge {
                    VStack {
                        Spacer(minLength: 0)
                        HStack {
                            ghostStatusPill
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(8)
                    .transition(.opacity)
                }

                // Isolated 120Hz Opacity HUD Leaf View (scrolling opacity NEVER re-renders card content!)
                if !instance.isCollapsed && !instance.isNearDismissEdge {
                    AirClipOpacityHUDView(
                        instance: instance,
                        displayEnv: displayEnv,
                        isSolid: effectiveSolid,
                        hudScale: hudScale
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .livingSpecularSurface(
            cornerRadius: cornerRadius,
            tint: instance.isGhostMode ? adaptiveGhostTint(for: colorScheme) : ColorTokens.accent,
            intensity: (effectiveGhostVisual || instance.isNearDismissEdge) ? 0.0 : 0.72,
            enableLift: false
        )
        .opacity(instance.isNearDismissEdge ? 0.82 : 1.0)
        .overlay {
            if instance.isNearDismissEdge {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .systemRed).opacity(0.80), lineWidth: 1.6)
                    .allowsHitTesting(false)
            } else if instance.isOptionPeekActive {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(ColorTokens.accent.opacity(0.88), lineWidth: 1.8)
                    .allowsHitTesting(false)
            } else if instance.isGhostMode {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        adaptiveGhostTint(for: colorScheme).opacity(colorScheme == .dark ? 0.48 : 0.68),
                        style: StrokeStyle(lineWidth: colorSchemeContrast == .increased ? 1.5 : 1.0, dash: [4, 3])
                    )
                    .allowsHitTesting(false)
            }
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.14),
            radius: instance.isCollapsed ? 7 : 10,
            x: 0,
            y: instance.isCollapsed ? 3 : 4
        )
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 16, trailing: 14))
        .onHover { hovering in
            withAnimation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion)) {
                hoverBox.isHovered = hovering
            }
        }
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: instance.isCollapsed)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: instance.isGhostMode)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: instance.isOptionPeekActive)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: instance.isNearDismissEdge)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(cardAccessibilitySummary)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onAdjustOpacity(0.10)
            case .decrement: onAdjustOpacity(-0.10)
            @unknown default: break
            }
        }
    }

    // MARK: - Expanded Borderless Content by Clip Kind

    @ViewBuilder
    private var expandedCardContent: some View {
        if item.sensitivity == .sensitiveSecret {
            secretProtectedContent
        } else if item.kind == .image {
            if let nsImage = decodedImage {
                imageContent(nsImage)
            } else {
                imageUnavailableContent
            }
        } else if item.kind == .color, let detected = colorDetected {
            colorSwatchContent(detected)
        } else if item.kind == .file {
            fileContent
        } else if item.kind == .code {
            codeContent
        } else {
            textContent
        }
    }

    private func imageContent(_ nsImage: NSImage) -> some View {
        ZStack {
            (colorScheme == .dark ? Color.black.opacity(0.26) : Color.black.opacity(0.035))
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title ?? "Pinned Image\(item.sourceAppName.map { " from \($0)" } ?? "")")
    }

    private var imageUnavailableContent: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(ColorTokens.secondaryText)
            Text(item.title ?? "Image Unavailable")
                .font(.system(size: 12.5 * fontScale, weight: .semibold))
                .foregroundStyle(ColorTokens.primaryText)
                .lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func colorSwatchContent(_ color: ColorValue) -> some View {
        let swiftColor = Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
        let fg: Color = color.prefersDarkForeground ? Color.black.opacity(0.86) : Color.white.opacity(0.95)

        return ZStack(alignment: .bottomLeading) {
            swiftColor
            VStack(alignment: .leading, spacing: 3) {
                AirColorFormatRow(
                    value: color.hexString,
                    formatName: "HEX",
                    fontSize: 16 * fontScale,
                    weight: .bold,
                    foreground: fg,
                    isInteractive: !effectiveGhostVisual
                )
                AirColorFormatRow(
                    value: color.rgbString,
                    formatName: "RGB",
                    fontSize: 10.5 * fontScale,
                    weight: .medium,
                    foreground: fg.opacity(0.84),
                    isInteractive: !effectiveGhostVisual
                )
                AirColorFormatRow(
                    value: color.oklchString,
                    formatName: "OKLCH",
                    fontSize: 10 * fontScale,
                    weight: .medium,
                    foreground: fg.opacity(0.76),
                    isInteractive: !effectiveGhostVisual
                )
            }
            .padding(14)
            .allowsHitTesting(!effectiveGhostVisual)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var codeContent: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                RichCodePreviewView(
                    code: codeDisplaySlice,
                    language: detectedCodeLanguage,
                    fontScale: fontScale
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                if isCodeTruncated {
                    Text("Showing first 8,000 chars · Copy for full (\(instance.fullText.count) chars)")
                        .font(.system(size: 10 * fontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .padding(.top, 2)
                }
            }
            .padding(EdgeInsets(top: 10, leading: 14, bottom: 14, trailing: 14))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var textContent: some View {
        let maxDisplayChars = 8_000
        let isTruncated = instance.fullText.count > maxDisplayChars
        let display = isTruncated ? String(instance.fullText.prefix(maxDisplayChars)) : instance.fullText
        let forceLTR = item.kind == .url
        let isRTL = !forceLTR && BilingualFontEngine.prefersRightToLeft(display)
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 6) {
                if let title = item.title, !title.isEmpty, title != display {
                    let titleRTL = BilingualFontEngine.prefersRightToLeft(title)
                    Text(title)
                        .font(BilingualFontEngine.font(for: title, size: 12.5 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .bilingualTextLayout(isRTL: titleRTL)
                }
                BilingualParagraphsView(
                    text: display,
                    font: BilingualFontEngine.font(for: display, size: 13 * fontScale),
                    color: ColorTokens.primaryText,
                    lineSpacing: isRTL ? 5 : 3,
                    forceLTR: forceLTR
                )
                if isTruncated {
                    Text("Showing first 8,000 chars · Copy for full (\(instance.fullText.count) chars)")
                        .font(.system(size: 10 * fontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .padding(.top, 2)
                }
            }
            .padding(EdgeInsets(top: 10, leading: 14, bottom: 14, trailing: 14))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var fileContent: some View {
        if let summary = FileVisualMetadataCache.shared.summary(for: item) {
            VStack(spacing: 10) {
                Image(nsImage: summary.primary.systemIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)

                VStack(spacing: 3) {
                    Text(summary.titleLine)
                        .font(.system(size: 13 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    if !summary.subtitleMeta.isEmpty {
                        Text(summary.subtitleMeta)
                            .font(.system(size: 10.5 * fontScale))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.fill")
                    .font(.system(size: 32, weight: .regular))
                    .foregroundStyle(ColorTokens.accent)
                    .accessibilityHidden(true)
                Text(item.title ?? item.plainTextPreview)
                    .font(.system(size: 13 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var secretProtectedContent: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(ColorTokens.sensitiveWarning)
                .accessibilityHidden(true)
            Text("Protected Secret")
                .font(.system(size: 12.5 * fontScale, weight: .semibold))
                .foregroundStyle(ColorTokens.primaryText)
            Text("Click Copy in toolbar to use safely")
                .font(.system(size: 10.5 * fontScale))
                .foregroundStyle(ColorTokens.secondaryText)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Collapsed Floating Pill Mode

    private var collapsedPillContent: some View {
        let summaryText: String = {
            if item.sensitivity == .sensitiveSecret { return "Protected Secret" }
            if let title = item.title, !title.isEmpty { return title }
            if item.kind == .image { return "Pinned Image" }
            if item.kind == .file, let summary = FileVisualMetadataCache.shared.summary(for: item) { return summary.titleLine }
            return item.plainTextPreview.replacingOccurrences(of: "\n", with: " ")
        }()
        return HStack(spacing: 8) {
            if item.kind == .image, let img = decodedImage {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true)
            } else if let detected = colorDetected {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(red: detected.red, green: detected.green, blue: detected.blue, opacity: detected.alpha))
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: item.kind.symbolName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ColorTokens.accent)
                    .accessibilityHidden(true)
            }

            let pillRTL = item.kind != .code && item.kind != .url && item.kind != .file && BilingualFontEngine.prefersRightToLeft(summaryText)
            Text(summaryText)
                .font(BilingualFontEngine.font(for: summaryText, size: 11.5 * fontScale, weight: .medium))
                .foregroundStyle(ColorTokens.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .bilingualTextLayout(isRTL: pillRTL)

            Spacer(minLength: 4)

            if !effectiveGhostVisual {
                AirClipCollapsedPillActions(
                    instance: instance,
                    hoverBox: hoverBox,
                    onCopy: onCopy,
                    onToggleGhost: onToggleGhost,
                    onToggleCollapse: onToggleCollapse,
                    onClose: onClose
                )
            }
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Ghost Status Pill (Unified FloatingGlassPill + CoreAnimation Beacon)

    private var ghostStatusPill: some View {
        Button {
            if instance.isOptionPeekActive {
                onToggleGhost()
            }
        } label: {
            FloatingGlassPill(
                isActive: instance.isOptionPeekActive,
                isSolid: effectiveSolid,
                activeTint: instance.isOptionPeekActive ? ColorTokens.accent : adaptiveGhostTint(for: colorScheme)
            ) {
                HStack(spacing: 4) {
                    if instance.isOptionPeekActive {
                        Image(systemName: "lock.open.fill")
                            .font(.system(size: 8.5 * hudScale, weight: .bold))
                    } else {
                        AirGhostGlyphView(isFilled: true, size: 9.5 * hudScale)
                    }
                    Text(instance.isOptionPeekActive ? "Click to Exit Ghost" : "GHOST · Hold ⌥")
                        .font(.system(size: 9.5 * hudScale, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(instance.isOptionPeekActive ? .white : adaptiveGhostTint(for: colorScheme))
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(instance.isOptionPeekActive ? "Exit Ghost Mode" : "Ghost Click-Through active, hold Option to interact")
        .allowsHitTesting(instance.isOptionPeekActive)
    }
}

// MARK: - Isolated Leaf Subviews (Zero 120Hz Scroll / Hover Re-Render of Card Body)

private struct AirClipOpacityHUDView: View {
    let instance: AirClipInstance
    let displayEnv: AirClipDisplayEnvironment
    let isSolid: Bool
    let hudScale: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if instance.showOpacityHUD {
                let pct = Int((instance.resolvedAlpha(ghostModeOpacity: displayEnv.ghostModeOpacity) * 100).rounded())
                VStack {
                    Spacer(minLength: 0)
                    FloatingGlassPill(isSolid: isSolid) {
                        HStack(spacing: 5) {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(.system(size: 10 * hudScale, weight: .semibold))
                            Text("\(pct)%")
                                .font(.system(size: 11 * hudScale, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                        }
                        .foregroundStyle(ColorTokens.primaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                    }
                    .accessibilityLabel("Opacity \(pct) percent")
                    .padding(.bottom, 10)
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.90)))
            }
        }
        .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: instance.showOpacityHUD)
    }
}

/// Dedicated non-overlapping top header bar for expanded Air Clips (isolated leaf view:
/// hover state changes never re-diff card content and never overlap text, code, images, or swatches).
private struct AirClipHeaderBarView: View {
    let instance: AirClipInstance
    let hoverBox: AirClipHoverBox
    let isGhostHidden: Bool
    let isSolid: Bool
    let hudScale: CGFloat
    let onCopy: () -> Void
    let onOpenURL: (() -> Void)?
    let onToggleGhost: () -> Void
    let onToggleCollapse: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var item: ClipItem { instance.item }

    var body: some View {
        let showControls = !isGhostHidden && (hoverBox.isHovered || instance.isOptionPeekActive)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: item.kind.symbolName)
                        .font(.system(size: 9.5 * hudScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                    Text(item.sourceAppName ?? item.kind.displayName)
                        .font(.system(size: 10 * hudScale, weight: .semibold, design: .rounded))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .opacity(isGhostHidden ? 0.0 : (showControls ? 0.95 : 0.62))
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                Spacer(minLength: 4)

                FloatingGlassPill(isSolid: isSolid, isInteractive: true) {
                    HStack(spacing: 3) {
                        if item.kind == .url, let onOpenURL {
                            airToolbarButton(
                                symbol: "arrow.up.right.square",
                                tint: ColorTokens.primaryText,
                                help: "Open URL",
                                action: onOpenURL
                            )
                        }

                        airGhostToolbarButton(
                            isGhostMode: instance.isGhostMode,
                            tint: instance.isGhostMode ? adaptiveGhostTint(for: colorScheme) : ColorTokens.primaryText,
                            help: instance.isGhostMode ? "Exit Ghost Mode (Hold ⌥ or ⌘G)" : "Ghost Click-Through (⌘G)",
                            action: onToggleGhost
                        )

                        airToolbarButton(
                            symbol: instance.showCopiedPulse ? "checkmark" : "doc.on.doc",
                            tint: instance.showCopiedPulse ? Color(nsColor: .systemGreen) : ColorTokens.primaryText,
                            help: "Copy Clip (⌘C)",
                            action: onCopy
                        )

                        airToolbarButton(
                            symbol: "chevron.up",
                            tint: ColorTokens.primaryText,
                            help: "Collapse to Floating Pill (⌘M)",
                            action: onToggleCollapse
                        )

                        airToolbarButton(
                            symbol: "xmark",
                            tint: ColorTokens.primaryText,
                            help: "Close Air Clip (Esc or ⌘W)",
                            action: onClose
                        )
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                }
                .opacity(showControls ? 1.0 : 0.0)
                .allowsHitTesting(showControls)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)

            Rectangle()
                .fill(ColorTokens.hairlineBorder)
                .frame(height: 0.5)
                .opacity(isGhostHidden ? 0.0 : (showControls ? 0.85 : 0.32))
        }
        .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: showControls)
        .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: isGhostHidden)
    }
}

private struct AirClipResizeGripView: View {
    let hoverBox: AirClipHoverBox
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if hoverBox.isHovered {
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        Canvas { context, size in
                            let stroke = colorScheme == .dark ? Color.white.opacity(0.38) : Color.black.opacity(0.34)
                            for offset in [CGFloat(2), CGFloat(6)] {
                                var path = Path()
                                path.move(to: CGPoint(x: size.width - offset, y: size.height - 1))
                                path.addLine(to: CGPoint(x: size.width - 1, y: size.height - offset))
                                context.stroke(path, with: .color(stroke), lineWidth: 1.15)
                            }
                        }
                        .frame(width: 11, height: 11)
                    }
                }
                .padding(5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
            }
        }
        .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: hoverBox.isHovered)
    }
}

private struct AirClipCollapsedPillActions: View {
    let instance: AirClipInstance
    let hoverBox: AirClipHoverBox
    let onCopy: () -> Void
    let onToggleGhost: () -> Void
    let onToggleCollapse: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 4) {
            if hoverBox.isHovered {
                airToolbarButton(
                    symbol: instance.showCopiedPulse ? "checkmark" : "doc.on.doc",
                    tint: instance.showCopiedPulse ? Color(nsColor: .systemGreen) : ColorTokens.secondaryText,
                    help: "Copy Clip (⌘C)",
                    action: onCopy
                )
            }
            airGhostToolbarButton(
                isGhostMode: instance.isGhostMode,
                tint: instance.isGhostMode ? adaptiveGhostTint(for: colorScheme) : ColorTokens.secondaryText,
                help: instance.isGhostMode ? "Exit Ghost Click-Through (⌘G)" : "Ghost Click-Through (⌘G)",
                action: onToggleGhost
            )
            airToolbarButton(
                symbol: "arrow.up.left.and.arrow.down.right",
                tint: ColorTokens.secondaryText,
                help: "Expand Air Clip (⌘M)",
                action: onToggleCollapse
            )
            airToolbarButton(
                symbol: "xmark",
                tint: ColorTokens.secondaryText,
                help: "Close Air Clip (Esc or ⌘W)",
                action: onClose
            )
        }
    }
}

private func adaptiveGhostTint(for colorScheme: ColorScheme) -> Color {
    colorScheme == .dark ? Color(nsColor: .systemCyan) : Color(red: 0.0, green: 0.44, blue: 0.62)
}

/// Crisp, optical-balanced Ghost silhouette matching SF Symbols stroke weight.
/// Outline with dot eyes when inactive; solid silhouette with punched-out eyes when Ghost Mode is active.
struct AirGhostGlyphView: View {
    let isFilled: Bool
    var size: CGFloat = 12

    var body: some View {
        ZStack {
            if isFilled {
                AirGhostWithEyesCutoutShape()
                    .fill(style: FillStyle(eoFill: true))
            } else {
                AirGhostBodyShape()
                    .stroke(style: StrokeStyle(lineWidth: max(1.15, size * 0.115), lineCap: .round, lineJoin: .round))
                AirGhostEyesShape()
                    .fill()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct AirGhostBodyShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let left = rect.minX + w * 0.14
        let right = rect.maxX - w * 0.14
        let top = rect.minY + h * 0.10
        let bottom = rect.maxY - h * 0.08
        let bodyWidth = right - left
        let domeRadius = bodyWidth / 2.0
        let domeCenterY = top + domeRadius
        let waveY = bottom - h * 0.13
        let third = bodyWidth / 3.0

        var path = Path()
        path.move(to: CGPoint(x: left, y: bottom - h * 0.04))
        path.addLine(to: CGPoint(x: left, y: domeCenterY))
        path.addArc(
            center: CGPoint(x: rect.midX, y: domeCenterY),
            radius: domeRadius,
            startAngle: .degrees(180),
            endAngle: .degrees(0),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: right, y: bottom - h * 0.04))
        // Three gentle scalloped bottom tails
        path.addQuadCurve(
            to: CGPoint(x: right - third, y: bottom - h * 0.02),
            control: CGPoint(x: right - third * 0.5, y: waveY)
        )
        path.addQuadCurve(
            to: CGPoint(x: left + third, y: bottom - h * 0.02),
            control: CGPoint(x: rect.midX, y: waveY)
        )
        path.addQuadCurve(
            to: CGPoint(x: left, y: bottom - h * 0.04),
            control: CGPoint(x: left + third * 0.5, y: waveY)
        )
        path.closeSubpath()
        return path
    }
}

private struct AirGhostEyesShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let r = max(0.85, w * 0.075)
        let cy = rect.minY + h * 0.43
        let leftX = rect.midX - w * 0.14
        let rightX = rect.midX + w * 0.14
        var path = Path()
        path.addEllipse(in: CGRect(x: leftX - r, y: cy - r, width: r * 2, height: r * 2))
        path.addEllipse(in: CGRect(x: rightX - r, y: cy - r, width: r * 2, height: r * 2))
        return path
    }
}

private struct AirGhostWithEyesCutoutShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = AirGhostBodyShape().path(in: rect)
        path.addPath(AirGhostEyesShape().path(in: rect))
        return path
    }
}

@MainActor
private func airGhostToolbarButton(isGhostMode: Bool, tint: Color, help: String, action: @escaping () -> Void) -> some View {
    AirGhostToolbarButton(isGhostMode: isGhostMode, tint: tint, help: help, action: action)
}

/// Lightweight 1-shot phase pulse on Ghost Mode toggle (0% idle CPU, skipped under Reduce Motion).
private struct AirGhostToolbarButton: View {
    let isGhostMode: Bool
    let tint: Color
    let help: String
    let action: () -> Void

    @State private var pulseActive: Bool = false
    @State private var pulseTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            AirGhostGlyphView(isFilled: isGhostMode, size: 12)
                .foregroundStyle(tint)
                .scaleEffect(pulseActive && !reduceMotion ? 1.14 : 1.0)
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(0.001))
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(TactilePressButtonStyle())
        .accessibilityLabel(help)
        .help(help)
        .onChange(of: isGhostMode) { _, _ in
            guard !reduceMotion else { return }
            pulseTask?.cancel()
            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: false)) {
                pulseActive = true
            }
            pulseTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: false)) {
                    pulseActive = false
                }
            }
        }
        .onDisappear {
            pulseTask?.cancel()
            pulseTask = nil
        }
    }
}

/// Isolated leaf button for direct tap-to-copy on HEX/RGB/OKLCH rows inside pinned Color Air Clips.
/// Manages its own cancellable checkmark reset task so hovering or tapping never re-diffs the card body.
private struct AirColorFormatRow: View {
    let value: String
    let formatName: String
    let fontSize: CGFloat
    let weight: Font.Weight
    let foreground: Color
    let isInteractive: Bool

    @State private var isHovered: Bool = false
    @State private var didCopy: Bool = false
    @State private var resetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            guard isInteractive else { return }
            PasteboardCoordinator.shared.writeData(Data(value.utf8), forType: .string)
            HapticDetentEngine.stampConfirm()
            resetTask?.cancel()
            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                didCopy = true
            }
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                withAnimation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion)) {
                    didCopy = false
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(value)
                    .font(.system(size: fontSize, weight: weight, design: .monospaced))
                    .foregroundStyle(foreground)
                    .lineLimit(1)

                if didCopy || isHovered {
                    Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                        .font(.system(size: max(9, fontSize * 0.68), weight: .bold))
                        .foregroundStyle(foreground.opacity(didCopy ? 1.0 : 0.72))
                        .contentTransition(.symbolEffect(.replace))
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(foreground.opacity(didCopy ? 0.18 : (isHovered ? 0.11 : 0.0)))
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { hovering in
            guard isInteractive else {
                isHovered = false
                return
            }
            withAnimation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
        .accessibilityLabel("Copy \(formatName) \(value)")
        .help("Click to copy \(formatName)")
    }
}

@MainActor
private func airToolbarButton(symbol: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 22, height: 22)
            .background(Color.primary.opacity(0.001))
            .clipShape(Circle())
            .contentShape(Circle())
    }
    .buttonStyle(TactilePressButtonStyle())
    .accessibilityLabel(help)
    .help(help)
}
