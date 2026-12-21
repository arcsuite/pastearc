import Foundation

/// Non-destructive offline text transformations (Product Seller #1).
public enum TextTransformation: String, CaseIterable, Identifiable, Sendable {
    case trimWhitespace
    case uppercase
    case lowercase
    case titleCase
    case stripURLTrackers
    case humanizeURL
    case prettyPrintJSON
    case minifyJSON
    case formatSQL
    case tabularToMarkdown
    case redactPII
    case normalizePersian
    case digitsToPersian
    case digitsToEnglish
    case unwrapPDFLines
    case isolateBiDi
    case cleanCodePunctuation
    case cjkWidthNormalize

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .trimWhitespace: "Trim Whitespace"
        case .uppercase: "UPPERCASE"
        case .lowercase: "lowercase"
        case .titleCase: "Title Case"
        case .stripURLTrackers: "Clean Tracking URL"
        case .humanizeURL: "Humanize International URL"
        case .prettyPrintJSON: "Pretty Print JSON"
        case .minifyJSON: "Minify JSON"
        case .formatSQL: "Format SQL"
        case .tabularToMarkdown: "CSV / TSV → Markdown Table"
        case .redactPII: "Redact PII & Secrets"
        case .normalizePersian: "Normalize Persian (ی / ک)"
        case .digitsToPersian: "Digits → Persian (۰-۹)"
        case .digitsToEnglish: "Digits → English (0-9)"
        case .unwrapPDFLines: "Unwrap PDF Lines"
        case .isolateBiDi: "BiDi-Safe Isolate (RTL / LTR)"
        case .cleanCodePunctuation: "Clean Smart Quotes & Invisible Chars"
        case .cjkWidthNormalize: "Fullwidth → Halfwidth (CJK)"
        }
    }
}
