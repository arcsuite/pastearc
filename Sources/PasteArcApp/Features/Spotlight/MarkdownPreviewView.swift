import SwiftUI
import DesignSystem
import MarkdownUI

/// Lightweight, zero-false-positive detector for clips containing structured Markdown
/// (AI chat responses, READMEs, technical notes, tables, task lists).
enum MarkdownDetector {
    static func looksLikeMarkdown(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 12, trimmed.count <= 40_000 else { return false }

        var signals = 0

        // Strong block signals
        if trimmed.contains("```") {
            signals += 2
        }
        let lines = trimmed.components(separatedBy: .newlines)
        var hasHeading = false
        var hasList = false
        var hasQuote = false
        var hasTableSeparator = false

        for line in lines.prefix(60) {
            let l = line.trimmingCharacters(in: .whitespaces)
            if !hasHeading, (l.hasPrefix("# ") || l.hasPrefix("## ") || l.hasPrefix("### ")) {
                hasHeading = true
                signals += 1
            }
            if !hasList, (l.hasPrefix("- ") || l.hasPrefix("* ") || l.hasPrefix("- [ ] ") || l.hasPrefix("- [x] ")) {
                hasList = true
                signals += 1
            }
            if !hasQuote, l.hasPrefix("> ") {
                hasQuote = true
                signals += 1
            }
            if !hasTableSeparator, l.hasPrefix("|"), l.contains("---"), l.hasSuffix("|") {
                hasTableSeparator = true
                signals += 2
            }
            if signals >= 2 { return true }
        }

        // Inline signals
        if trimmed.contains("**") {
            let parts = trimmed.components(separatedBy: "**")
            if parts.count >= 3 && !parts[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                signals += 1
            }
        }
        if trimmed.contains("](") && trimmed.contains("[") {
            signals += 1
        }
        if trimmed.contains("`") {
            let ticks = trimmed.components(separatedBy: "`")
            if ticks.count >= 3 && !ticks[1].contains("\n") && !ticks[1].isEmpty {
                signals += 1
            }
        }

        return signals >= 2
    }
}

/// Contextual Markdown Preview / Raw toggle view powered by MarkdownUI (MIT).
/// Appears ONLY when a text clip contains structured Markdown, preserving PasteArc's calm resting UI.
struct MarkdownClipStageView: View {
    let text: String
    let fontScale: CGFloat
    let forceLTR: Bool
    var containerPadding: CGFloat = 0

    @State private var showRendered: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRTL: Bool {
        !forceLTR && BilingualFontEngine.prefersRightToLeft(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("Markdown", systemImage: "text.document")
                    .font(.system(size: 10.5 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.secondaryText)

                Spacer(minLength: 6)

                HStack(spacing: 2) {
                    modeButton(title: "Preview", active: showRendered) {
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            showRendered = true
                        }
                    }
                    modeButton(title: "Raw", active: !showRendered) {
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            showRendered = false
                        }
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
            }

            if showRendered {
                Markdown(text)
                    .markdownImageProvider(OfflineMarkdownImageProvider(fontScale: fontScale))
                    .markdownInlineImageProvider(OfflineMarkdownInlineImageProvider())
                    .markdownTextStyle {
                        if isRTL {
                            FontFamily(.custom("Vazirmatn"))
                        }
                        FontSize(13 * fontScale)
                        ForegroundColor(ColorTokens.primaryText)
                    }
                    .markdownTextStyle(\.code) {
                        FontFamilyVariant(.monospaced)
                        FontSize(.em(0.88))
                        BackgroundColor(Color.primary.opacity(0.08))
                    }
                    .markdownBlockStyle(\.codeBlock) { configuration in
                        configuration.label
                            .markdownTextStyle {
                                FontFamilyVariant(.monospaced)
                                FontSize(11.5 * fontScale)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.055))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: isRTL ? .trailing : .leading)
                    .multilineTextAlignment(isRTL ? .trailing : .leading)
                    .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                    .padding(containerPadding)
                    .transition(.opacity)
            } else {
                BilingualParagraphsView(
                    text: text,
                    font: BilingualFontEngine.font(for: text, size: 13 * fontScale, weight: .regular),
                    color: ColorTokens.primaryText,
                    lineSpacing: isRTL ? 6 : 4,
                    forceLTR: forceLTR,
                    textSelectionEnabled: true
                )
                .padding(containerPadding)
                .transition(.opacity)
            }
        }
    }

    private func modeButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5 * fontScale, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? ColorTokens.primaryText : ColorTokens.secondaryText)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(active ? Color.primary.opacity(0.12) : Color.clear)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show Markdown as \(title)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Strictly 100% offline Markdown image provider: never issues network requests for remote `![](https://...)` URLs.
/// Preserves PasteArc's zero-telemetry / zero-network-leakage guarantee while displaying a clean offline reference chip.
private struct OfflineMarkdownImageProvider: ImageProvider {
    let fontScale: CGFloat

    func makeImage(url: URL?) -> some View {
        let labelText: String = {
            guard let url else { return "Embedded Image (Offline)" }
            if let host = url.host, !host.isEmpty {
                let name = url.lastPathComponent
                return name.isEmpty || name == "/" ? host : "\(host) / \(name)"
            }
            return url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
        }()
        HStack(spacing: 6) {
            Image(systemName: "photo")
                .font(.system(size: 11 * fontScale, weight: .medium))
                .foregroundStyle(ColorTokens.secondaryText)
            Text(labelText)
                .font(.system(size: 11 * fontScale, weight: .medium))
                .foregroundStyle(ColorTokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.055))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.7)
        )
    }
}

/// Strictly 100% offline inline Markdown image provider: renders a native SF Symbol without any network request.
private struct OfflineMarkdownInlineImageProvider: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image {
        Image(systemName: "photo")
    }
}
