import Foundation

/// Sensitivity classification assigned by PrivacyShield.
public enum ClipSensitivity: String, Codable, Sendable {
    case standard
    case sensitiveSecret
}

/// Immutable value model representing a single entry in PasteArc's local history.
public struct ClipItem: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let contentHash: String
    public let kind: ClipContentKind
    public var title: String?
    public let plainTextPreview: String
    public let characterCount: Int
    public let sourceBundleID: String?
    public let sourceAppName: String?
    public let createdAt: Date
    public var lastUsedAt: Date
    public var isPinned: Bool
    public var pinboardID: UUID?
    public var sensitivity: ClipSensitivity
    public var expiresAt: Date?
    public var deletedAt: Date?
    public var blobReference: String?
    public var payloadUTI: String?
    public var payloadByteSize: Int
    public var fileURLStrings: [String]
    public var ocrText: String?

    public init(
        id: UUID = UUID(),
        contentHash: String,
        kind: ClipContentKind,
        title: String? = nil,
        plainTextPreview: String,
        characterCount: Int? = nil,
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        createdAt: Date = Date(),
        lastUsedAt: Date? = nil,
        isPinned: Bool = false,
        pinboardID: UUID? = nil,
        sensitivity: ClipSensitivity = .standard,
        expiresAt: Date? = nil,
        deletedAt: Date? = nil,
        blobReference: String? = nil,
        payloadUTI: String? = nil,
        payloadByteSize: Int? = nil,
        fileURLStrings: [String] = [],
        ocrText: String? = nil
    ) {
        self.id = id
        self.contentHash = contentHash
        self.kind = kind
        self.title = title
        self.plainTextPreview = plainTextPreview
        self.characterCount = characterCount ?? plainTextPreview.count
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt ?? createdAt
        self.isPinned = isPinned
        self.pinboardID = pinboardID
        self.sensitivity = sensitivity
        self.expiresAt = expiresAt
        self.deletedAt = deletedAt
        self.blobReference = blobReference
        self.payloadUTI = payloadUTI
        self.payloadByteSize = payloadByteSize ?? plainTextPreview.utf8.count
        self.fileURLStrings = fileURLStrings
        self.ocrText = ocrText
    }

    public var isExpired: Bool {
        guard let expiresAt else { return false }
        return Date() >= expiresAt
    }

    public var isInTrash: Bool {
        deletedAt != nil
    }
}
