import AppKit
import Foundation
import CoreModels

/// 100% Offline native macOS spelling fixer powered by `AppKit.NSSpellChecker`.
/// Detects the clip's language first, skips scripts without an installed macOS dictionary
/// (e.g. Persian, Japanese, Chinese) so non-English text is never mangled by an English dictionary,
/// and carefully skips URLs, code identifiers (camelCase / snake_case), digits, and ALL_CAPS acronyms.
@MainActor
public enum NativeSpellFixer {
    public struct SpellFixResult: Equatable, Sendable {
        public let correctedText: String
        public let fixCount: Int

        public init(correctedText: String, fixCount: Int) {
            self.correctedText = correctedText
            self.fixCount = fixCount
        }
    }

    public static func fixSpelling(in text: String) -> SpellFixResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return SpellFixResult(correctedText: text, fixCount: 0)
        }

        let checker = NSSpellChecker.shared
        let resolvedLanguage = resolveSpellLanguage(for: text, availableLanguages: checker.availableLanguages)
        if case .unsupported = resolvedLanguage {
            return SpellFixResult(correctedText: text, fixCount: 0)
        }
        let targetLanguage: String? = if case .supported(let code) = resolvedLanguage { code } else { nil }

        let nsText = text as NSString
        let totalLength = nsText.length
        let tag = NSSpellChecker.uniqueSpellDocumentTag()
        defer { checker.closeSpellDocument(withTag: tag) }

        var replacements: [(range: NSRange, replacement: String)] = []
        var offset = 0
        var iterations = 0

        while offset < totalLength && iterations < 250 {
            iterations += 1
            let misspelledRange = checker.checkSpelling(
                of: text,
                startingAt: offset,
                language: targetLanguage,
                wrap: false,
                inSpellDocumentWithTag: tag,
                wordCount: nil
            )
            guard misspelledRange.location != NSNotFound, misspelledRange.length > 0 else {
                break
            }

            let word = nsText.substring(with: misspelledRange)
            if !shouldSkipToken(word, in: nsText, range: misspelledRange),
               let guesses = checker.guesses(forWordRange: misspelledRange, in: text, language: targetLanguage, inSpellDocumentWithTag: tag),
               let bestGuess = guesses.first,
               bestGuess != word {
                replacements.append((misspelledRange, bestGuess))
            }

            offset = misspelledRange.location + misspelledRange.length
        }

        guard !replacements.isEmpty else {
            return SpellFixResult(correctedText: text, fixCount: 0)
        }

        let mutable = NSMutableString(string: text)
        for item in replacements.reversed() {
            mutable.replaceCharacters(in: item.range, with: item.replacement)
        }
        return SpellFixResult(correctedText: mutable as String, fixCount: replacements.count)
    }

    /// Cooperative async variant that yields between chunks so long texts never hitch 120Hz UI animations.
    public static func fixSpellingAsync(in text: String) async -> SpellFixResult {
        let paragraphs = text.components(separatedBy: "\n")
        guard paragraphs.count > 4 || text.count > 1_200 else {
            return fixSpelling(in: text)
        }
        var fixedParagraphs: [String] = []
        fixedParagraphs.reserveCapacity(paragraphs.count)
        var totalFixes = 0
        for (idx, para) in paragraphs.enumerated() {
            let res = fixSpelling(in: para)
            fixedParagraphs.append(res.correctedText)
            totalFixes += res.fixCount
            if idx % 3 == 2 {
                await Task.yield()
            }
        }
        return SpellFixResult(correctedText: fixedParagraphs.joined(separator: "\n"), fixCount: totalFixes)
    }

    private enum SpellLanguageResolution {
        case supported(String)
        case automatic
        case unsupported
    }

    private static func resolveSpellLanguage(for text: String, availableLanguages: [String]) -> SpellLanguageResolution {
        guard let detected = SearchTextNormalizer.detectLanguage(for: text, minCharacters: 8) else {
            return .automatic
        }
        let raw = detected.rawValue.lowercased()
        let base = String(raw.prefix(while: { $0 != "-" && $0 != "_" }))
        if let exact = availableLanguages.first(where: { $0.lowercased().replacingOccurrences(of: "_", with: "-") == raw }) {
            return .supported(exact)
        }
        if let prefixMatch = availableLanguages.first(where: {
            let normalized = $0.lowercased().replacingOccurrences(of: "_", with: "-")
            return normalized == base || normalized.hasPrefix(base + "-")
        }) {
            return .supported(prefixMatch)
        }
        return .unsupported
    }

    private static func shouldSkipToken(_ word: String, in fullText: NSString, range: NSRange) -> Bool {
        if word.count <= 2 { return true }
        // Skip tokens containing digits, underscores, slashes, @, or dots (emails/URLs/code)
        if word.rangeOfCharacter(from: CharacterSet.decimalDigits.union(CharacterSet(charactersIn: "_/@.:#"))) != nil {
            return true
        }
        // Skip ALL_CAPS acronyms (e.g., API, JSON, macOS HTTP)
        if word == word.uppercased() && word != word.lowercased() {
            return true
        }
        // Skip camelCase / PascalCase identifiers (internal uppercase after index 0)
        let tail = word.dropFirst()
        if tail.contains(where: { $0.isUppercase }) {
            return true
        }
        // Skip words immediately preceded by '/', '@', '#', or '.' (URLs, handles, hashtags, member access)
        if range.location > 0 {
            let prevChar = fullText.substring(with: NSRange(location: range.location - 1, length: 1))
            if ["/", "@", "#", ".", "\\"].contains(prevChar) {
                return true
            }
        }
        return false
    }
}
