import Foundation
import NaturalLanguage

/// High-precision, zero-dependency, Sendable multilingual fuzzy search engine.
/// Supports:
/// - Banded Optimal String Alignment (Damerau-Levenshtein) with early exit across all Unicode scripts
///   (substitution, insertion, deletion, and adjacent transposition)
/// - Multi-token scoring with script-aware tokenization (`NLTokenizer` for CJK/Thai/Lao/Khmer/Myanmar)
/// - Span-bounded intra-token subsequence matching (eliminating cross-paragraph false positives)
/// - Bidirectional Persian <-> English keyboard layout fallback (e.g. `sghl` -> `سلام`, `اثممخ` -> `hello`)
/// - Strict cooperative cancellation support for off-main-thread execution.
public enum FuzzySearchEngine {
    public struct ScoredClip: Sendable {
        public let item: ClipItem
        public let score: Double
    }

    // Standard macOS / ISIRI Persian <-> QWERTY English keyboard layout mapping
    private static let enToFaKeyMap: [Character: Character] = [
        "q": "ض", "w": "ص", "e": "ث", "r": "ق", "t": "ف", "y": "غ", "u": "ع", "i": "ه", "o": "خ", "p": "ح",
        "[": "ج", "]": "چ",
        "a": "ش", "s": "س", "d": "ی", "f": "ب", "g": "ل", "h": "ا", "j": "ت", "k": "ن", "l": "م", ";": "ک", "'": "گ",
        "z": "ظ", "x": "ط", "c": "ز", "v": "ر", "b": "ذ", "n": "د", "m": "پ", ",": "و"
    ]

    private static let faToEnKeyMap: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (en, fa) in enToFaKeyMap {
            map[fa] = en
        }
        map["ي"] = "d"
        map["ك"] = ";"
        map["آ"] = "h"
        map["أ"] = "h"
        map["إ"] = "h"
        map["ة"] = "i"
        return map
    }()

    // Standard Arabic (PC/Mac) <-> QWERTY English keyboard layout mapping
    private static let enToArKeyMap: [Character: String] = [
        "q": "ض", "w": "ص", "e": "ث", "r": "ق", "t": "ف", "y": "غ", "u": "ع", "i": "ه", "o": "خ", "p": "ح",
        "[": "ج", "]": "د",
        "a": "ش", "s": "س", "d": "ي", "f": "ب", "g": "ل", "h": "ا", "j": "ت", "k": "ن", "l": "م", ";": "ك", "'": "ط",
        "z": "ئ", "x": "ء", "c": "ؤ", "v": "ر", "b": "لا", "n": "ى", "m": "ة", ",": "و", ".": "ز", "/": "ظ"
    ]

    private static let arToEnKeyMap: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (en, ar) in enToArKeyMap where ar.count == 1 {
            if let ch = ar.first {
                map[ch] = en
            }
        }
        map["آ"] = "h"
        map["أ"] = "h"
        map["إ"] = "h"
        map["ی"] = "d"
        map["ک"] = ";"
        return map
    }()

    // Standard Russian (ЙЦУКЕН) <-> QWERTY English keyboard layout mapping
    private static let enToRuKeyMap: [Character: Character] = [
        "q": "й", "w": "ц", "e": "у", "r": "к", "t": "е", "y": "н", "u": "г", "i": "ш", "o": "щ", "p": "з",
        "[": "х", "]": "ъ",
        "a": "ф", "s": "ы", "d": "в", "f": "а", "g": "п", "h": "р", "j": "о", "k": "л", "l": "д", ";": "ж", "'": "э",
        "z": "я", "x": "ч", "c": "с", "v": "м", "b": "и", "n": "т", "m": "ь", ",": "б", ".": "ю"
    ]

    private static let ruToEnKeyMap: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (en, ru) in enToRuKeyMap {
            map[ru] = en
        }
        map["ё"] = "`"
        return map
    }()

    // Standard Hebrew <-> QWERTY English keyboard layout mapping
    private static let enToHeKeyMap: [Character: Character] = [
        "e": "ק", "r": "ר", "t": "א", "y": "ט", "u": "ו", "i": "ן", "o": "ם", "p": "פ",
        "a": "ש", "s": "ד", "d": "ג", "f": "כ", "g": "ע", "h": "י", "j": "ח", "k": "ל", "l": "ך", ";": "ף",
        "z": "ז", "x": "ס", "c": "ב", "v": "ה", "b": "נ", "n": "מ", "m": "צ", ",": "ת", ".": "ץ"
    ]

    private static let heToEnKeyMap: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (en, he) in enToHeKeyMap {
            map[he] = en
        }
        return map
    }()

    private enum LayoutTargetScript {
        case latin
        case arabicPersian
        case cyrillic
        case hebrew

        func matches(_ text: String) -> Bool {
            switch self {
            case .latin:
                return text.unicodeScalars.contains { ($0.value >= 0x41 && $0.value <= 0x7A) }
            case .arabicPersian:
                return text.unicodeScalars.contains { ($0.value >= 0x0600 && $0.value <= 0x06FF) }
            case .cyrillic:
                return text.unicodeScalars.contains { ($0.value >= 0x0400 && $0.value <= 0x04FF) }
            case .hebrew:
                return text.unicodeScalars.contains { ($0.value >= 0x0590 && $0.value <= 0x05FF) }
            }
        }
    }

    private struct AlternateLayoutCandidate {
        let normalized: String
        let tokens: [String]
        let targetScript: LayoutTargetScript
    }

    /// Maximum edit distance permitted for a single normalized token of length `length`.
    @inline(__always)
    public static func maxAllowedEdits(for length: Int) -> Int {
        switch length {
        case 0..<3: return 0
        case 3...5: return 1
        default: return 2
        }
    }

    /// Banded Optimal String Alignment (Damerau-Levenshtein) distance with early exit.
    /// Returns `nil` immediately whenever the true distance exceeds `maxEdits`.
    public static func boundedDamerauLevenshtein(
        _ a: [Character],
        _ b: [Character],
        maxEdits: Int
    ) -> Int? {
        let m = a.count
        let n = b.count
        if m == 0 { return n <= maxEdits ? n : nil }
        if n == 0 { return m <= maxEdits ? m : nil }
        if abs(m - n) > maxEdits { return nil }
        if maxEdits == 0 { return a == b ? 0 : nil }

        let inf = maxEdits + 1
        var prev2 = Array(repeating: inf, count: n + 1)
        var prev1 = Array(repeating: inf, count: n + 1)
        var curr = Array(repeating: inf, count: n + 1)

        for j in 0...min(n, maxEdits) {
            prev1[j] = j
        }

        for i in 1...m {
            let jStart = max(1, i - maxEdits)
            let jEnd = min(n, i + maxEdits)

            // Reset entries outside/entering band
            if jStart > 1 {
                curr[jStart - 1] = inf
            }
            curr[0] = i <= maxEdits ? i : inf

            var rowMin = curr[0]
            let ai = a[i - 1]

            if jStart <= jEnd {
                for j in jStart...jEnd {
                    let bj = b[j - 1]
                    let cost = (ai == bj) ? 0 : 1

                    let del = prev1[j] + 1
                    let ins = curr[j - 1] + 1
                    let sub = prev1[j - 1] + cost
                    var best = min(del, min(ins, sub))

                    if i > 1, j > 1, ai == b[j - 2], a[i - 2] == bj {
                        let trans = prev2[j - 2] + 1
                        if trans < best { best = trans }
                    }

                    curr[j] = best
                    if best < rowMin { rowMin = best }
                }
            }
            if jEnd < n {
                curr[jEnd + 1] = inf
            }

            if rowMin > maxEdits {
                return nil
            }

            swap(&prev2, &prev1)
            swap(&prev1, &curr)
        }

        let result = prev1[n]
        return result <= maxEdits ? result : nil
    }

    private static func mapCharacters(_ input: String, using table: [Character: Character]) -> String {
        var out = String()
        out.reserveCapacity(input.count)
        for ch in input {
            out.append(table[ch] ?? ch)
        }
        return out
    }

    private static func mapStrings(_ input: String, using table: [Character: String]) -> String {
        var out = String()
        out.reserveCapacity(input.count)
        for ch in input {
            if let mapped = table[ch] {
                out.append(mapped)
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// Converts a query typed on the wrong keyboard layout into its primary alternate layout
    /// (backwards-compatible single-result entry point; supports Persian, Arabic, Russian, and Hebrew <-> English).
    public static func alternateKeyboardLayout(for rawQuery: String) -> String? {
        alternateKeyboardLayouts(for: rawQuery).first
    }

    /// Converts a query typed on the wrong keyboard layout into all plausible alternate layouts
    /// across English QWERTY <-> Persian, Arabic, Russian (ЙЦУКЕН), and Hebrew.
    public static func alternateKeyboardLayouts(for rawQuery: String) -> [String] {
        buildAlternateLayoutCandidates(for: rawQuery).map(\.raw)
    }

    private static func buildAlternateLayoutCandidates(for rawQuery: String) -> [(raw: String, script: LayoutTargetScript)] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 80 else { return [] }

        let lowered = trimmed.lowercased()
        var enMappable = 0
        var faMappable = 0
        var arMappable = 0
        var ruMappable = 0
        var heMappable = 0
        var totalNonSpace = 0

        for ch in lowered where !ch.isWhitespace {
            totalNonSpace += 1
            if enToFaKeyMap[ch] != nil || enToRuKeyMap[ch] != nil { enMappable += 1 }
            if faToEnKeyMap[ch] != nil { faMappable += 1 }
            if arToEnKeyMap[ch] != nil { arMappable += 1 }
            if ruToEnKeyMap[ch] != nil { ruMappable += 1 }
            if heToEnKeyMap[ch] != nil { heMappable += 1 }
        }
        guard totalNonSpace >= 2 else { return [] }

        let threshold = totalNonSpace * 4

        // Non-Latin -> English QWERTY
        if ruMappable * 5 >= threshold && enMappable == 0 {
            return [(mapCharacters(lowered, using: ruToEnKeyMap), .latin)]
        }
        if heMappable * 5 >= threshold && enMappable == 0 {
            return [(mapCharacters(lowered, using: heToEnKeyMap), .latin)]
        }
        if (faMappable * 5 >= threshold || arMappable * 5 >= threshold) && enMappable == 0 {
            var results: [(String, LayoutTargetScript)] = []
            if faMappable * 5 >= threshold {
                results.append((mapCharacters(lowered, using: faToEnKeyMap), .latin))
            }
            if arMappable * 5 >= threshold {
                let arOut = mapCharacters(lowered, using: arToEnKeyMap)
                if !results.contains(where: { $0.0 == arOut }) {
                    results.append((arOut, .latin))
                }
            }
            return results
        }

        // English QWERTY -> Persian, Arabic (when distinct), Russian, Hebrew
        if enMappable * 5 >= threshold && faMappable == 0 && ruMappable == 0 && heMappable == 0 {
            var results: [(String, LayoutTargetScript)] = []
            let faOut = mapCharacters(lowered, using: enToFaKeyMap)
            results.append((faOut, .arabicPersian))

            let arOut = mapStrings(lowered, using: enToArKeyMap)
            if SearchTextNormalizer.normalize(arOut) != SearchTextNormalizer.normalize(faOut) {
                results.append((arOut, .arabicPersian))
            }

            let ruOut = mapCharacters(lowered, using: enToRuKeyMap)
            results.append((ruOut, .cyrillic))

            var heMapped = 0
            for ch in lowered where !ch.isWhitespace {
                if enToHeKeyMap[ch] != nil { heMapped += 1 }
            }
            if heMapped * 5 >= threshold {
                results.append((mapCharacters(lowered, using: enToHeKeyMap), .hebrew))
            }
            return results
        }

        return []
    }

    private static func preparedAlternateCandidates(for rawQuery: String) -> [AlternateLayoutCandidate] {
        buildAlternateLayoutCandidates(for: rawQuery).compactMap { entry in
            let norm = SearchTextNormalizer.normalize(entry.raw)
            guard !norm.isEmpty else { return nil }
            let tokens = tokenize(norm)
            guard !tokens.isEmpty else { return nil }
            return AlternateLayoutCandidate(normalized: norm, tokens: tokens, targetScript: entry.script)
        }
    }

    /// Tokenizes a normalized string into searchable words across both segmented and unsegmented scripts.
    public static func tokenize(_ normalized: String) -> [String] {
        guard !normalized.isEmpty else { return [] }
        if SearchTextNormalizer.containsUnsegmentedScript(normalized) {
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = normalized
            var tokens: [String] = []
            tokenizer.enumerateTokens(in: normalized.startIndex..<normalized.endIndex) { range, _ in
                let tok = String(normalized[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tok.isEmpty {
                    tokens.append(tok)
                }
                return true
            }
            if !tokens.isEmpty { return tokens }
        }

        return normalized
            .split(whereSeparator: { ch in
                ch.isWhitespace || ch == "-" || ch == "_" || ch == "/" || ch == "." || ch == ":" || ch == "," || ch == "(" || ch == ")"
            })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// Scores how well `query` matches `item` (returns `nil` when below threshold).
    /// Higher score = stronger match (`1.0` exact, `~0.72–0.90` prefix/1-edit, `~0.54–0.65` 2-edit/subsequence).
    public static func score(query: String, in item: ClipItem) -> Double? {
        let (langFilter, remainingQuery) = SearchTextNormalizer.extractLanguageFilter(from: query)
        if let langFilter {
            let sample = [item.title ?? "", item.plainTextPreview, item.ocrText ?? ""]
                .joined(separator: " ")
            guard let detected = SearchTextNormalizer.detectLanguage(for: sample, minCharacters: 4),
                  detected.rawValue.lowercased().hasPrefix(langFilter) else {
                return nil
            }
        }

        let normalizedQuery = SearchTextNormalizer.normalize(remainingQuery)
        guard !normalizedQuery.isEmpty else { return langFilter != nil ? 1.0 : nil }

        let queryTokens = tokenize(normalizedQuery)
        guard !queryTokens.isEmpty else { return nil }

        let fields = [
            item.title ?? "",
            item.plainTextPreview,
            item.ocrText ?? "",
            item.sourceAppName ?? "",
            item.kind.displayName
        ]
        let joinedFields = fields.joined(separator: " ")
        var combinedNormalized = SearchTextNormalizer.normalize(joinedFields)
        if let translit = SearchTextNormalizer.latinTransliteration(of: joinedFields) {
            combinedNormalized += " " + translit
        }
        guard !combinedNormalized.isEmpty else { return nil }

        if let direct = scoreNormalized(
            normalizedQuery: normalizedQuery,
            queryTokens: queryTokens,
            combinedNormalized: combinedNormalized
        ) {
            return direct
        }

        // Keyboard layout fallback (English <-> Persian / Arabic / Russian / Hebrew) when direct score fails
        for alt in preparedAlternateCandidates(for: remainingQuery) {
            guard alt.targetScript.matches(combinedNormalized) else { continue }
            if let altScore = scoreNormalized(
                normalizedQuery: alt.normalized,
                queryTokens: alt.tokens,
                combinedNormalized: combinedNormalized
            ) {
                return altScore * 0.78
            }
        }

        return nil
    }

    /// Ranks fuzzy matches across `candidates`, cooperatively checking `Task.isCancelled` for snappy typing.
    public static func rankMatches(
        query: String,
        in candidates: [ClipItem],
        excluding existingIDs: Set<UUID> = [],
        maxResults: Int = 40
    ) -> [ClipItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let (langFilter, remainingQuery) = SearchTextNormalizer.extractLanguageFilter(from: trimmed)
        let normalizedQuery = SearchTextNormalizer.normalize(remainingQuery)
        let queryTokens = tokenize(normalizedQuery)

        // Precompute optional keyboard-layout fallbacks once per search rather than per clip
        let altCandidates = preparedAlternateCandidates(for: remainingQuery)

        var scored: [ScoredClip] = []
        scored.reserveCapacity(min(candidates.count, maxResults))

        for (idx, item) in candidates.enumerated() {
            if idx & 63 == 0, Task.isCancelled { return [] }
            guard !existingIDs.contains(item.id) else { continue }

            if let langFilter {
                let sample = [item.title ?? "", item.plainTextPreview, item.ocrText ?? ""]
                    .joined(separator: " ")
                guard let detected = SearchTextNormalizer.detectLanguage(for: sample, minCharacters: 4),
                      detected.rawValue.lowercased().hasPrefix(langFilter) else {
                    continue
                }
            }

            if normalizedQuery.isEmpty {
                if langFilter != nil {
                    scored.append(ScoredClip(item: item, score: 1.0))
                }
                continue
            }

            let fields = [
                item.title ?? "",
                item.plainTextPreview,
                item.ocrText ?? "",
                item.sourceAppName ?? "",
                item.kind.displayName
            ]
            let joinedFields = fields.joined(separator: " ")
            var combinedNormalized = SearchTextNormalizer.normalize(joinedFields)
            if let translit = SearchTextNormalizer.latinTransliteration(of: joinedFields) {
                combinedNormalized += " " + translit
            }
            guard !combinedNormalized.isEmpty else { continue }

            if let s = scoreNormalized(
                normalizedQuery: normalizedQuery,
                queryTokens: queryTokens,
                combinedNormalized: combinedNormalized
            ) {
                scored.append(ScoredClip(item: item, score: s))
            } else if !altCandidates.isEmpty {
                var bestAlt: Double? = nil
                for alt in altCandidates {
                    guard alt.targetScript.matches(combinedNormalized) else { continue }
                    if let altS = scoreNormalized(
                        normalizedQuery: alt.normalized,
                        queryTokens: alt.tokens,
                        combinedNormalized: combinedNormalized
                    ) {
                        let weighted = altS * 0.78
                        if bestAlt == nil || weighted > bestAlt! {
                            bestAlt = weighted
                        }
                    }
                }
                if let bestAlt {
                    scored.append(ScoredClip(item: item, score: bestAlt))
                }
            }
        }

        guard !Task.isCancelled else { return [] }
        return scored
            .sorted { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.03 {
                    return lhs.score > rhs.score
                }
                return lhs.item.lastUsedAt > rhs.item.lastUsedAt
            }
            .prefix(maxResults)
            .map(\.item)
    }

    // MARK: - Internal Scoring Pipeline

    private static func scoreNormalized(
        normalizedQuery: String,
        queryTokens: [String],
        combinedNormalized: String
    ) -> Double? {
        let combinedCompact = combinedNormalized.replacingOccurrences(of: " ", with: "")
        let compactQuery = normalizedQuery.replacingOccurrences(of: " ", with: "")

        // Fast exact substring / ZWNJ-collapsed match
        if combinedNormalized.contains(normalizedQuery) {
            return 1.0
        }
        if compactQuery.count >= 2 && combinedCompact.contains(compactQuery) {
            return 0.94
        }

        // Tokenize candidate text (capped at first 180 tokens to guarantee sub-millisecond worst-case latency)
        let rawHaystackTokens = tokenize(combinedNormalized)
        guard !rawHaystackTokens.isEmpty else { return nil }
        let hayTokens = Array(rawHaystackTokens.prefix(180))

        var tokenScores: [Double] = []
        tokenScores.reserveCapacity(queryTokens.count)

        for qTok in queryTokens {
            if combinedNormalized.contains(qTok) || (qTok.count >= 2 && combinedCompact.contains(qTok)) {
                tokenScores.append(0.92)
                continue
            }

            let qChars = Array(qTok)
            let maxEdits = maxAllowedEdits(for: qChars.count)
            var bestTokenScore: Double = 0

            for hTok in hayTokens {
                if hTok == qTok {
                    bestTokenScore = 1.0
                    break
                }
                if hTok.hasPrefix(qTok) {
                    bestTokenScore = max(bestTokenScore, 0.90)
                    continue
                }

                let hChars = Array(hTok)
                // 1. Banded Damerau-Levenshtein (handles substitution, insertion, deletion, transposition)
                if maxEdits > 0 {
                    // Check full token distance
                    if abs(qChars.count - hChars.count) <= maxEdits,
                       let dist = boundedDamerauLevenshtein(qChars, hChars, maxEdits: maxEdits) {
                        let firstCharBonus: Double = (qChars.first == hChars.first) ? 0.04 : 0.0
                        let editScore: Double = (dist == 1) ? (0.72 + firstCharBonus) : (0.58 + firstCharBonus)
                        if editScore > bestTokenScore { bestTokenScore = editScore }
                        continue
                    }

                    // Also check prefix of longer compound tokens (e.g. "animtion" vs "animationcontroller")
                    if hChars.count > qChars.count + maxEdits, qChars.count >= 4 {
                        let prefixLen = min(hChars.count, qChars.count + 1)
                        let hPrefix = Array(hChars.prefix(prefixLen))
                        if let dist = boundedDamerauLevenshtein(qChars, hPrefix, maxEdits: min(maxEdits, 1)) {
                            let firstCharBonus: Double = (qChars.first == hPrefix.first) ? 0.03 : 0.0
                            let prefixEditScore = (dist == 1 ? 0.68 : 0.85) + firstCharBonus
                            if prefixEditScore > bestTokenScore { bestTokenScore = prefixEditScore }
                            continue
                        }
                    }
                }

                // 2. Span-bounded intra-token subsequence (e.g. "pstarc" -> "pastearc", "برنمه" -> "برنامه")
                if qChars.count >= 3, hChars.count > qChars.count, hChars.count <= qChars.count * 2 + 2 {
                    if isSubsequence(qChars, of: hChars) {
                        let density = Double(qChars.count) / Double(hChars.count)
                        let subScore = 0.50 + density * 0.14
                        if subScore > bestTokenScore { bestTokenScore = subScore }
                    }
                }
            }

            guard bestTokenScore >= 0.52 else {
                return nil
            }
            tokenScores.append(bestTokenScore)
        }

        guard !tokenScores.isEmpty else { return nil }
        let avg = tokenScores.reduce(0, +) / Double(tokenScores.count)
        return avg >= 0.55 ? avg : nil
    }

    private static func isSubsequence(_ needle: [Character], of haystack: [Character]) -> Bool {
        var nIdx = 0
        for ch in haystack {
            if ch == needle[nIdx] {
                nIdx += 1
                if nIdx == needle.count { return true }
            }
        }
        return false
    }
}
