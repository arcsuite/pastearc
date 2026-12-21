import AppKit
import CoreText
import SwiftUI

/// Bilingual typography engine combining Apple SF Pro (for Latin/English) with Vazirmatn
/// (for Persian, Arabic, Urdu, and related Arabic-script languages) via CoreText font cascading.
public enum BilingualFontEngine {
    /// Swift `static let` guarantees thread-safe, once-only initialization (`dispatch_once`) with zero locks.
    private static let bundledFontsRegistered: Void = {
        let extensions = ["ttf", "otf"]
        for ext in extensions {
            if let urls = Bundle.main.urls(forResourcesWithExtension: ext, subdirectory: "Fonts") {
                for url in urls {
                    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
                }
            }
        }
    }()

    /// Registers any bundled `.ttf` / `.otf` Vazirmatn fonts inside `Contents/Resources/Fonts`.
    /// Safe to call multiple times; executes once per process with <1ms overhead.
    public static func registerBundledFonts() {
        _ = bundledFontsRegistered
    }

    /// Returns true if the string contains Persian, Arabic, Urdu, or Arabic presentation form characters.
    public static func containsArabicScript(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x0600...0x06FF).contains(v)
                || (0x0750...0x077F).contains(v)
                || (0x08A0...0x08FF).contains(v)
                || (0xFB50...0xFDFF).contains(v)
                || (0xFE70...0xFEFF).contains(v) {
                return true
            }
        }
        return false
    }

    /// Returns true if the scalar belongs to any Right-to-Left script
    /// (Arabic, Persian, Urdu, Hebrew, Syriac, Thaana, N'Ko, Adlam).
    public static func isRTLScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x0590...0x05FF).contains(v) // Hebrew
            || (0x0600...0x06FF).contains(v) // Arabic / Persian / Urdu
            || (0x0700...0x074F).contains(v) // Syriac
            || (0x0750...0x077F).contains(v) // Arabic Supplement
            || (0x0780...0x07BF).contains(v) // Thaana
            || (0x07C0...0x07FF).contains(v) // N'Ko
            || (0x08A0...0x08FF).contains(v) // Arabic Extended-A
            || (0xFB1D...0xFDFF).contains(v) // Hebrew/Arabic Presentation Forms-A
            || (0xFE70...0xFEFF).contains(v) // Arabic Presentation Forms-B
            || (0x1E900...0x1E95F).contains(v) // Adlam
    }

    /// Detects natural reading direction using Unicode UAX #9 First-Strong inspection with
    /// non-aggressive mixed-script handling (Persian sentences with embedded English URLs or
    /// acronyms stay RTL; English sentences quoting a single RTL word stay LTR).
    public static func prefersRightToLeft(_ text: String) -> Bool {
        var rtlCount = 0
        var ltrCount = 0
        var firstStrongRTL: Bool?
        for scalar in text.unicodeScalars.prefix(240) {
            let v = scalar.value
            if isRTLScalar(scalar) {
                rtlCount += 1
                if firstStrongRTL == nil { firstStrongRTL = true }
            } else if scalar.properties.isAlphabetic
                || (0x3040...0x30FF).contains(v)
                || (0x3400...0x9FFF).contains(v)
                || (0xAC00...0xD7AF).contains(v) {
                ltrCount += 1
                if firstStrongRTL == nil { firstStrongRTL = false }
            }
        }
        guard rtlCount > 0 else { return false }
        if ltrCount == 0 { return true }
        if firstStrongRTL == true { return true }
        return rtlCount > (ltrCount * 2)
    }

    /// Returns true when multi-line text contains both RTL and LTR paragraphs that benefit
    /// from per-paragraph natural writing direction.
    public static func hasMixedDirectionParagraphs(_ text: String) -> Bool {
        guard text.contains("\n") else { return false }
        var sawRTL = false
        var sawLTR = false
        var checked = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if prefersRightToLeft(trimmed) {
                sawRTL = true
            } else {
                sawLTR = true
            }
            if sawRTL && sawLTR { return true }
            checked += 1
            if checked >= 40 { break }
        }
        return false
    }

    /// Returns extra line spacing for tall scripts (Arabic/Persian, Thai, Devanagari, Vietnamese stacked diacritics, Ethiopic)
    /// so compact clip cards never clip tall ascenders or diacritical marks.
    public static func recommendedLineSpacing(for text: String) -> CGFloat {
        for scalar in text.unicodeScalars.prefix(120) {
            let v = scalar.value
            if (0x0600...0x06FF).contains(v) // Arabic / Persian / Urdu
                || (0x0900...0x097F).contains(v) // Devanagari
                || (0x0E00...0x0E7F).contains(v) // Thai
                || (0x1200...0x137F).contains(v) // Ethiopic
                || (0x1EA0...0x1EFF).contains(v) { // Vietnamese stacked diacritics
                return 3.0
            }
        }
        return 1.5
    }

    /// Resolves the best Vazirmatn PostScript name for the requested weight.
    private static func vazirmatnPostScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black:
            return "Vazirmatn-Bold"
        case .semibold:
            return "Vazirmatn-SemiBold"
        case .medium:
            return "Vazirmatn-Medium"
        default:
            return "Vazirmatn-Regular"
        }
    }

    private static func nsWeight(for weight: Font.Weight) -> NSFont.Weight {
        switch weight {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }

    /// Builds a CoreText-cascaded NSFont: SF Pro for Latin + Vazirmatn for Persian/Arabic/Urdu.
    /// Falls back gracefully if Vazirmatn is not installed on the current system.
    public static func cascadedNSFont(size: CGFloat, weight: Font.Weight = .regular, monospaced: Bool = false) -> NSFont {
        registerBundledFonts()
        let baseFont: NSFont = monospaced
            ? NSFont.monospacedSystemFont(ofSize: size, weight: nsWeight(for: weight))
            : NSFont.systemFont(ofSize: size, weight: nsWeight(for: weight))

        let preferredNames = [
            vazirmatnPostScriptName(for: weight),
            "Vazirmatn-Regular",
            "Vazirmatn"
        ]

        var cascadeDescriptors: [NSFontDescriptor] = []
        for name in preferredNames {
            if NSFont(name: name, size: size) != nil {
                cascadeDescriptors.append(NSFontDescriptor(name: name, size: size))
                break
            }
        }

        // Also check family name fallback in case variable font is installed as "Vazirmatn"
        if cascadeDescriptors.isEmpty {
            let familyDescriptor = NSFontDescriptor(fontAttributes: [.family: "Vazirmatn"])
            if NSFont(descriptor: familyDescriptor, size: size) != nil {
                cascadeDescriptors.append(familyDescriptor)
            }
        }

        guard !cascadeDescriptors.isEmpty else { return baseFont }

        let cascadedDescriptor = baseFont.fontDescriptor.addingAttributes([
            .cascadeList: cascadeDescriptors
        ])
        return NSFont(descriptor: cascadedDescriptor, size: size) ?? baseFont
    }

    /// Returns a SwiftUI `Font` using SF Pro + Vazirmatn cascade (or direct Vazirmatn for pure Persian/Arabic/Urdu).
    public static func font(
        for text: String? = nil,
        size: CGFloat,
        weight: Font.Weight = .regular,
        monospaced: Bool = false
    ) -> Font {
        registerBundledFonts()
        if let text, containsArabicScript(text), !monospaced {
            let nsFont = cascadedNSFont(size: size, weight: weight, monospaced: false)
            return Font(nsFont)
        }
        return .system(size: size, weight: weight, design: monospaced ? .monospaced : .default)
    }
}

/// Accessible, scalable typography tokens using native SF Pro, SF Mono, and Vazirmatn cascade for Persian/Arabic/Urdu.
public enum TypographyTokens {
    public static func panelTitle(scale: CGFloat = 1.0) -> Font {
        Font(BilingualFontEngine.cascadedNSFont(size: 14.5 * scale, weight: .semibold))
    }

    public static func cardBody(scale: CGFloat = 1.0, text: String? = nil) -> Font {
        BilingualFontEngine.font(for: text, size: 13 * scale, weight: .regular)
    }

    public static func codeSnippet(scale: CGFloat = 1.0) -> Font {
        Font(BilingualFontEngine.cascadedNSFont(size: 12 * scale, weight: .regular, monospaced: true))
    }

    public static func metadata(scale: CGFloat = 1.0) -> Font {
        .system(size: 11 * scale, weight: .medium, design: .default).monospacedDigit()
    }
}

public extension View {
    /// Applies non-aggressive, double-inversion-free BiDi alignment and writing direction.
    /// In SwiftUI, `.environment(\.layoutDirection, .rightToLeft)` flips `.leading` to the right edge;
    /// placing `.frame(..., alignment: .leading)` inside that environment guarantees both single-line
    /// and multi-line RTL text align naturally right without flipping surrounding UI chrome.
    @ViewBuilder
    func bilingualTextLayout(isRTL: Bool, expandWidth: Bool = true) -> some View {
        if expandWidth {
            self
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
        } else {
            self
                .multilineTextAlignment(.leading)
                .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
        }
    }
}

/// Renders plain prose with natural per-paragraph BiDi direction when multi-line text mixes
/// RTL (Persian/Arabic/Hebrew) and LTR (English/URLs) paragraphs, falling back to a single
/// zero-overhead `Text` for single-direction or very long (>80 paragraph) content.
public struct BilingualParagraphsView: View {
    public let text: String
    public let font: Font
    public let color: Color
    public let lineSpacing: CGFloat
    public let forceLTR: Bool
    public let textSelectionEnabled: Bool

    public init(
        text: String,
        font: Font,
        color: Color,
        lineSpacing: CGFloat? = nil,
        forceLTR: Bool = false,
        textSelectionEnabled: Bool = false
    ) {
        self.text = text
        self.font = font
        self.color = color
        self.lineSpacing = lineSpacing ?? BilingualFontEngine.recommendedLineSpacing(for: text)
        self.forceLTR = forceLTR
        self.textSelectionEnabled = textSelectionEnabled
    }

    public var body: some View {
        if !forceLTR && BilingualFontEngine.hasMixedDirectionParagraphs(text) {
            let lines = text.components(separatedBy: "\n")
            if lines.count <= 80 {
                VStack(alignment: .leading, spacing: max(2, lineSpacing * 0.75)) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        if line.trimmingCharacters(in: .whitespaces).isEmpty {
                            Color.clear.frame(height: 6)
                        } else {
                            let lineRTL = BilingualFontEngine.prefersRightToLeft(line)
                            styledText(line, isRTL: lineRTL)
                        }
                    }
                }
            } else {
                styledText(text, isRTL: BilingualFontEngine.prefersRightToLeft(text))
            }
        } else {
            let isRTL = !forceLTR && BilingualFontEngine.prefersRightToLeft(text)
            styledText(text, isRTL: isRTL)
        }
    }

    @ViewBuilder
    private func styledText(_ value: String, isRTL: Bool) -> some View {
        if textSelectionEnabled {
            Text(value)
                .font(font)
                .foregroundStyle(color)
                .lineSpacing(lineSpacing)
                .bilingualTextLayout(isRTL: isRTL)
                .textSelection(.enabled)
        } else {
            Text(value)
                .font(font)
                .foregroundStyle(color)
                .lineSpacing(lineSpacing)
                .bilingualTextLayout(isRTL: isRTL)
        }
    }
}
