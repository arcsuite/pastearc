import Foundation

/// Join styles for Multi-Clip Smart Merge / Queue Stitching.
public enum ClipMergeStyle: String, CaseIterable, Identifiable, Sendable {
    case newline
    case doubleNewline
    case bulletList
    case numberedList
    case commaSeparated
    case spaceSeparated

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .newline: "New Line"
        case .doubleNewline: "Paragraphs"
        case .bulletList: "Bullet List"
        case .numberedList: "Numbered List"
        case .commaSeparated: "Comma Separated"
        case .spaceSeparated: "Space Separated"
        }
    }

    public var symbolName: String {
        switch self {
        case .newline: "return"
        case .doubleNewline: "text.alignleft"
        case .bulletList: "list.bullet"
        case .numberedList: "list.number"
        case .commaSeparated: "textformat.abc.dottedunderline"
        case .spaceSeparated: "space"
        }
    }
}

/// Configuration for Multi-Clip Smart Merge (ordering, BiDi safety, and Persian punctuation).
public struct ClipMergeOptions: Sendable, Equatable {
    public var style: ClipMergeStyle
    public var reverseOrder: Bool
    public var isolateBiDi: Bool
    public var respectPersianComma: Bool

    public init(
        style: ClipMergeStyle,
        reverseOrder: Bool = false,
        isolateBiDi: Bool = true,
        respectPersianComma: Bool = true
    ) {
        self.style = style
        self.reverseOrder = reverseOrder
        self.isolateBiDi = isolateBiDi
        self.respectPersianComma = respectPersianComma
    }
}

/// Pure offline stitcher combining multiple clips into one clean, BiDi-safe formatted block.
public enum ClipMerger {
    public static func merge(_ texts: [String], style: ClipMergeStyle) -> String {
        merge(texts, options: ClipMergeOptions(style: style))
    }

    public static func merge(_ texts: [String], options: ClipMergeOptions) -> String {
        var cleaned = texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return "" }

        if options.reverseOrder {
            cleaned.reverse()
        }

        switch options.style {
        case .newline:
            return cleaned.joined(separator: "\n")

        case .doubleNewline:
            return cleaned.joined(separator: "\n\n")

        case .bulletList:
            return cleaned.map { formatListItem($0, prefix: "- ", continuationIndent: "  ") }
                .joined(separator: "\n")

        case .numberedList:
            return cleaned.enumerated().map { idx, text in
                formatListItem(text, prefix: "\(idx + 1). ", continuationIndent: "   ")
            }.joined(separator: "\n")

        case .commaSeparated:
            let prepared = options.isolateBiDi ? isolateMixedBiDiIfNeeded(cleaned) : cleaned
            let separator = (options.respectPersianComma && prefersPersianPunctuation(for: cleaned)) ? "، " : ", "
            return prepared.joined(separator: separator)

        case .spaceSeparated:
            let prepared = options.isolateBiDi ? isolateMixedBiDiIfNeeded(cleaned) : cleaned
            return prepared.joined(separator: " ")
        }
    }

    // MARK: - Formatting Helpers

    private static func formatListItem(_ text: String, prefix: String, continuationIndent: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        guard let firstRaw = lines.first else { return prefix + text }
        let firstCleaned = stripLeadingListMarker(firstRaw)
        if lines.count == 1 {
            return prefix + firstCleaned
        }
        let rest = lines.dropFirst().map { line -> String in
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            return trimmedLine.isEmpty ? "" : (continuationIndent + trimmedLine)
        }
        return ([prefix + firstCleaned] + rest).joined(separator: "\n")
    }

    /// Strips a single redundant bullet or numbered prefix (e.g. "- ", "• ", "* ", "1. ", "2) ")
    /// so merging already-listed items never produces "- - Item" or "1. 1. Item".
    private static func stripLeadingListMarker(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for bullet in ["- ", "• ", "* ", "– ", "— "] {
            if trimmed.hasPrefix(bullet) {
                return String(trimmed.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        // Strip leading "12. " or "12) "
        var idx = trimmed.startIndex
        var digitCount = 0
        while idx < trimmed.endIndex, trimmed[idx].isASCII, trimmed[idx].isNumber, digitCount < 4 {
            idx = trimmed.index(after: idx)
            digitCount += 1
        }
        if digitCount > 0, idx < trimmed.endIndex, (trimmed[idx] == "." || trimmed[idx] == ")") {
            let afterPunct = trimmed.index(after: idx)
            if afterPunct < trimmed.endIndex, trimmed[afterPunct] == " " {
                return String(trimmed[trimmed.index(after: afterPunct)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return trimmed
    }

    private static func containsRTLScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x0600...0x06FF).contains(v)
                || (0x0750...0x077F).contains(v)
                || (0x08A0...0x08FF).contains(v)
                || (0xFB50...0xFDFF).contains(v)
                || (0xFE70...0xFEFF).contains(v)
                || (0x0590...0x05FF).contains(v)
        }
    }

    private static func containsLTRLetter(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
        }
    }

    private static func prefersPersianPunctuation(for texts: [String]) -> Bool {
        var rtlCount = 0
        for text in texts where containsRTLScript(text) {
            rtlCount += 1
        }
        return rtlCount > 0 && rtlCount * 2 >= texts.count
    }

    /// When inline-joining mixed RTL and LTR clips, wraps each segment in Unicode FSI/PDI
    /// (`\u{2068}...\u{2069}`) so commas and spaces never jump visually across direction boundaries.
    private static func isolateMixedBiDiIfNeeded(_ texts: [String]) -> [String] {
        var hasRTL = false
        var hasLTR = false
        for text in texts {
            if containsRTLScript(text) { hasRTL = true }
            if containsLTRLetter(text) { hasLTR = true }
            if hasRTL && hasLTR { break }
        }
        guard hasRTL && hasLTR else { return texts }
        return texts.map { "\u{2068}\($0)\u{2069}" }
    }
}
