@preconcurrency import CoreSpotlight
import Foundation
import UniformTypeIdentifiers
import CoreModels

/// Opt-in, privacy-first `CoreSpotlight` indexer for PasteArc.
/// Strictly NEVER indexes `.sensitiveSecret`, `.transient`, or trashed clips.
@MainActor
public enum SpotlightIndexManager {
    private nonisolated static let domainIdentifier = "com.pastearc.clips"
    private nonisolated static let itemIdentifierPrefix = "pastearc.clip."
    private static var activeTask: Task<Void, Never>?
    private static var generation: UInt64 = 0
    private static var lastIndexedItemHashes: [UUID: Int] = [:]
    private static var hasSyncedDomainOnce: Bool = false

    /// Extracts the `ClipItem.id` UUID from a `CSSearchableItemActivityIdentifier` delivered by Spotlight.
    public static func clipID(fromActivityIdentifier identifier: String) -> UUID? {
        guard identifier.hasPrefix(itemIdentifierPrefix) else { return nil }
        let rawUUID = String(identifier.dropFirst(itemIdentifierPrefix.count))
        return UUID(uuidString: rawUUID)
    }

    private nonisolated static func itemHash(for clip: ClipItem) -> Int {
        var hasher = Hasher()
        hasher.combine(clip.id)
        hasher.combine(clip.isPinned)
        hasher.combine(clip.title)
        hasher.combine(clip.plainTextPreview.prefix(80))
        hasher.combine(clip.ocrText?.prefix(60))
        return hasher.finalize()
    }

    private nonisolated static func buildSearchableItems(from clips: [ClipItem]) -> [CSSearchableItem] {
        clips.map { clip in
            let contentType: UTType = switch clip.kind {
            case .url: .url
            case .code: .sourceCode
            case .image: .image
            case .file: .fileURL
            case .plainText, .richText, .color: .text
            }
            let attr = CSSearchableItemAttributeSet(contentType: contentType)
            let headline = (clip.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? clip.title!
                : String(clip.plainTextPreview.replacingOccurrences(of: "\n", with: " ").prefix(80))
            attr.title = headline

            var desc = String(clip.plainTextPreview.prefix(320))
            if let ocr = clip.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                let ocrSnippet = String(ocr.prefix(240))
                desc = desc.isEmpty ? ocrSnippet : "\(desc) · \(ocrSnippet)"
            }
            attr.contentDescription = desc
            attr.contentCreationDate = clip.createdAt

            var keywords: [String] = ["PasteArc", clip.kind.displayName]
            if let app = clip.sourceAppName, !app.isEmpty { keywords.append(app) }
            if clip.isPinned { keywords.append("Pinned") }
            attr.keywords = keywords

            return CSSearchableItem(
                uniqueIdentifier: "\(itemIdentifierPrefix)\(clip.id.uuidString)",
                domainIdentifier: domainIdentifier,
                attributeSet: attr
            )
        }
    }

    /// Syncs up to 200 non-sensitive active clips (pinned first, then most recent) into macOS Spotlight.
    /// Uses incremental per-item diffing + off-main `CSSearchableItem` construction + 600ms debouncing +
    /// generation tokens so unchanged reloads never wake `corespotlightd` and single copies only update 1–2 items.
    public static func syncIndex(items: [ClipItem], enabled: Bool) {
        guard enabled else {
            clearAll()
            return
        }

        let eligible = Array(
            items
                .filter { $0.sensitivity == .standard && $0.deletedAt == nil }
                .sorted { lhs, rhs in
                    if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                    return lhs.createdAt > rhs.createdAt
                }
                .prefix(200)
        )

        var newHashes: [UUID: Int] = Dictionary(minimumCapacity: eligible.count)
        var changedClips: [ClipItem] = []
        let isInitialFullSync = !hasSyncedDomainOnce

        for clip in eligible {
            let hash = itemHash(for: clip)
            newHashes[clip.id] = hash
            if isInitialFullSync || lastIndexedItemHashes[clip.id] != hash {
                changedClips.append(clip)
            }
        }

        var removedIdentifiers: [String] = []
        if !isInitialFullSync {
            for existingID in lastIndexedItemHashes.keys where newHashes[existingID] == nil {
                removedIdentifiers.append("\(itemIdentifierPrefix)\(existingID.uuidString)")
            }
        }

        if !isInitialFullSync && changedClips.isEmpty && removedIdentifiers.isEmpty {
            return
        }

        generation &+= 1
        let token = generation
        activeTask?.cancel()

        let clipsToBuild = changedClips
        let idsToDelete = removedIdentifiers
        let snapshotHashes = newHashes

        activeTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let stillCurrentBeforeWork = await MainActor.run { generation == token }
            guard stillCurrentBeforeWork else { return }

            let searchableItems = buildSearchableItems(from: clipsToBuild)
            guard !Task.isCancelled else { return }
            let stillCurrentBeforeIndex = await MainActor.run { generation == token }
            guard stillCurrentBeforeIndex else { return }

            let index = CSSearchableIndex.default()
            if isInitialFullSync {
                try? await index.deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
                guard !Task.isCancelled else { return }
                let stillCurrentAfterDelete = await MainActor.run { generation == token }
                guard stillCurrentAfterDelete else { return }
                if !searchableItems.isEmpty {
                    try? await index.indexSearchableItems(searchableItems)
                }
            } else {
                if !idsToDelete.isEmpty {
                    try? await index.deleteSearchableItems(withIdentifiers: idsToDelete)
                }
                guard !Task.isCancelled else { return }
                let stillCurrentAfterDelete = await MainActor.run { generation == token }
                guard stillCurrentAfterDelete else { return }
                if !searchableItems.isEmpty {
                    try? await index.indexSearchableItems(searchableItems)
                }
            }

            await MainActor.run {
                if generation == token {
                    lastIndexedItemHashes = snapshotHashes
                    hasSyncedDomainOnce = true
                }
            }
        }
    }

    public static func clearAll() {
        lastIndexedItemHashes.removeAll()
        hasSyncedDomainOnce = false
        generation &+= 1
        activeTask?.cancel()
        activeTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
        }
    }

    /// Cancels any pending Spotlight sync and awaits full deletion of all PasteArc searchable items
    /// before returning (used during Clean Erase / Factory Reset prior to `NSApp.terminate`).
    public static func clearAllAndWait() async {
        lastIndexedItemHashes.removeAll()
        hasSyncedDomainOnce = false
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
    }
}
