import AppKit
import SwiftUI
import ContentIntelligence
import DesignSystem
import HighlightSwift

/// Lazy, off-main-thread 192-language syntax highlighter powered by HighlightSwift (MIT).
/// Renders native `AttributedString` with automatic Light/Dark theme switching (`atomOneLight` / `atomOneDark`)
/// and falls back instantaneously to monospaced text while highlighting or for oversized payloads.
struct RichCodePreviewView: View {
    let code: String
    let language: CodeLanguage
    let fontScale: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @State private var highlighted: AttributedString?
    @State private var lastKey: String = ""

    private var highlightLanguageName: String {
        switch language {
        case .swift: return "swift"
        case .python: return "python"
        case .javascript: return "typescript"
        case .json: return "json"
        case .sql: return "sql"
        case .html: return "xml"
        case .css: return "css"
        case .shell: return "bash"
        case .markdown: return "markdown"
        case .unknown: return "auto"
        }
    }

    private var renderKey: String {
        "\(code.hashValue)|\(highlightLanguageName)|\(colorScheme == .dark ? "d" : "l")|\(Int((fontScale * 100).rounded()))"
    }

    var body: some View {
        Group {
            if let highlighted {
                Text(highlighted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(code)
                    .font(.system(size: 12 * fontScale, design: .monospaced))
                    .foregroundStyle(ColorTokens.primaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityLabel("Code preview in \(language == .unknown ? "plain text" : language.displayName)")
        .task(id: renderKey) {
            await performHighlight()
        }
    }

    private func performHighlight() async {
        let key = renderKey
        if key == lastKey, highlighted != nil { return }

        // Keep extremely large code dumps instant without blocking JavaScriptCore
        guard !code.isEmpty, code.count <= 25_000 else {
            highlighted = nil
            lastKey = key
            return
        }

        let source = code
        let lang = highlightLanguageName
        let theme: HighlightTheme = (colorScheme == .dark) ? .atomOneDark : .atomOneLight
        let fontSize = 12.0 * fontScale

        let result: AttributedString? = await Task.detached(priority: .userInitiated) {
            guard let nsAttr = try? Highlighter.highlight(source, language: lang, theme: theme) else {
                return nil
            }
            let mutable = NSMutableAttributedString(attributedString: nsAttr)
            let fullRange = NSRange(location: 0, length: mutable.length)
            let monoFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            mutable.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
                if let existing = value as? NSFont {
                    let traits = NSFontManager.shared.traits(of: existing)
                    let weight: NSFont.Weight = traits.contains(.boldFontMask) ? .semibold : .regular
                    var styled = NSFont.monospacedSystemFont(ofSize: fontSize, weight: weight)
                    if traits.contains(.italicFontMask),
                       let italic = NSFontManager.shared.convert(styled, toHaveTrait: .italicFontMask) as NSFont? {
                        styled = italic
                    }
                    mutable.addAttribute(.font, value: styled, range: range)
                } else {
                    mutable.addAttribute(.font, value: monoFont, range: range)
                }
            }
            return try? AttributedString(mutable, including: \.appKit)
        }.value

        guard !Task.isCancelled else { return }
        highlighted = result
        lastKey = key
    }
}
