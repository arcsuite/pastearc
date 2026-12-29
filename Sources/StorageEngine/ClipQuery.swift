import Foundation
import CoreModels

/// Grouping mode for low-cognitive-load browsing of clipboard history.
public enum ClipGroupingMode: String, CaseIterable, Identifiable, Sendable {
    case timeline = "Timeline"
    case byDay = "By Day"
    case byApp = "By App"
    case byKind = "By Type"
    case mostUsed = "Most Used"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .timeline: return "clock"
        case .byDay: return "calendar"
        case .byApp: return "app.badge"
        case .byKind: return "square.grid.2x2"
        case .mostUsed: return "flame"
        }
    }
}

/// Structured search & filter query for clipboard history.
public struct ClipQuery: Equatable, Sendable {
    public var searchText: String
    public var kindFilter: ClipContentKind?
    public var pinboardID: UUID?
    public var pinnedOnly: Bool
    public var sourceBundleID: String?
    public var sourceAppName: String?
    public var hasOCROnly: Bool
    public var createdAfter: Date?
    public var createdBefore: Date?
    public var limit: Int

    public init(
        searchText: String = "",
        kindFilter: ClipContentKind? = nil,
        pinboardID: UUID? = nil,
        pinnedOnly: Bool = false,
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        hasOCROnly: Bool = false,
        createdAfter: Date? = nil,
        createdBefore: Date? = nil,
        limit: Int = 500
    ) {
        self.searchText = searchText
        self.kindFilter = kindFilter
        self.pinboardID = pinboardID
        self.pinnedOnly = pinnedOnly
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.hasOCROnly = hasOCROnly
        self.createdAfter = createdAfter
        self.createdBefore = createdBefore
        self.limit = limit
    }
}
