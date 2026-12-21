import Foundation

/// Structured data entity detected offline via Apple's native `NSDataDetector`.
public struct DetectedDataEntity: Equatable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable {
        case link
        case email
        case phoneNumber
        case date
        case address
        case transitInfo

        public var displayName: String {
            switch self {
            case .link: "Link"
            case .email: "Email"
            case .phoneNumber: "Phone"
            case .date: "Date"
            case .address: "Address"
            case .transitInfo: "Tracking"
            }
        }

        public var symbolName: String {
            switch self {
            case .link: "link"
            case .email: "envelope"
            case .phoneNumber: "phone"
            case .date: "calendar"
            case .address: "mappin.and.ellipse"
            case .transitInfo: "shippingbox"
            }
        }
    }

    public let kind: Kind
    public let value: String
    public let detectedDate: Date?

    public var id: String { "\(kind.rawValue):\(value)" }

    public init(kind: Kind, value: String, detectedDate: Date? = nil) {
        self.kind = kind
        self.value = value
        self.detectedDate = detectedDate
    }
}

/// Detected Unix Epoch (seconds or milliseconds) or ISO-8601 timestamp for live human-readable preview.
public struct DetectedTimestamp: Equatable, Sendable {
    public let rawValue: String
    public let date: Date
    public let isMilliseconds: Bool
    public let localFormatted: String
    public let iso8601UTC: String
    public let relativeFormatted: String

    public init(
        rawValue: String,
        date: Date,
        isMilliseconds: Bool,
        localFormatted: String,
        iso8601UTC: String,
        relativeFormatted: String
    ) {
        self.rawValue = rawValue
        self.date = date
        self.isMilliseconds = isMilliseconds
        self.localFormatted = localFormatted
        self.iso8601UTC = iso8601UTC
        self.relativeFormatted = relativeFormatted
    }
}

/// Structured offline inspection report powering the Smart Content Lens UI.
public struct ContentLensReport: Equatable, Sendable {
    public let detectedLanguage: CodeLanguage
    public let detectedNaturalLanguage: String?
    public let detectedColor: ColorValue?
    public let cleanedURL: String?
    public let isTabular: Bool
    public let wordCount: Int
    public let lineCount: Int
    public let characterCount: Int
    public let suggestedTransformations: [TextTransformation]
    public let detectedEntities: [DetectedDataEntity]
    public let detectedTimestamp: DetectedTimestamp?

    public init(
        detectedLanguage: CodeLanguage,
        detectedNaturalLanguage: String? = nil,
        detectedColor: ColorValue?,
        cleanedURL: String?,
        isTabular: Bool,
        wordCount: Int,
        lineCount: Int,
        characterCount: Int,
        suggestedTransformations: [TextTransformation],
        detectedEntities: [DetectedDataEntity] = [],
        detectedTimestamp: DetectedTimestamp? = nil
    ) {
        self.detectedLanguage = detectedLanguage
        self.detectedNaturalLanguage = detectedNaturalLanguage
        self.detectedColor = detectedColor
        self.cleanedURL = cleanedURL
        self.isTabular = isTabular
        self.wordCount = wordCount
        self.lineCount = lineCount
        self.characterCount = characterCount
        self.suggestedTransformations = suggestedTransformations
        self.detectedEntities = detectedEntities
        self.detectedTimestamp = detectedTimestamp
    }
}
