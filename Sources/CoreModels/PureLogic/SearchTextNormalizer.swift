import Foundation
import NaturalLanguage

/// High-precision universal multilingual search normalizer, script detector, and digit unifier.
/// Supports:
/// - Canonical NFC normalization & Fullwidth-to-Halfwidth conversion (CJK/Japanese/Korean)
/// - Locale-independent Latin diacritic & ligature folding (French, Spanish, German ß->ss, Nordic æ/ø, Polish ł, Turkish İ/ı)
/// - Persian / Arabic letter unification (ي/ى/ئ->ی, ك->ک, ة/ۀ->ه, أ/إ/آ/ٱ->ا, ؤ->و) & harakat/ZWNJ handling
/// - Universal world decimal digit normalization (Persian, Arabic-Indic, Devanagari, Bengali, Thai, CJK fullwidth -> ASCII 0-9)
/// - On-device `NLTokenizer` word segmentation for unsegmented scripts (Chinese, Japanese, Thai, Lao, Khmer, Myanmar)
public enum SearchTextNormalizer {
    private static let scalarMap: [UnicodeScalar: UnicodeScalar] = [
        // Arabic -> Persian letters
        "ي": "ی",
        "ى": "ی",
        "ئ": "ی",
        "ك": "ک",
        "ة": "ه",
        "ۀ": "ه",
        "أ": "ا",
        "إ": "ا",
        "آ": "ا",
        "ٱ": "ا",
        "ؤ": "و",
        // Extended Latin single-scalar fallbacks not decomposed by diacritic folding
        "ø": "o",
        "ł": "l",
        "đ": "d",
        "ı": "i"
    ]

    private static let multiCharFoldMap: [UnicodeScalar: String] = [
        "ß": "ss",
        "æ": "ae",
        "œ": "oe"
    ]

    /// Converts all Unicode decimal digits worldwide (Persian ۰-۹, Arabic ٠-٩, Devanagari ०-९,
    /// Bengali ০-৯, Thai ๐-๙, CJK fullwidth ０-９, etc.) to ASCII `0-9` while preserving all other scalars.
    public static func normalizeDigitsToASCII(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            if scalar.value >= 0x0030 && scalar.value <= 0x0039 {
                scalars.append(scalar)
            } else if scalar.properties.numericType == .decimal,
                      let numeric = scalar.properties.numericValue,
                      numeric >= 0, numeric <= 9 {
                let digit = UInt32(numeric)
                if let ascii = UnicodeScalar(0x0030 + digit) {
                    scalars.append(ascii)
                    continue
                }
                scalars.append(scalar)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Returns true if the scalar belongs to any Right-to-Left script (Arabic, Persian, Urdu, Hebrew, Syriac, Thaana, N'Ko, Adlam).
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

    /// Returns true if the scalar belongs to a CJK ideographic / Kana / Hangul block.
    public static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x3040...0x30FF).contains(v) // Hiragana & Katakana
            || (0x3400...0x4DBF).contains(v) // CJK Extension A
            || (0x4E00...0x9FFF).contains(v) // CJK Unified Ideographs
            || (0xAC00...0xD7AF).contains(v) // Hangul Syllables
            || (0xF900...0xFAFF).contains(v) // CJK Compatibility Ideographs
            || (0x20000...0x2A6DF).contains(v) // CJK Extension B
    }

    /// Returns true if the string contains an unsegmented script (CJK, Thai, Lao, Khmer, Myanmar)
    /// that requires `NLTokenizer` rather than whitespace splitting.
    public static func containsUnsegmentedScript(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if isCJKScalar(scalar)
                || (0x0E00...0x0E7F).contains(v) // Thai
                || (0x0E80...0x0EFF).contains(v) // Lao
                || (0x1780...0x17FF).contains(v) // Khmer
                || (0x1000...0x109F).contains(v) { // Myanmar
                return true
            }
        }
        return false
    }

    /// Detects natural reading direction using Unicode UAX #9 First-Strong inspection with
    /// non-aggressive mixed-script handling:
    /// - If a paragraph starts with an RTL strong character (ignoring leading digits/punctuation),
    ///   it stays RTL even when embedding long English URLs or technical terms.
    /// - If it starts with an LTR token (e.g. a brand/acronym like "macOS ..."), it only flips to RTL
    ///   when RTL characters clearly dominate (> 2x LTR), keeping English sentences quoting a Persian word LTR.
    public static func prefersRightToLeft(_ text: String) -> Bool {
        var rtlCount = 0
        var ltrCount = 0
        var firstStrongRTL: Bool?
        for scalar in text.unicodeScalars.prefix(240) {
            if isRTLScalar(scalar) {
                rtlCount += 1
                if firstStrongRTL == nil { firstStrongRTL = true }
            } else if scalar.properties.isAlphabetic || isCJKScalar(scalar) {
                ltrCount += 1
                if firstStrongRTL == nil { firstStrongRTL = false }
            }
        }
        guard rtlCount > 0 else { return false }
        if ltrCount == 0 { return true }
        if firstStrongRTL == true { return true }
        return rtlCount > (ltrCount * 2)
    }

    /// Detects the dominant natural language of `text` using `NLLanguageRecognizer`
    /// with refined Persian / Arabic / Urdu disambiguation.
    public static func detectLanguage(for text: String, minCharacters: Int = 4) -> NLLanguage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minCharacters else { return nil }
        let sample = String(trimmed.prefix(400))
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else {
            return nil
        }
        if dominant == .urdu || dominant == .arabic {
            let urduOnlyChars = CharacterSet(charactersIn: "ٹڈڑںےھۃ")
            let persianIndicators = CharacterSet(charactersIn: "پچژگیک\u{200C}")
            if sample.rangeOfCharacter(from: urduOnlyChars) == nil &&
               sample.rangeOfCharacter(from: persianIndicators) != nil {
                return .persian
            }
        }
        return dominant
    }

    /// Normalizes text at the UnicodeScalar level for universal multilingual search:
    /// fullwidth-to-halfwidth, NFC, locale-independent case & diacritic folding, European ligatures,
    /// Arabic/Persian unification, universal world digits -> ASCII, and ZWNJ soft spacing.
    public static func normalize(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }

        // Convert CJK/Japanese fullwidth Latin, digits, and halfwidth Katakana only when present
        var scriptNormalized = raw
        if scriptNormalized.unicodeScalars.contains(where: { $0.value >= 0xFF00 && $0.value <= 0xFFEF }) {
            scriptNormalized = scriptNormalized.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? scriptNormalized
        }
        // Katakana -> Hiragana unification is performed directly in the scalar loop below (preserves ー U+30FC identically)
        // Unify Traditional -> Simplified Chinese ideographs so 電腦 and 电脑 match seamlessly (zero cost for non-CJK)
        if scriptNormalized.unicodeScalars.contains(where: { ($0.value >= 0x4E00 && $0.value <= 0x9FFF) || ($0.value >= 0x3400 && $0.value <= 0x4DBF) }) {
            let tradToSimp = StringTransform(rawValue: "Traditional-Simplified")
            scriptNormalized = scriptNormalized.applyingTransform(tradToSimp, reverse: false) ?? scriptNormalized
        }

        // Canonical NFC + deterministic locale-independent case & diacritic folding (avoids Turkish/system locale drift)
        let nfc = scriptNormalized.precomposedStringWithCanonicalMapping
        let folded = nfc.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))

        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(folded.unicodeScalars.count)

        var lastWasSpace = false
        for scalar in folded.unicodeScalars {
            let v = scalar.value
            // Strip Arabic harakat/tashkeel & tatweel (ـ) and Hebrew niqqud (0x0591...0x05C7)
            if (v >= 0x064B && v <= 0x065F) || v == 0x0670 || v == 0x0640
                || (v >= 0x0591 && v <= 0x05BD) || v == 0x05BF || v == 0x05C1 || v == 0x05C2 || v == 0x05C7 {
                continue
            }
            // Treat ZWNJ (نیم‌فاصله) and zero-width characters as soft space separator
            if v == 0x200C || v == 0x200D || v == 0x200B || v == 0xFEFF {
                if !lastWasSpace {
                    scalars.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            if scalar.properties.isWhitespace {
                if !lastWasSpace {
                    scalars.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            lastWasSpace = false

            if v >= 0x30A1 && v <= 0x30F6, let hiragana = UnicodeScalar(v - 0x0060) {
                scalars.append(hiragana)
            } else if let multi = multiCharFoldMap[scalar] {
                scalars.append(contentsOf: multi.unicodeScalars)
            } else if let mapped = scalarMap[scalar] {
                scalars.append(mapped)
            } else if scalar.properties.numericType == .decimal,
                      let numeric = scalar.properties.numericValue,
                      numeric >= 0, numeric <= 9,
                      let ascii = UnicodeScalar(0x0030 + UInt32(numeric)) {
                scalars.append(ascii)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    private static let languageAliases: [String: String] = [
        "persian": "fa", "farsi": "fa",
        "chinese": "zh", "mandarin": "zh", "cantonese": "zh",
        "german": "de", "deutsch": "de",
        "spanish": "es", "espanol": "es",
        "french": "fr", "francais": "fr",
        "english": "en",
        "japanese": "ja", "nihongo": "ja",
        "korean": "ko",
        "arabic": "ar",
        "russian": "ru",
        "hebrew": "he",
        "turkish": "tr", "turkce": "tr",
        "portuguese": "pt",
        "italian": "it",
        "hindi": "hi",
        "thai": "th",
        "urdu": "ur",
        "dutch": "nl",
        "polish": "pl",
        "vietnamese": "vi",
        "greek": "el",
        "ukrainian": "uk",
        "swedish": "sv",
        "norwegian": "no",
        "danish": "da",
        "finnish": "fi",
        "czech": "cs",
        "romanian": "ro",
        "hungarian": "hu",
        "indonesian": "id",
        "malay": "ms",
        "bengali": "bn",
        "tamil": "ta",
        "telugu": "te"
    ]

    /// Extracts an optional `lang:XX` or `lang:persian` search filter token from a search query
    /// and returns the normalized 2-letter ISO 639-1 base code plus the remaining query text.
    public static func extractLanguageFilter(from rawQuery: String) -> (languageCode: String?, remainingQuery: String) {
        let parts = rawQuery.split(whereSeparator: { $0.isWhitespace })
        var detectedCode: String?
        var kept: [Substring] = []
        for part in parts {
            let lower = part.lowercased()
            if lower.hasPrefix("lang:"), lower.count >= 7 {
                let rawCode = String(lower.dropFirst(5))
                    .prefix(while: { $0.isASCII && $0.isLetter })
                let token = String(rawCode)
                if let aliased = languageAliases[token] {
                    detectedCode = aliased
                    continue
                } else if token.count == 2 {
                    detectedCode = token
                    continue
                } else if token.count > 2, let prefixMatch = languageAliases.first(where: { $0.key.hasPrefix(token) })?.value {
                    detectedCode = prefixMatch
                    continue
                } else if token.count >= 2 {
                    detectedCode = String(token.prefix(2))
                    continue
                }
            }
            kept.append(part)
        }
        return (detectedCode, kept.joined(separator: " "))
    }

    /// Generates an offline ASCII Latin transliteration for non-Latin scripts (CJK, Kana, Hangul,
    /// Cyrillic, Greek, Arabic/Persian, Hebrew, Devanagari, Thai) via `CFStringTransform` so
    /// cross-script searches like `moskva` -> `Москва` or `salam` -> `سلام` work without switching keyboards.
    public static func latinTransliteration(of raw: String, maxCharacters: Int = 1800) -> String? {
        guard !raw.isEmpty else { return nil }
        let hasNonLatin = raw.unicodeScalars.prefix(maxCharacters).contains { scalar in
            scalar.value > 0x024F && (scalar.properties.isAlphabetic || isCJKScalar(scalar) || isRTLScalar(scalar))
        }
        guard hasNonLatin else { return nil }

        let sample = String(raw.prefix(maxCharacters))
        guard let latin = sample.applyingTransform(.toLatin, reverse: false) else { return nil }
        let stripped = latin.applyingTransform(.stripCombiningMarks, reverse: false) ?? latin
        let cleaned = stripped
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars
            .map { ($0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType == .decimal)) ? Character($0) : " " }
        let collapsed = String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// Builds an FTS5-ready normalized search string that adds:
    /// 1. Normalized + compact ZWNJ-free text
    /// 2. `NLTokenizer` word boundaries for unsegmented scripts (Chinese, Japanese, Thai, Lao, Khmer, Myanmar)
    /// 3. Cross-script Latin transliteration tokens (e.g. `Москва` -> `moskva`)
    /// 4. An internal `__lang_XX` tag for instant `lang:XX` FTS5 filtering.
    public static func buildIndexableText(_ raw: String) -> String {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return "" }

        var parts: [String] = [normalized]
        let compact = normalized.replacingOccurrences(of: " ", with: "")
        if compact != normalized {
            parts.append(compact)
        }

        if containsUnsegmentedScript(normalized) {
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = normalized
            var segmented: [String] = []
            tokenizer.enumerateTokens(in: normalized.startIndex..<normalized.endIndex) { range, _ in
                let tok = String(normalized[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tok.isEmpty {
                    segmented.append(tok)
                }
                return true
            }
            if !segmented.isEmpty {
                let joined = segmented.joined(separator: " ")
                if joined != normalized {
                    parts.append(joined)
                }
            }
        }

        if let transliterated = latinTransliteration(of: raw) {
            parts.append(transliterated)
            let compactTranslit = transliterated.replacingOccurrences(of: " ", with: "")
            if compactTranslit != transliterated && compactTranslit.count <= 80 {
                parts.append(compactTranslit)
            }
        }

        if let lang = detectLanguage(for: raw, minCharacters: 4) {
            let base = String(lang.rawValue.lowercased().prefix(2))
            if base.count == 2 {
                parts.append("__lang_\(base)")
            }
        }

        return parts.joined(separator: " ")
    }

    /// Returns a space-collapsed normalized string so "میخواهم" matches "می‌خواهم" and "می خواهم".
    public static func compact(_ raw: String) -> String {
        normalize(raw).replacingOccurrences(of: " ", with: "")
    }

    /// Multi-token multilingual matcher across title, preview, OCR text, source app name, and clip kind.
    /// Supports `lang:XX` filter tokens and cross-script Latin transliteration fallback.
    public static func matches(query: String, in item: ClipItem) -> Bool {
        let (langFilter, remainingQuery) = extractLanguageFilter(from: query)
        if let langFilter {
            let sample = [item.title ?? "", item.plainTextPreview, item.ocrText ?? ""]
                .joined(separator: " ")
            guard let detected = detectLanguage(for: sample, minCharacters: 4),
                  detected.rawValue.lowercased().hasPrefix(langFilter) else {
                return false
            }
        }

        let normalizedQuery = normalize(remainingQuery)
        guard !normalizedQuery.isEmpty else { return true }

        let fields = [
            item.title ?? "",
            item.plainTextPreview,
            item.ocrText ?? "",
            item.sourceAppName ?? "",
            item.kind.displayName
        ]
        let joinedFields = fields.joined(separator: " ")
        var combinedNormalized = normalize(joinedFields)
        if let translit = latinTransliteration(of: joinedFields) {
            combinedNormalized += " " + translit
        }
        let combinedCompact = combinedNormalized.replacingOccurrences(of: " ", with: "")

        let tokens = normalizedQuery.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return true }

        // 1. Multi-token AND match (both spaced and ZWNJ-collapsed compact form)
        let allTokensMatch = tokens.allSatisfy { token in
            combinedNormalized.contains(token) || combinedCompact.contains(token)
        }
        if allTokensMatch { return true }

        // 2. Full compact substring match (e.g. "میخواهم" vs "می‌خواهم" or "می خواهم")
        let compactQuery = normalizedQuery.replacingOccurrences(of: " ", with: "")
        if compactQuery.count >= 2 && combinedCompact.contains(compactQuery) {
            return true
        }

        // 3. Universal multilingual fuzzy fallback (Banded Damerau-Levenshtein + keyboard layout fallback)
        return FuzzySearchEngine.score(query: query, in: item) != nil
    }
}
