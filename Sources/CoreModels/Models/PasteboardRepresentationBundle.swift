import Foundation

/// Serializable snapshot of a single `NSPasteboardItem` preserving all of its native UTIs
/// (e.g., Figma/Keynote/Excel proprietary UTIs, Vector PDF/SVG, RTFD, WebArchive, NSColor, Rich Links).
public struct PasteboardItemSnapshot: Codable, Sendable, Equatable {
    /// Map of UTI rawValue (e.g. `"com.adobe.pdf"`, `"public.url-name"`) to raw binary representation.
    public let representations: [String: Data]

    public init(representations: [String: Data]) {
        self.representations = representations
    }
}

/// Multi-representation, multi-item `NSPasteboard` archive stored inside `ContentAddressedBlobStore`.
/// Enables 100% native macOS clipboard fidelity without requiring any SQLite schema migration.
public struct PasteboardRepresentationBundle: Codable, Sendable, Equatable {
    public static let uti = "com.pastearc.multi-uti.v1"

    public let schemaVersion: Int
    public let items: [PasteboardItemSnapshot]

    public init(schemaVersion: Int = 1, items: [PasteboardItemSnapshot]) {
        self.schemaVersion = schemaVersion
        self.items = items
    }

    public func encodedData() -> Data? {
        try? PropertyListEncoder().encode(self)
    }

    public static func decode(from data: Data) -> PasteboardRepresentationBundle? {
        try? PropertyListDecoder().decode(PasteboardRepresentationBundle.self, from: data)
    }
}
