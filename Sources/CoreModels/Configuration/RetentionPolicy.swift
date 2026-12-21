import Foundation

/// Controls automatic expiration of unpinned history items.
/// Pinned items and Pinboard entries never expire automatically.
public enum RetentionPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    case oneDay
    case sevenDays
    case thirtyDays
    case oneYear
    case forever

    public var id: String { rawValue }

    public var timeInterval: TimeInterval? {
        switch self {
        case .oneDay: 86_400
        case .sevenDays: 86_400 * 7
        case .thirtyDays: 86_400 * 30
        case .oneYear: 86_400 * 365
        case .forever: nil
        }
    }

    public var displayName: String {
        switch self {
        case .oneDay: "24 Hours"
        case .sevenDays: "7 Days"
        case .thirtyDays: "30 Days"
        case .oneYear: "1 Year"
        case .forever: "Forever"
        }
    }
}
