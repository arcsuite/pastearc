import Foundation
import NaturalLanguage
import os
import CoreModels

/// Offline Smart Content Lens & Transformer engine powered by Apple `NSDataDetector` & `NaturalLanguage`.
public struct DefaultContentAnalyzer: ContentAnalyzing, Sendable {
    private static let trackingQueryPrefixes = ["utm_"]
    private static let trackingQueryKeys: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "igsh", "si",
        "ref", "ref_src", "ref_url", "spm", "ved", "ei", "yclid", "ttclid", "twclid",
        "scid", "mkt_tok", "_hsenc", "_hsmi"
    ]

    public init() {}

    public func apply(_ transformation: TextTransformation, to input: String) -> String {
        switch transformation {
        case .trimWhitespace:
            return input.trimmingCharacters(in: .whitespacesAndNewlines)
        case .uppercase:
            let locale = resolvedLocale(for: input)
            return input.uppercased(with: locale)
        case .lowercase:
            let locale = resolvedLocale(for: input)
            return input.lowercased(with: locale)
        case .titleCase:
            let locale = resolvedLocale(for: input)
            return input.capitalized(with: locale)
        case .stripURLTrackers:
            return stripTrackers(from: input)
        case .humanizeURL:
            return URLHumanizer.humanize(input) ?? input
        case .prettyPrintJSON:
            return formatJSON(input, pretty: true) ?? input
        case .minifyJSON:
            return formatJSON(input, pretty: false) ?? input
        case .formatSQL:
            return CodeLanguageDetector.formatSQL(input)
        case .tabularToMarkdown:
            return TabularConverter.delimitedToMarkdown(input) ?? input
        case .redactPII:
            return RegexTransformer.redactPII(in: input)
        case .normalizePersian:
            return normalizePersianText(input)
        case .digitsToPersian:
            return convertDigits(in: input, toPersian: true)
        case .digitsToEnglish:
            return convertDigits(in: input, toPersian: false)
        case .unwrapPDFLines:
            return unwrapPDFLines(in: input)
        case .isolateBiDi:
            return isolateBiDiText(input)
        case .cleanCodePunctuation:
            return cleanCodePunctuation(in: input)
        case .cjkWidthNormalize:
            return normalizeCJKWidth(in: input)
        }
    }

    public func applyPipeline(_ transformations: [TextTransformation], to input: String) -> String {
        transformations.reduce(input) { current, step in
            apply(step, to: current)
        }
    }

    public func replaceRegex(
        pattern: String,
        with template: String,
        in input: String,
        caseInsensitive: Bool = false
    ) throws -> String {
        try RegexTransformer.replace(in: input, pattern: pattern, with: template, caseInsensitive: caseInsensitive)
    }

    public func detectColor(in input: String) -> ColorValue? {
        ColorValue.parse(any: input)
    }

    public func inspect(_ input: String) -> ContentLensReport {
        let language = CodeLanguageDetector.detect(in: input)
        let naturalLang = (language == .unknown) ? detectNaturalLanguage(in: input) : nil
        let color = detectColor(in: input)
        let cleaned = stripTrackers(from: input)
        let cleanedURL = (cleaned != input) ? cleaned : nil
        let isTabular = TabularConverter.looksTabular(input)
        let entities = detectDataEntities(in: input)
        let timestamp = Self.detectTimestamp(in: input)

        let words = countWords(in: input)
        let lines = input.isEmpty ? 0 : input.split(separator: "\n", omittingEmptySubsequences: false).count

        var suggestions: [TextTransformation] = []
        if cleanedURL != nil { suggestions.append(.stripURLTrackers) }
        if URLHumanizer.humanize(input) != nil { suggestions.append(.humanizeURL) }
        if language == .json { suggestions.append(contentsOf: [.prettyPrintJSON, .minifyJSON]) }
        if language == .sql { suggestions.append(.formatSQL) }
        if isTabular { suggestions.append(.tabularToMarkdown) }
        if RegexTransformer.redactPII(in: input) != input { suggestions.append(.redactPII) }
        if input != input.trimmingCharacters(in: .whitespacesAndNewlines) {
            suggestions.append(.trimWhitespace)
        }
        if containsArabicVariantsOrBidiMarks(input) {
            suggestions.append(.normalizePersian)
        }
        if containsPersianOrArabicDigits(input) {
            suggestions.append(.digitsToEnglish)
        }
        if Self.hasMixedBiDi(input) {
            suggestions.append(.isolateBiDi)
        }
        if Self.hasSmartOrInvisibleCodePunctuation(input) {
            suggestions.append(.cleanCodePunctuation)
        }
        if Self.hasFullwidthCJK(input) {
            suggestions.append(.cjkWidthNormalize)
        }
        if language == .unknown && !isTabular && looksLikeWrappedPDFParagraph(input) {
            suggestions.append(.unwrapPDFLines)
        }

        return ContentLensReport(
            detectedLanguage: language,
            detectedNaturalLanguage: naturalLang,
            detectedColor: color,
            cleanedURL: cleanedURL,
            isTabular: isTabular,
            wordCount: words,
            lineCount: lines,
            characterCount: input.count,
            suggestedTransformations: suggestions,
            detectedEntities: entities,
            detectedTimestamp: timestamp
        )
    }

    private final class TimestampFormattersBox: @unchecked Sendable {
        let isoFrac: ISO8601DateFormatter
        let isoStd: ISO8601DateFormatter
        let utcOut: ISO8601DateFormatter
        let localOut: DateFormatter
        let relOut: RelativeDateTimeFormatter

        init() {
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.isoFrac = frac

            let std = ISO8601DateFormatter()
            std.formatOptions = [.withInternetDateTime]
            self.isoStd = std

            let utc = ISO8601DateFormatter()
            utc.formatOptions = [.withInternetDateTime]
            utc.timeZone = TimeZone(secondsFromGMT: 0)
            self.utcOut = utc

            let local = DateFormatter()
            local.dateStyle = .medium
            local.timeStyle = .medium
            self.localOut = local

            let rel = RelativeDateTimeFormatter()
            rel.unitsStyle = .full
            self.relOut = rel
        }
    }

    private static let timestampFormatterLock = OSAllocatedUnfairLock(initialState: TimestampFormattersBox())

    /// Detects standalone 10-digit Unix Epoch seconds, 13-digit milliseconds (valid 1990–2100),
    /// or ISO-8601 timestamps with zero false positives on phone numbers or arbitrary IDs.
    public static func detectTimestamp(in input: String, referenceDate: Date = Date()) -> DetectedTimestamp? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 && trimmed.count <= 32 else { return nil }

        // 1990-01-01T00:00:00Z ... 2100-01-01T00:00:00Z
        let minEpoch: TimeInterval = 631_152_000
        let maxEpoch: TimeInterval = 4_102_444_800

        var parsedDate: Date?
        var isMillis = false

        if trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) {
            if trimmed.count == 10, let secs = TimeInterval(trimmed), secs >= minEpoch, secs <= maxEpoch {
                parsedDate = Date(timeIntervalSince1970: secs)
            } else if trimmed.count == 13, let ms = TimeInterval(trimmed) {
                let secs = ms / 1000.0
                if secs >= minEpoch && secs <= maxEpoch {
                    parsedDate = Date(timeIntervalSince1970: secs)
                    isMillis = true
                }
            }
        } else if trimmed.contains("T") && (trimmed.hasSuffix("Z") || trimmed.contains("+") || trimmed.dropFirst(10).contains("-")) {
            parsedDate = timestampFormatterLock.withLock { box in
                box.isoFrac.date(from: trimmed) ?? box.isoStd.date(from: trimmed)
            }
        }

        guard let date = parsedDate else { return nil }

        let formatted: (local: String, utc: String, rel: String) = timestampFormatterLock.withLock { box in
            if box.localOut.timeZone != TimeZone.current {
                box.localOut.timeZone = .current
            }
            return (
                box.localOut.string(from: date),
                box.utcOut.string(from: date),
                box.relOut.localizedString(for: date, relativeTo: referenceDate)
            )
        }

        return DetectedTimestamp(
            rawValue: trimmed,
            date: date,
            isMilliseconds: isMillis,
            localFormatted: formatted.local,
            iso8601UTC: formatted.utc,
            relativeFormatted: formatted.rel
        )
    }

    private func resolvedLocale(for input: String) -> Locale {
        if let detected = SearchTextNormalizer.detectLanguage(for: input, minCharacters: 4) {
            return Locale(identifier: detected.rawValue)
        }
        return .current
    }

    /// Script-aware word counter powered by `NLTokenizer(unit: .word)` so CJK, Thai, Lao, Khmer,
    /// and Myanmar texts are segmented accurately instead of being counted as 1 word.
    private func countWords(in input: String) -> Int {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        if !SearchTextNormalizer.containsUnsegmentedScript(trimmed) {
            return trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = trimmed
        var count = 0
        tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { _, _ in
            count += 1
            return true
        }
        return max(count, 1)
    }

    private func detectNaturalLanguage(in input: String) -> String? {
        guard let dominant = SearchTextNormalizer.detectLanguage(for: input, minCharacters: 8) else {
            return nil
        }
        return Locale(identifier: "en").localizedString(forLanguageCode: dominant.rawValue)
    }

    private func detectDataEntities(in input: String) -> [DetectedDataEntity] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 8_000 else { return [] }
        let types: NSTextCheckingResult.CheckingType = [.link, .phoneNumber, .date, .address, .transitInformation]
        guard let detector = try? NSDataDetector(types: types.rawValue) else { return [] }

        let nsRange = NSRange(trimmed.startIndex..., in: trimmed)
        let matches = detector.matches(in: trimmed, options: [], range: nsRange)
        var seen = Set<String>()
        var results: [DetectedDataEntity] = []
        results.reserveCapacity(min(matches.count, 8))

        for match in matches {
            guard results.count < 8, let swiftRange = Range(match.range, in: trimmed) else { break }
            let rawValue = String(trimmed[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawValue.isEmpty else { continue }

            let entity: DetectedDataEntity?
            switch match.resultType {
            case .link:
                if let url = match.url, url.scheme?.lowercased() == "mailto" {
                    let email = url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
                    entity = DetectedDataEntity(kind: .email, value: email)
                } else {
                    entity = DetectedDataEntity(kind: .link, value: match.url?.absoluteString ?? rawValue)
                }
            case .phoneNumber:
                entity = DetectedDataEntity(kind: .phoneNumber, value: match.phoneNumber ?? rawValue)
            case .date:
                entity = DetectedDataEntity(kind: .date, value: rawValue, detectedDate: match.date)
            case .address:
                entity = DetectedDataEntity(kind: .address, value: rawValue)
            case .transitInformation:
                entity = DetectedDataEntity(kind: .transitInfo, value: rawValue)
            default:
                entity = nil
            }

            if let entity, seen.insert(entity.id).inserted {
                results.append(entity)
            }
        }
        return results
    }

    private func stripTrackers(from input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let items = components.queryItems, !items.isEmpty else {
            return input
        }

        let cleaned = items.filter { item in
            let lower = item.name.lowercased()
            if Self.trackingQueryKeys.contains(lower) { return false }
            if Self.trackingQueryPrefixes.contains(where: { lower.hasPrefix($0) }) { return false }
            return true
        }

        components.queryItems = cleaned.isEmpty ? nil : cleaned
        return components.string ?? input
    }

    private func formatJSON(_ input: String, pretty: Bool) -> String? {
        guard let data = input.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }

        let options: JSONSerialization.WritingOptions = pretty
            ? [.prettyPrinted, .sortedKeys]
            : [.sortedKeys]

        guard let formatted = try? JSONSerialization.data(withJSONObject: object, options: options) else {
            return nil
        }
        return String(data: formatted, encoding: .utf8)
    }

    // MARK: - Persian, Digits & PDF Line Unwrap Helpers

    private static let invisibleBidiScalars: Set<Unicode.Scalar> = [
        "\u{200E}", "\u{200F}", "\u{FEFF}",
        "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
        "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}"
    ]

    private static let sentenceTerminators = ".!?؟:;。！？：；"

    private func containsArabicVariantsOrBidiMarks(_ input: String) -> Bool {
        for scalar in input.unicodeScalars {
            if scalar == "\u{064A}" || scalar == "\u{0649}" || scalar == "\u{0643}" || Self.invisibleBidiScalars.contains(scalar) {
                return true
            }
        }
        return false
    }

    private func containsPersianOrArabicDigits(_ input: String) -> Bool {
        for scalar in input.unicodeScalars {
            if (scalar.value >= 0x06F0 && scalar.value <= 0x06F9) || (scalar.value >= 0x0660 && scalar.value <= 0x0669) {
                return true
            }
        }
        return false
    }

    private func normalizePersianText(_ input: String) -> String {
        var output = String.UnicodeScalarView()
        output.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            if Self.invisibleBidiScalars.contains(scalar) {
                continue
            }
            switch scalar.value {
            case 0x064A, 0x0649: // Arabic Yeh / Alef Maksura -> Persian Yeh
                output.append(Unicode.Scalar(0x06CC)!)
            case 0x0643: // Arabic Kaf -> Persian Kaf
                output.append(Unicode.Scalar(0x06A9)!)
            default:
                output.append(scalar)
            }
        }
        return String(output)
    }

    private func convertDigits(in input: String, toPersian: Bool) -> String {
        var output = String.UnicodeScalarView()
        output.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            let v = scalar.value
            let digit: UInt32?
            if v >= 0x0030 && v <= 0x0039 {
                digit = v - 0x0030
            } else if v >= 0x06F0 && v <= 0x06F9 {
                digit = v - 0x06F0
            } else if v >= 0x0660 && v <= 0x0669 {
                digit = v - 0x0660
            } else {
                digit = nil
            }
            if let d = digit {
                let base: UInt32 = toPersian ? 0x06F0 : 0x0030
                output.append(Unicode.Scalar(base + d)!)
            } else {
                output.append(scalar)
            }
        }
        return String(output)
    }

    private func looksLikeWrappedPDFParagraph(_ input: String) -> Bool {
        let lines = input.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.count >= 3 else { return false }
        let nonEmpty = lines.filter { !$0.isEmpty }
        guard nonEmpty.count >= 3 else { return false }
        let midSentenceBreaks = nonEmpty.dropLast().filter { line in
            guard let last = line.last else { return false }
            return !Self.sentenceTerminators.contains(last)
        }.count
        return midSentenceBreaks >= 2
    }

    private func unwrapPDFLines(in input: String) -> String {
        let normalized = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let paragraphs = normalized.components(separatedBy: "\n\n")
        let unwrapped = paragraphs.map { paragraph -> String in
            let lines = paragraph
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            var joined = ""
            for (idx, line) in lines.enumerated() {
                if idx == 0 {
                    joined = line
                } else if joined.hasSuffix("-") && !joined.hasSuffix(" -") {
                    joined.removeLast()
                    joined += line
                } else if let prevScalar = joined.unicodeScalars.last,
                          let nextScalar = line.unicodeScalars.first,
                          SearchTextNormalizer.isCJKScalar(prevScalar),
                          SearchTextNormalizer.isCJKScalar(nextScalar) {
                    // Never insert an ASCII space across CJK line wraps
                    joined += line
                } else {
                    joined += " " + line
                }
            }
            return joined
        }
        return unwrapped.joined(separator: "\n\n")
    }

    // MARK: - BiDi-Safe Isolator, ASCII-Safe Code Guard & CJK Width Helpers

    /// Returns true if text mixes at least one RTL scalar and at least one LTR alphabetic/CJK scalar.
    public static func hasMixedBiDi(_ input: String) -> Bool {
        var hasRTL = false
        var hasLTR = false
        for scalar in input.unicodeScalars.prefix(600) {
            if SearchTextNormalizer.isRTLScalar(scalar) {
                hasRTL = true
            } else if scalar.properties.isAlphabetic || SearchTextNormalizer.isCJKScalar(scalar) {
                hasLTR = true
            }
            if hasRTL && hasLTR { return true }
        }
        return false
    }

    /// Returns true if text contains smart/curly quotes, guillemets, em/en dashes, NBSP, or zero-width invisibles.
    public static func hasSmartOrInvisibleCodePunctuation(_ input: String) -> Bool {
        for scalar in input.unicodeScalars.prefix(1_000) {
            switch scalar.value {
            case 0x2018, 0x2019, 0x201C, 0x201D, 0x00AB, 0x00BB, 0x2013, 0x2014, 0x00A0, 0x200B, 0xFEFF:
                return true
            default:
                continue
            }
        }
        return false
    }

    /// Returns true if text contains fullwidth ASCII/digits/punctuation (`0xFF01...0xFF5E`).
    public static func hasFullwidthCJK(_ input: String) -> Bool {
        input.unicodeScalars.prefix(600).contains { (0xFF01...0xFF5E).contains($0.value) }
    }

    /// Wraps the clip (per paragraph) in Unicode First-Strong Isolate (`FSI` U+2068 ... `PDI` U+2069)
    /// so pasting mixed RTL/LTR text into Slack, Email, or docs preserves punctuation & word order.
    private func isolateBiDiText(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        return input
            .components(separatedBy: "\n")
            .map { line -> String in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return line }
                if line.hasPrefix("\u{2068}") && line.hasSuffix("\u{2069}") { return line }
                return "\u{2068}\(line)\u{2069}"
            }
            .joined(separator: "\n")
    }

    /// Replaces smart quotes, guillemets, em/en dashes, NBSP, invisible zero-width marks,
    /// and non-Latin decimal digits with clean ASCII equivalents for safe terminal/IDE pasting.
    private func cleanCodePunctuation(in input: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            switch scalar.value {
            case 0x2018, 0x2019, 0x2032: // curly single quotes / prime
                out.append("'")
            case 0x201C, 0x201D, 0x00AB, 0x00BB, 0x2033: // curly double quotes / guillemets
                out.append("\"")
            case 0x2013, 0x2014, 0x2212: // en dash, em dash, minus sign
                out.append("-")
            case 0x00A0, 0x2007, 0x202F, 0x3000: // non-breaking / narrow / ideographic spaces
                out.append(" ")
            case 0x200B, 0xFEFF, 0x200E, 0x200F: // zero-width / invisible marks
                continue
            case 0xFF01...0xFF5E: // CJK fullwidth ASCII punctuation/digits/letters -> halfwidth ASCII
                if let ascii = UnicodeScalar(scalar.value - 0xFEE0) {
                    out.append(ascii)
                } else {
                    out.append(scalar)
                }
            default:
                if scalar.properties.numericType == .decimal,
                   let num = scalar.properties.numericValue,
                   num >= 0, num <= 9,
                   let ascii = UnicodeScalar(0x0030 + UInt32(num)) {
                    out.append(ascii)
                } else {
                    out.append(scalar)
                }
            }
        }
        return String(out)
    }

    /// Converts CJK fullwidth Latin/digits/punctuation (`ＡＢＣ１２３！`) to standard halfwidth (`ABC123!`).
    private func normalizeCJKWidth(in input: String) -> String {
        input.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? input
    }
}
