import Foundation
import NaturalLanguage
import CoreModels

/// 100% Offline semantic search expansion using Apple's on-device `NaturalLanguage.NLEmbedding`.
/// Finds conceptually related clips (e.g., searching "invoice" surfaces clips containing "receipt" or "billing")
/// without any network requests or cloud embeddings.
public enum SemanticSearchEngine {
    public static func semanticMatches(
        query: String,
        in candidates: [ClipItem],
        excluding existingIDs: Set<UUID> = [],
        maxResults: Int = 30
    ) -> [ClipItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isUnsegmented = SearchTextNormalizer.containsUnsegmentedScript(trimmed)
        let minQueryLen = isUnsegmented ? 1 : 3
        guard trimmed.count >= minQueryLen else { return [] }

        let expandedTerms = relatedTerms(for: trimmed)
        guard !expandedTerms.isEmpty else { return [] }

        let normalizedExpanded = expandedTerms.compactMap { (term, weight) -> (String, Double)? in
            let norm = SearchTextNormalizer.normalize(term)
            return norm.isEmpty ? nil : (norm, weight)
        }
        guard !normalizedExpanded.isEmpty else { return [] }

        var scored: [(item: ClipItem, score: Double)] = []
        scored.reserveCapacity(min(candidates.count, maxResults))

        for (idx, item) in candidates.enumerated() {
            if idx & 63 == 0, Task.isCancelled { return [] }
            guard item.sensitivity != .sensitiveSecret, !existingIDs.contains(item.id) else { continue }
            let rawHaystack = [
                item.title ?? "",
                item.plainTextPreview,
                item.ocrText ?? ""
            ].joined(separator: " ")
            let haystack = SearchTextNormalizer.normalize(rawHaystack)

            guard !haystack.isEmpty else { continue }

            var score: Double = 0
            for (term, weight) in normalizedExpanded {
                if haystack.contains(term) {
                    score += weight
                }
            }
            if score > 0 {
                scored.append((item, score))
            }
        }

        return scored
            .sorted { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.05 {
                    return lhs.score > rhs.score
                }
                return lhs.item.lastUsedAt > rhs.item.lastUsedAt
            }
            .prefix(maxResults)
            .map(\.item)
    }

    /// Expands query tokens into semantically close neighbor words using on-device `NLEmbedding`.
    /// Uses `NLTokenizer(unit: .word)` and permits 1-2 character CJK tokens (e.g. `請求`, `東京`).
    public static func relatedTerms(for query: String) -> [(term: String, weight: Double)] {
        let language = detectedLanguage(for: query)
        guard let embedding = NLEmbedding.wordEmbedding(for: language) else {
            return []
        }

        let isUnsegmented = SearchTextNormalizer.containsUnsegmentedScript(query)
        let minTokenLength = isUnsegmented ? 1 : 3

        let lowered = query.lowercased()
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = lowered
        var tokens: [String] = []
        tokenizer.enumerateTokens(in: lowered.startIndex..<lowered.endIndex) { range, _ in
            let token = String(lowered[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if token.count >= minTokenLength {
                tokens.append(token)
            }
            return true
        }

        guard !tokens.isEmpty else { return [] }

        var weights: [String: Double] = [:]
        for token in tokens.prefix(4) {
            let neighbors = embedding.neighbors(for: token, maximumCount: 6)
            for (word, distance) in neighbors where distance < 0.72 {
                let normalized = word.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                guard normalized.count >= minTokenLength, normalized != token else { continue }
                let similarity = max(0.1, 1.0 - distance)
                weights[normalized] = max(weights[normalized] ?? 0, similarity)
            }
        }

        return weights
            .sorted { $0.value > $1.value }
            .prefix(14)
            .map { ($0.key, $0.value) }
    }

    private static func detectedLanguage(for query: String) -> NLLanguage {
        SearchTextNormalizer.detectLanguage(for: query, minCharacters: 2) ?? .english
    }
}
