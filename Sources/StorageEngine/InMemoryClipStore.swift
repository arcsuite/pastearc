import CryptoKit
import Foundation
import CoreModels

/// Actor-isolated in-memory store used for lightweight unit testing.
public actor InMemoryClipStore: ClipStoring {
    private var items: [ClipItem] = []
    private var pinboards: [Pinboard] = []
    private var isWriteLocked = false
    private var writeWaiters: [CheckedContinuation<Void, Never>] = []

    public init(seedItems: [ClipItem] = []) {
        self.items = seedItems
    }

    private func withSerializedWrite<T>(_ body: () async throws -> T) async throws -> T {
        if isWriteLocked {
            await withCheckedContinuation { continuation in
                writeWaiters.append(continuation)
            }
        }
        isWriteLocked = true
        defer {
            if !writeWaiters.isEmpty {
                let next = writeWaiters.removeFirst()
                next.resume()
            } else {
                isWriteLocked = false
            }
        }
        return try await body()
    }

    public func drainWrites() async {
        try? await withSerializedWrite {}
    }

    public func save(_ item: ClipItem) async throws {
        if let existingIndex = items.firstIndex(where: { $0.contentHash == item.contentHash }) {
            let existing = items.remove(at: existingIndex)
            var merged = item
            merged.isPinned = existing.isPinned || item.isPinned
            merged.pinboardID = existing.pinboardID ?? item.pinboardID
            merged.title = existing.title ?? item.title
            merged.deletedAt = nil
            items.insert(merged, at: 0)
        } else {
            items.insert(item, at: 0)
        }
    }

    public func fetch(matching query: ClipQuery) async throws -> [ClipItem] {
        let now = Date()
        let trimmed = query.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let appFilter = query.sourceAppName?.trimmingCharacters(in: .whitespacesAndNewlines)

        let filtered = items.filter { item in
            if item.deletedAt != nil { return false }
            if let expiresAt = item.expiresAt, now >= expiresAt { return false }
            if query.pinnedOnly && !item.isPinned { return false }
            if let kind = query.kindFilter, item.kind != kind { return false }
            if let pinboardID = query.pinboardID, item.pinboardID != pinboardID { return false }
            if let bundleID = query.sourceBundleID, item.sourceBundleID != bundleID { return false }
            if let appFilter, !appFilter.isEmpty {
                guard (item.sourceAppName ?? "").localizedCaseInsensitiveCompare(appFilter) == .orderedSame else {
                    return false
                }
            }
            if query.hasOCROnly, (item.ocrText ?? "").isEmpty { return false }
            if let after = query.createdAfter, item.createdAt < after { return false }
            if let before = query.createdBefore, item.createdAt > before { return false }

            if !trimmed.isEmpty {
                return SearchTextNormalizer.matches(query: trimmed, in: item)
            }
            return true
        }

        return Array(filtered.prefix(query.limit))
    }

    public func fetchRecentlyDeleted(limit: Int = 100) async throws -> [ClipItem] {
        Array(items.filter { $0.deletedAt != nil }.prefix(limit))
    }

    public func togglePin(id: UUID) async throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isPinned.toggle()
    }

    public func assignPinboard(clipID: UUID, pinboardID: UUID?) async throws {
        guard let index = items.firstIndex(where: { $0.id == clipID }) else { return }
        items[index].pinboardID = pinboardID
    }

    public func updateOCRText(id: UUID, ocrText: String) async throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].ocrText = ocrText
    }

    public func softDelete(id: UUID) async throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].deletedAt = Date()
    }

    public func softDeleteAllUnpinned() async throws -> [ClipItem] {
        let now = Date()
        var moved: [ClipItem] = []
        for idx in items.indices where items[idx].deletedAt == nil && !items[idx].isPinned && items[idx].pinboardID == nil {
            moved.append(items[idx])
            items[idx].deletedAt = now
        }
        return moved
    }

    public func restore(id: UUID) async throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].deletedAt = nil
    }

    public func restoreAllTrash() async throws -> Int {
        var restored = 0
        for idx in items.indices where items[idx].deletedAt != nil {
            items[idx].deletedAt = nil
            restored += 1
        }
        return restored
    }

    public func delete(id: UUID) async throws {
        items.removeAll { $0.id == id }
    }

    public func emptyAllTrash() async throws -> Int {
        try await emptyAllTrashReturningIDs().count
    }

    public func emptyAllTrashReturningIDs() async throws -> [UUID] {
        let removed = items.filter { $0.deletedAt != nil }.map(\.id)
        items.removeAll { $0.deletedAt != nil }
        return removed
    }

    public func updateContent(id: UUID, title: String?, plainTextPreview: String, kind: ClipContentKind? = nil) async throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let old = items[index]
        let resolvedKind = kind ?? (old.kind == .richText ? .plainText : old.kind)
        let canonical = plainTextPreview.precomposedStringWithCanonicalMapping
        let baseHash = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        let collides = items.contains { $0.id != id && $0.contentHash == baseHash }
        let resolvedHash = collides ? "\(baseHash)-edit-\(id.uuidString.prefix(8))" : baseHash
        items[index] = ClipItem(
            id: old.id,
            contentHash: resolvedHash,
            kind: resolvedKind,
            title: title,
            plainTextPreview: plainTextPreview,
            characterCount: plainTextPreview.count,
            sourceBundleID: old.sourceBundleID,
            sourceAppName: old.sourceAppName,
            createdAt: old.createdAt,
            lastUsedAt: Date(),
            isPinned: old.isPinned,
            pinboardID: old.pinboardID,
            sensitivity: old.sensitivity,
            expiresAt: old.expiresAt,
            deletedAt: old.deletedAt,
            blobReference: nil,
            payloadUTI: "public.utf8-plain-text",
            payloadByteSize: plainTextPreview.utf8.count,
            fileURLStrings: old.fileURLStrings,
            ocrText: old.ocrText
        )
    }

    public func touchLastUsed(id: UUID) async throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: index)
        item.lastUsedAt = Date()
        items.insert(item, at: 0)
    }

    public func fetchStorageSummary() async throws -> StorageUsageSummary {
        let active = items.filter { $0.deletedAt == nil }
        let trashedCount = items.count - active.count
        return StorageUsageSummary(
            totalClips: active.count,
            imageClips: active.filter { $0.kind == .image }.count,
            pinnedClips: active.filter(\.isPinned).count,
            clearableUnpinnedClips: active.filter { !$0.isPinned && $0.pinboardID == nil }.count,
            trashClips: trashedCount,
            totalPayloadBytes: active.reduce(0) { $0 + Int64($1.payloadByteSize) }
        )
    }

    public func fetchDistinctSourceApps() async throws -> [String] {
        let names = Set(items.filter { $0.deletedAt == nil }.compactMap(\.sourceAppName).filter { !$0.isEmpty })
        return names.sorted()
    }

    public func fetchWorkspaceStats(since: Date) async throws -> WorkspaceClipStats {
        let active = items.filter { $0.deletedAt == nil }
        let dates = active.compactMap { $0.createdAt >= since ? $0.createdAt : nil }
        var counts: [UUID: Int] = [:]
        for item in active {
            if let bid = item.pinboardID {
                counts[bid, default: 0] += 1
            }
        }
        return WorkspaceClipStats(timelineDates: dates, pinboardCounts: counts)
    }

    public func purgeExpired(
        referenceDate: Date = Date(),
        trashRetentionDays: Int = 30,
        historyRetentionInterval: TimeInterval? = nil
    ) async throws -> Int {
        try await purgeExpiredReturningIDs(
            referenceDate: referenceDate,
            trashRetentionDays: trashRetentionDays,
            historyRetentionInterval: historyRetentionInterval
        ).count
    }

    public func purgeExpiredReturningIDs(
        referenceDate: Date = Date(),
        trashRetentionDays: Int = 30,
        historyRetentionInterval: TimeInterval? = nil
    ) async throws -> [UUID] {
        let trashCutoff = referenceDate.addingTimeInterval(-TimeInterval(trashRetentionDays) * 86_400)
        let historyCutoff = historyRetentionInterval.map { referenceDate.addingTimeInterval(-$0) }
        var removedIDs: [UUID] = []
        items.removeAll { item in
            let shouldRemove: Bool = {
                if let deletedAt = item.deletedAt, deletedAt <= trashCutoff { return true }
                if let expiresAt = item.expiresAt, referenceDate >= expiresAt && !item.isPinned && item.pinboardID == nil { return true }
                if let historyCutoff, item.deletedAt == nil, !item.isPinned, item.pinboardID == nil, item.lastUsedAt < historyCutoff {
                    return true
                }
                return false
            }()
            if shouldRemove { removedIDs.append(item.id) }
            return shouldRemove
        }
        return removedIDs
    }

    public func activeBlobReferences() async throws -> Set<String> {
        Set(items.compactMap(\.blobReference))
    }

    public func enforceQuota(_ quota: StorageQuota, blobStore: ContentAddressedBlobStore?) async throws -> Int {
        try await enforceQuotaReturningIDs(quota, blobStore: blobStore, protectedBlobReferences: []).count
    }

    public func enforceQuotaReturningIDs(
        _ quota: StorageQuota,
        blobStore: ContentAddressedBlobStore?,
        protectedBlobReferences: Set<String> = []
    ) async throws -> [UUID] {
        try await withSerializedWrite {
            var evictedIDs: [UUID] = []
            while items.filter({ !$0.isPinned && $0.pinboardID == nil && $0.deletedAt == nil }).count > quota.maxUnpinnedItems {
                if let oldestIndex = items.lastIndex(where: { !$0.isPinned && $0.pinboardID == nil && $0.deletedAt == nil }) {
                    evictedIDs.append(items[oldestIndex].id)
                    items.remove(at: oldestIndex)
                } else {
                    break
                }
            }
            if !evictedIDs.isEmpty, let blobStore {
                let refs = try await activeBlobReferences().union(protectedBlobReferences)
                _ = try await blobStore.sweepOrphans(retaining: refs)
            }
            return evictedIDs
        }
    }

    public func savePinboard(_ pinboard: Pinboard) async throws {
        pinboards.removeAll { $0.id == pinboard.id }
        pinboards.append(pinboard)
        pinboards.sort { $0.sortOrder < $1.sortOrder }
    }

    public func fetchPinboards() async throws -> [Pinboard] {
        pinboards
    }

    public func deletePinboard(id: UUID) async throws {
        pinboards.removeAll { $0.id == id }
        for idx in items.indices where items[idx].pinboardID == id {
            items[idx].pinboardID = nil
        }
    }
}
