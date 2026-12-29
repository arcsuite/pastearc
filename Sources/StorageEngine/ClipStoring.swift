import Foundation
import CoreModels

/// Lightweight unfiltered workspace stats for Timeline histogram & Pinboard badges.
public struct WorkspaceClipStats: Sendable {
    public let timelineDates: [Date]
    public let pinboardCounts: [UUID: Int]

    public init(timelineDates: [Date], pinboardCounts: [UUID: Int]) {
        self.timelineDates = timelineDates
        self.pinboardCounts = pinboardCounts
    }
}

/// Real on-disk storage & library statistics shown in Settings → Storage & Resources.
public struct StorageUsageSummary: Sendable {
    public let totalClips: Int
    public let imageClips: Int
    public let pinnedClips: Int
    public let clearableUnpinnedClips: Int
    public let trashClips: Int
    public let totalPayloadBytes: Int64

    public init(
        totalClips: Int,
        imageClips: Int,
        pinnedClips: Int,
        clearableUnpinnedClips: Int? = nil,
        trashClips: Int = 0,
        totalPayloadBytes: Int64
    ) {
        self.totalClips = totalClips
        self.imageClips = imageClips
        self.pinnedClips = pinnedClips
        self.clearableUnpinnedClips = clearableUnpinnedClips ?? max(0, totalClips - pinnedClips)
        self.trashClips = trashClips
        self.totalPayloadBytes = totalPayloadBytes
    }
}

/// Persistence boundary for PasteArc (backed by SQLite FTS5 + ContentAddressedBlobStore).
public protocol ClipStoring: Sendable {
    func save(_ item: ClipItem) async throws
    func updateContent(id: UUID, title: String?, plainTextPreview: String, kind: ClipContentKind?) async throws
    func touchLastUsed(id: UUID) async throws
    func fetch(matching query: ClipQuery) async throws -> [ClipItem]
    func fetchRecentlyDeleted(limit: Int) async throws -> [ClipItem]
    func fetchWorkspaceStats(since: Date) async throws -> WorkspaceClipStats
    func fetchStorageSummary() async throws -> StorageUsageSummary
    func fetchDistinctSourceApps() async throws -> [String]
    func togglePin(id: UUID) async throws
    func assignPinboard(clipID: UUID, pinboardID: UUID?) async throws
    func updateOCRText(id: UUID, ocrText: String) async throws
    func softDelete(id: UUID) async throws
    func softDeleteAllUnpinned() async throws -> [ClipItem]
    func restore(id: UUID) async throws
    func restoreAllTrash() async throws -> Int
    func delete(id: UUID) async throws
    func emptyAllTrash() async throws -> Int
    func emptyAllTrashReturningIDs() async throws -> [UUID]
    func purgeExpired(referenceDate: Date, trashRetentionDays: Int, historyRetentionInterval: TimeInterval?) async throws -> Int
    func purgeExpiredReturningIDs(referenceDate: Date, trashRetentionDays: Int, historyRetentionInterval: TimeInterval?) async throws -> [UUID]
    func activeBlobReferences() async throws -> Set<String>
    func enforceQuota(_ quota: StorageQuota, blobStore: ContentAddressedBlobStore?) async throws -> Int
    func enforceQuotaReturningIDs(_ quota: StorageQuota, blobStore: ContentAddressedBlobStore?, protectedBlobReferences: Set<String>) async throws -> [UUID]

    func savePinboard(_ pinboard: Pinboard) async throws
    func fetchPinboards() async throws -> [Pinboard]
    func deletePinboard(id: UUID) async throws
    func importBackup(pinboards: [Pinboard], clips: [ClipItem]) async throws -> Int
    func drainWrites() async
}

public extension ClipStoring {
    func drainWrites() async {}

    func restoreAllTrash() async throws -> Int {
        var total = 0
        while true {
            let batch = try await fetchRecentlyDeleted(limit: 500)
            if batch.isEmpty { break }
            for item in batch {
                try await restore(id: item.id)
                total += 1
            }
        }
        return total
    }

    func emptyAllTrash() async throws -> Int {
        try await emptyAllTrashReturningIDs().count
    }

    func emptyAllTrashReturningIDs() async throws -> [UUID] {
        var removed: [UUID] = []
        while true {
            let batch = try await fetchRecentlyDeleted(limit: 500)
            if batch.isEmpty { break }
            for item in batch {
                try await delete(id: item.id)
                removed.append(item.id)
            }
        }
        return removed
    }

    func softDeleteAllUnpinned() async throws -> [ClipItem] {
        let allActive = try await fetch(matching: ClipQuery(limit: 100_000))
        let unpinned = allActive.filter { !$0.isPinned && $0.pinboardID == nil }
        for item in unpinned {
            try await softDelete(id: item.id)
        }
        return unpinned
    }

    func purgeExpired(referenceDate: Date = Date(), trashRetentionDays: Int = 30) async throws -> Int {
        try await purgeExpired(referenceDate: referenceDate, trashRetentionDays: trashRetentionDays, historyRetentionInterval: nil)
    }

    func purgeExpired(referenceDate: Date, trashRetentionDays: Int, historyRetentionInterval: TimeInterval?) async throws -> Int {
        try await purgeExpiredReturningIDs(
            referenceDate: referenceDate,
            trashRetentionDays: trashRetentionDays,
            historyRetentionInterval: historyRetentionInterval
        ).count
    }

    func enforceQuota(_ quota: StorageQuota, blobStore: ContentAddressedBlobStore?) async throws -> Int {
        try await enforceQuotaReturningIDs(quota, blobStore: blobStore, protectedBlobReferences: []).count
    }

    func importBackup(pinboards: [Pinboard], clips: [ClipItem]) async throws -> Int {
        for board in pinboards {
            try await savePinboard(board)
        }
        var importedCount = 0
        for clip in clips where clip.sensitivity != .sensitiveSecret {
            try await save(clip)
            importedCount += 1
        }
        return importedCount
    }
}
