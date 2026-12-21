import Foundation

/// User-created permanent collection for organizing reusable clips.
public struct Pinboard: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var accentToken: String
    public var symbolName: String
    public var sortOrder: Int
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        accentToken: String = "arcBlue",
        symbolName: String = "pin.fill",
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.accentToken = accentToken
        self.symbolName = symbolName
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}
