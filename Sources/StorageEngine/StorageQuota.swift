import Foundation

/// Configurable local disk budget preventing runaway storage bloat.
public struct StorageQuota: Equatable, Codable, Sendable {
    public let maxBytes: Int64
    public let maxUnpinnedItems: Int

    public init(maxBytes: Int64 = 1_073_741_824, maxUnpinnedItems: Int = 10_000) {
        self.maxBytes = maxBytes
        self.maxUnpinnedItems = maxUnpinnedItems
    }
}
