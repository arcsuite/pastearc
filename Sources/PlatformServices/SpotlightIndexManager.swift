@preconcurrency import CoreSpotlight
import Foundation
import UniformTypeIdentifiers
import CoreModels

/// Opt-in, privacy-first `CoreSpotlight` indexer for PasteArc.
/// Strictly NEVER indexes `.sensitiveSecret`, `.transient`, or trashed clips.
@MainActor
public enum SpotlightIndexManager {
    private static let domainIdentifier = "com.pastearc.clips"
    private static let itemIdentifierPrefix = "pastearc.clip."
    private static var activeTask: Task<Void, Never>?
    private static var generation: UInt64 = 0
    private static var lastIndexedFingerprint: Int?

    /// Extracts the `ClipItem.id` UUID from a `CSSearchableItemActivityIdentifier` delivered by Spotlight.
    public static func clipID(fromActivityIdentifier identifier: String) -> UUID? {
        guard identifier.hasPrefix(itemIdentifierPrefix) else { return nil }
        let rawUUID = String(identifier.dropFirst(itemIdentifierPrefix.count))
        return UUID(uuidString: rawUUID)
    }

    /// Syncs up to 200 non-sensitive active clips (pinned first, then most recent) into macOS Spotlight.
    /// Uses fingerprinting + 600ms debouncing + generation tokens + task cancellation so unchanged reloads
    /// never wake `corespotlightd`, rapid copies never thrash CoreSpotlight, and `clearAll()` never races.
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

        var hasher = Hasher()
        hasher.combine(eligible.count)
        for clip in eligible {
            hasher.combine(clip.id)
            hasher.combine(clip.isPinned)
            hasher.combine(clip.title)
            hasher.combine(clip.plainTextPreview.prefix(80))
            hasher.combine(clip.ocrText?.prefix(60))
        }
        let fingerprint = hasher.finalize()
        if lastIndexedFingerprint == fingerprint {
            return
        }

        generation &+= 1
        let token = generation
        activeTask?.cancel()

        let searchableItems: [CSSearchableItem] = eligible.map { clip in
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

        activeTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let stillCurrentBeforeDelete = await MainActor.run { generation == token }
            guard stillCurrentBeforeDelete else { return }
            let index = CSSearchableIndex.default()
            try? await index.deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
            guard !Task.isCancelled else { return }
            let stillCurrent = await MainActor.run { generation == token }
            guard stillCurrent else { return }
            if !searchableItems.isEmpty {
                try? await index.indexSearchableItems(searchableItems)
            }
            await MainActor.run {
                if generation == token {
                    lastIndexedFingerprint = fingerprint
                }
            }
        }
    }

    public static func clearAll() {
        lastIndexedFingerprint = nil
        generation &+= 1
        activeTask?.cancel()
        activeTask = Task {
            guard !Task.isCancelled else { return }
            try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
        }
    }
}
