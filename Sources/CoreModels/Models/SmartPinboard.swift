import Foundation

/// Built-in, zero-maintenance dynamic Smart Pinboards computed locally from clip metadata and content.
/// Mutually exclusive with manual `Pinboard` tabs and Trash, and evaluated inside `ClipProjectionCache`
/// for O(1) memoized 120Hz rendering.
public enum SmartPinboard: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case todaysLinks
    case codeAndCommands
    case imagesAndOCR
    case citationsAndDOIs

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .todaysLinks: "Today's Links"
        case .codeAndCommands: "Code & Terminal"
        case .imagesAndOCR: "Images & OCR"
        case .citationsAndDOIs: "Citations & DOIs"
        }
    }

    public var shortName: String {
        switch self {
        case .todaysLinks: "Today's Links"
        case .codeAndCommands: "Code"
        case .imagesAndOCR: "Images"
        case .citationsAndDOIs: "Citations"
        }
    }

    public var symbolName: String {
        switch self {
        case .todaysLinks: "link"
        case .codeAndCommands: "terminal.fill"
        case .imagesAndOCR: "text.viewfinder"
        case .citationsAndDOIs: "book.closed.fill"
        }
    }

    public var accentToken: String {
        switch self {
        case .todaysLinks: "arcTeal"
        case .codeAndCommands: "arcPurple"
        case .imagesAndOCR: "arcOrange"
        case .citationsAndDOIs: "arcGreen"
        }
    }

    public var accessibilityHintText: String {
        switch self {
        case .todaysLinks: "Shows links copied in the last 24 hours."
        case .codeAndCommands: "Shows code snippets and clips from developer tools and terminals."
        case .imagesAndOCR: "Shows screenshots and images, including OCR-indexed text."
        case .citationsAndDOIs: "Shows detected academic citations, DOIs, and references."
        }
    }

    private static let developerAppKeywords: [String] = [
        "terminal", "iterm", "warp", "xcode", "visual studio code", "code",
        "cursor", "windsurf", "ghostty", "kitty", "alacritty", "zed", "sublime"
    ]

    private static let doiRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b10\.\d{4,9}/[-._;()/:A-Za-z0-9]+\b"#
    )

    public func matches(_ item: ClipItem, now: Date = Date()) -> Bool {
        guard item.deletedAt == nil, item.sensitivity != .sensitiveSecret else { return false }
        switch self {
        case .todaysLinks:
            guard item.kind == .url else { return false }
            return now.timeIntervalSince(item.lastUsedAt) <= 86_400
        case .codeAndCommands:
            if item.kind == .code { return true }
            if let app = item.sourceAppName?.lowercased(),
               Self.developerAppKeywords.contains(where: { app.contains($0) }) {
                return item.kind == .plainText || item.kind == .richText
            }
            return false
        case .imagesAndOCR:
            if item.kind == .image { return true }
            if let ocr = item.ocrText, !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
            return false
        case .citationsAndDOIs:
            guard item.kind != .image else { return false }
            if item.kind == .file {
                return item.fileURLStrings.contains { raw in
                    guard let url = URL(string: raw) else { return false }
                    return CitationFormatDetector.dedicatedExtensions.contains(url.pathExtension.lowercased())
                }
            }
            let text = item.plainTextPreview
            if CitationFormatDetector.looksLikeCitationClipboardText(text) {
                return true
            }
            let lower = text.lowercased()
            if lower.contains("doi.org/10.")
                || lower.contains("pubmed.ncbi.nlm.nih.gov/")
                || lower.contains("arxiv.org/abs/")
                || lower.contains("pmid:") {
                return true
            }
            guard text.contains("10."), let regex = Self.doiRegex else { return false }
            let bounded = text.count > 2_000 ? String(text.prefix(2_000)) : text
            let range = NSRange(bounded.startIndex..., in: bounded)
            return regex.firstMatch(in: bounded, options: [], range: range) != nil
        }
    }
}
