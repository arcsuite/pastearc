import Foundation

/// Canonical classification of a captured clipboard entry.
public enum ClipContentKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case plainText
    case richText
    case url
    case code
    case color
    case image
    case file

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .plainText: "Text"
        case .richText: "Rich Text"
        case .url: "Link"
        case .code: "Code"
        case .color: "Color"
        case .image: "Image"
        case .file: "File"
        }
    }

    public var symbolName: String {
        switch self {
        case .plainText: "doc.plaintext"
        case .richText: "doc.richtext"
        case .url: "link"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .color: "paintpalette"
        case .image: "photo"
        case .file: "doc"
        }
    }
}
