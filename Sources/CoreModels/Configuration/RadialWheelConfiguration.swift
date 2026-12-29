import Foundation

/// Customizable per-category configuration for the Shake-to-Morph Radial Wheel (Level-1 + Level-2 Sub-menus).
public struct RadialWheelConfiguration: Codable, Equatable, Sendable {
    public static let minSlices = 2
    public static let maxSlices = 8
    public static let maxSubSlices = 5
    private static let legacyV2StorageKey = "PasteArc.radialWheelConfiguration.v2"
    private static let legacyV3StorageKey = "PasteArc.radialWheelConfiguration.v3"
    private static let legacyV4StorageKey = "PasteArc.radialWheelConfiguration.v4"
    private static let storageKey = "PasteArc.radialWheelConfiguration.v5"

    public var isEnabled: Bool
    public var sensitivity: RadialShakeSensitivity
    public var slicesByKind: [String: [RadialMorphAction]]
    public var subSlicesByParent: [String: [RadialMorphAction]]

    public init(
        isEnabled: Bool = true,
        sensitivity: RadialShakeSensitivity = .balanced,
        slicesByKind: [String: [RadialMorphAction]] = Self.defaultSlicesByCategory(),
        subSlicesByParent: [String: [RadialMorphAction]] = [:]
    ) {
        self.isEnabled = isEnabled
        self.sensitivity = sensitivity
        self.slicesByKind = slicesByKind
        self.subSlicesByParent = subSlicesByParent
    }

    enum CodingKeys: String, CodingKey {
        case isEnabled, sensitivity, slicesByKind, subSlicesByParent
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.sensitivity = try container.decodeIfPresent(RadialShakeSensitivity.self, forKey: .sensitivity) ?? .balanced
        self.slicesByKind = try container.decodeIfPresent([String: [RadialMorphAction]].self, forKey: .slicesByKind) ?? Self.defaultSlicesByCategory()
        self.subSlicesByParent = try container.decodeIfPresent([String: [RadialMorphAction]].self, forKey: .subSlicesByParent) ?? [:]
    }

    public static func defaultSlices(for category: RadialWheelCategory) -> [RadialMorphAction] {
        switch category {
        case .image:
            [.imageResize50, .imageConvertPNG, .imageRemoveBackground, .imageCopyOCR, .imageExtractPalette, .imageSaveAs]
        case .url:
            [.urlStripTrackers, .urlMarkdownLink, .urlCopyDomain, .universalMakeQR, .urlOpenBrowser, .universalPin]
        case .code:
            [.codeFormatJSON, .codeMarkdownFence, .codeBase64Encode, .codeStripComments, .textTrimWhitespace, .universalPin]
        case .color:
            [.colorHEX, .colorOKLCH, .colorRGB, .colorHSL, .colorSwiftUI, .colorCSS]
        case .plainText:
            [.textPlain, .textTitleCase, .textTrimWhitespace, .textSaveAsMarkdown, .textRedactPII, .universalPin]
        case .pdfDocs:
            [.fileExtractText, .fileConvertToMarkdown, .fileCompressPDF, .filePDFToPNG, .fileCopyPath, .universalPin]
        case .media:
            [.fileVideoExtractAudio, .fileVideoThumbnail, .fileVideoCompress, .fileVideoMute, .fileCopyPath, .universalPin]
        case .citation:
            [.citationAPA, .citationToRIS, .citationToCSV, .citationOpenArticle, .fileCopyPath, .universalPin]
        case .file:
            [.fileCopyPath, .fileExtractText, .fileCompressZIP, .fileRevealFinder, .fileOpenDefaultApp, .universalPin]
        }
    }

    public static func defaultSlices(for kind: ClipContentKind) -> [RadialMorphAction] {
        defaultSlices(for: RadialWheelCategory.from(kind: kind))
    }

    public static func defaultSlicesByCategory() -> [String: [RadialMorphAction]] {
        var map: [String: [RadialMorphAction]] = [:]
        for category in RadialWheelCategory.allCases {
            map[category.rawValue] = defaultSlices(for: category)
        }
        return map
    }

    private static func scopedSubKey(parent: RadialMorphAction, category: RadialWheelCategory) -> String {
        "\(category.rawValue)::\(parent.rawValue)"
    }

    public func slices(for category: RadialWheelCategory) -> [RadialMorphAction] {
        let key = category.rawValue
        if let configured = slicesByKind[key], !configured.isEmpty {
            return Array(configured.prefix(Self.maxSlices))
        }
        return Self.defaultSlices(for: category)
    }

    public func slices(for kind: ClipContentKind) -> [RadialMorphAction] {
        slices(for: RadialWheelCategory.from(kind: kind))
    }

    /// Context-aware runtime slice resolution for a specific `ClipItem`.
    /// Automatically selects the item's `RadialWheelCategory` (including `PDF & Docs` and `Video & Audio`)
    /// and swaps inapplicable actions in-place while preserving user ordering and Studio customizations.
    public func resolvedSlices(for item: ClipItem) -> [RadialMorphAction] {
        let category = RadialWheelCategory.from(item: item)
        var resolved = slices(for: category)

        switch category {
        case .pdfDocs:
            let subType = RadialFileSubType.classify(fileURLStrings: item.fileURLStrings)
            switch subType {
            case .pdfBatch:
                replaceInPlace(&resolved, target: .fileExtractText, preferredReplacements: [.fileCombineToPDF, .fileCopyFileSize, .universalQueue], for: item)
                replaceInPlace(&resolved, target: .fileConvertToMarkdown, preferredReplacements: [.fileCopyFileSize, .universalQueue, .fileCopyName], for: item)
            case .documentText:
                replaceInPlace(&resolved, target: .fileCompressPDF, preferredReplacements: [.fileRevealFinder, .fileCopyFileSize, .universalQueue], for: item)
                replaceInPlace(&resolved, target: .filePDFToPNG, preferredReplacements: [.fileOpenDefaultApp, .fileCompressZIP, .fileCopyName], for: item)
            case .pdf:
                break
            default:
                break
            }

        case .media:
            let subType = RadialFileSubType.classify(fileURLStrings: item.fileURLStrings)
            if subType == .audio {
                replaceInPlace(&resolved, target: .fileVideoExtractAudio, preferredReplacements: [.fileAudioConvertM4A, .fileAudioConvertWAV, .fileCopyFileSize], for: item)
                replaceInPlace(&resolved, target: .fileVideoThumbnail, preferredReplacements: [.fileAudioConvertWAV, .fileCopyFileSize, .universalQueue], for: item)
                replaceInPlace(&resolved, target: .fileVideoCompress, preferredReplacements: [.fileAudioInfo, .fileCopySHA256], for: item)
                replaceInPlace(&resolved, target: .fileVideoMute, preferredReplacements: [.fileRevealFinder, .fileOpenDefaultApp], for: item)
            }

        case .citation:
            if item.kind == .file {
                let subType = RadialFileSubType.classify(fileURLStrings: item.fileURLStrings)
                if subType == .citationBatch {
                    replaceInPlace(&resolved, target: .citationOpenArticle, preferredReplacements: [.citationMergeRIS, .citationPRISMAReport], for: item)
                }
            } else {
                replaceInPlace(&resolved, target: .fileCopyPath, preferredReplacements: [.citationCopyDOIs, .citationAuditStats, .universalQueue], for: item)
            }

        case .file:
            let subType = RadialFileSubType.classify(fileURLStrings: item.fileURLStrings)
            switch subType {
            case .archive:
                replaceInPlace(&resolved, target: .fileCompressZIP, preferredReplacements: [.fileUnzipArchive, .universalQueue], for: item)
                replaceInPlace(&resolved, target: .fileExtractText, preferredReplacements: [.fileCopySHA256, .fileCopyFileSize, .universalQueue], for: item)
            case .imageBatch:
                replaceInPlace(&resolved, target: .fileExtractText, preferredReplacements: [.fileCombineToPDF, .fileCopyFileSize, .universalQueue], for: item)
            case .folder:
                replaceInPlace(&resolved, target: .fileExtractText, preferredReplacements: [.fileCopyFolderTree, .fileCopyFileSize, .universalQueue], for: item)
            case .generic:
                replaceInPlace(&resolved, target: .fileExtractText, preferredReplacements: [.fileCopySHA256, .fileCopyFileSize, .universalQueue], for: item)
            case .spreadsheetTabular:
                replaceInPlace(&resolved, target: .fileOpenDefaultApp, preferredReplacements: [.fileConvertToJSON, .fileConvertXLSXToCSV], for: item)
            default:
                break
            }
            if !subType.supportsTextExtraction {
                replaceInPlace(&resolved, target: .fileConvertToMarkdown, preferredReplacements: [.fileCopyFileSize, .universalQueue, .fileCopyName], for: item)
            }

        case .code:
            let trimmed = item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines)
            if resolved.contains(.codeFormatJSON), !Self.looksLikeJSON(trimmed) {
                if Self.looksLikeSQL(trimmed) {
                    replaceInPlace(&resolved, target: .codeFormatJSON, preferredReplacements: [.codeFormatSQL, .textSaveAsMarkdown], for: item)
                } else {
                    replaceInPlace(&resolved, target: .codeFormatJSON, preferredReplacements: [.textSaveAsMarkdown, .textWordCount], for: item)
                }
            }

        default:
            break
        }

        // Final authoritative capability gate: replace or remove any action (including Studio customizations)
        // that cannot validly execute on this specific item.
        // When an ineligible slice owns a Level-2 submenu (e.g. `.imageConvertPNG` on `.png`,
        // `.fileConvertToMarkdown` on `.md`, `.citationToRIS` on `.ris`), promote its first eligible
        // sibling into the exact same slot so the conversion submenu stays directly accessible.
        let fallbackPool = RadialMorphAction.catalog(for: category).filter { candidate in
            RadialActionCapabilityResolver.isEligible(candidate, for: item)
        }
        let existingSubmenuActions = Set(
            resolved
                .filter { RadialActionCapabilityResolver.isEligible($0, for: item) }
                .flatMap { subSlices(for: $0, in: category) }
        )
        var finalSlices: [RadialMorphAction] = []
        for action in resolved {
            if RadialActionCapabilityResolver.isEligible(action, for: item) {
                if !finalSlices.contains(action) {
                    finalSlices.append(action)
                }
            } else if let promotedSibling = subSlices(for: action, in: category).first(where: {
                RadialActionCapabilityResolver.isEligible($0, for: item)
                    && !finalSlices.contains($0)
                    && !resolved.contains($0)
            }) {
                finalSlices.append(promotedSibling)
            } else if let distinctFallback = fallbackPool.first(where: {
                !finalSlices.contains($0)
                    && !resolved.contains($0)
                    && !existingSubmenuActions.contains($0)
            }) {
                finalSlices.append(distinctFallback)
            } else if let replacement = fallbackPool.first(where: { !finalSlices.contains($0) && !resolved.contains($0) }) {
                finalSlices.append(replacement)
            }
        }
        if finalSlices.count < Self.minSlices {
            for candidate in fallbackPool where !finalSlices.contains(candidate) && finalSlices.count < Self.minSlices {
                finalSlices.append(candidate)
            }
        }

        return Array(finalSlices.prefix(Self.maxSlices))
    }

    /// Runtime capability-filtered Level-2 sub-menu variants for a specific `ClipItem`.
    /// Ensures inapplicable sub-actions (e.g. `OCR PDF` on `.docx` or `PNG` on `.png`) are never shown.
    /// Automatically inherits the conversion submenu when a sibling action was promoted to Level-1
    /// because its canonical parent was ineligible (e.g. `JPEG 70%` promoted for `.png`, `To .docx` for `.md`).
    /// Collapses single-item submenus to `[]` so Level-1 dwell triggers the parent action directly.
    public func resolvedSubSlices(for parent: RadialMorphAction, item: ClipItem) -> [RadialMorphAction] {
        let category = RadialWheelCategory.from(item: item)
        let directSubs = subSlices(for: parent, in: category)
        if !directSubs.isEmpty {
            let eligible = directSubs.filter { RadialActionCapabilityResolver.isEligible($0, for: item) }
            return eligible.count > 1 ? Array(eligible.prefix(Self.maxSubSlices)) : []
        }

        // Check if `parent` is the promoted heir of an ineligible Level-1 parent in this category
        let configuredL1 = slices(for: category)
        for originalParent in configuredL1 {
            guard !RadialActionCapabilityResolver.isEligible(originalParent, for: item) else { continue }
            let family = subSlices(for: originalParent, in: category)
            guard !family.isEmpty else { continue }
            let promotedHeir = family.first {
                RadialActionCapabilityResolver.isEligible($0, for: item) && !configuredL1.contains($0)
            }
            if promotedHeir == parent {
                var eligible = family.filter { RadialActionCapabilityResolver.isEligible($0, for: item) }
                if let idx = eligible.firstIndex(of: parent), idx != 0 {
                    let head = eligible.remove(at: idx)
                    eligible.insert(head, at: 0)
                }
                return eligible.count > 1 ? Array(eligible.prefix(Self.maxSubSlices)) : []
            }
        }
        return []
    }

    private func replaceInPlace(
        _ list: inout [RadialMorphAction],
        target: RadialMorphAction,
        preferredReplacements: [RadialMorphAction],
        for item: ClipItem
    ) {
        guard let idx = list.firstIndex(of: target) else { return }
        if let replacement = preferredReplacements.first(where: {
            !list.contains($0) && RadialActionCapabilityResolver.isEligible($0, for: item)
        }) {
            list[idx] = replacement
        }
    }

    private static func looksLikeJSON(_ text: String) -> Bool {
        RadialActionCapabilityResolver.looksLikeJSON(text)
    }

    private static func looksLikeSQL(_ text: String) -> Bool {
        RadialActionCapabilityResolver.looksLikeSQL(text)
    }

    public func subSlices(for parent: RadialMorphAction, in category: RadialWheelCategory? = nil) -> [RadialMorphAction] {
        if let category {
            let scopedKey = Self.scopedSubKey(parent: parent, category: category)
            if let custom = subSlicesByParent[scopedKey] {
                return Array(custom.prefix(Self.maxSubSlices))
            }
        }
        if let custom = subSlicesByParent[parent.rawValue] {
            return Array(custom.prefix(Self.maxSubSlices))
        }
        return Array(parent.subActions(for: category).prefix(Self.maxSubSlices))
    }

    public func subSlices(for parent: RadialMorphAction, in kind: ClipContentKind?) -> [RadialMorphAction] {
        subSlices(for: parent, in: kind.map(RadialWheelCategory.from(kind:)))
    }

    // MARK: - Category-Scoped Mutations

    public mutating func addAction(_ action: RadialMorphAction, to category: RadialWheelCategory) {
        var current = slices(for: category)
        guard current.count < Self.maxSlices, !current.contains(action) else { return }
        current.append(action)
        slicesByKind[category.rawValue] = current
    }

    public mutating func addAction(_ action: RadialMorphAction, to kind: ClipContentKind) {
        addAction(action, to: RadialWheelCategory.from(kind: kind))
    }

    public mutating func insertAction(_ action: RadialMorphAction, at index: Int, in category: RadialWheelCategory) {
        var current = slices(for: category)
        if let existing = current.firstIndex(of: action) {
            let clamped = min(max(index, 0), current.count - 1)
            let moved = current.remove(at: existing)
            current.insert(moved, at: clamped)
            slicesByKind[category.rawValue] = current
            return
        }
        guard current.count < Self.maxSlices else { return }
        let clamped = min(max(index, 0), current.count)
        current.insert(action, at: clamped)
        slicesByKind[category.rawValue] = current
    }

    public mutating func insertAction(_ action: RadialMorphAction, at index: Int, in kind: ClipContentKind) {
        insertAction(action, at: index, in: RadialWheelCategory.from(kind: kind))
    }

    public mutating func removeAction(_ action: RadialMorphAction, from category: RadialWheelCategory) {
        var current = slices(for: category)
        guard current.count > Self.minSlices else { return }
        current.removeAll { $0 == action }
        slicesByKind[category.rawValue] = current
    }

    public mutating func removeAction(_ action: RadialMorphAction, from kind: ClipContentKind) {
        removeAction(action, from: RadialWheelCategory.from(kind: kind))
    }

    public mutating func moveAction(in category: RadialWheelCategory, fromIndex: Int, toIndex: Int) {
        var current = slices(for: category)
        guard current.indices.contains(fromIndex), current.indices.contains(toIndex), fromIndex != toIndex else { return }
        let element = current.remove(at: fromIndex)
        current.insert(element, at: toIndex)
        slicesByKind[category.rawValue] = current
    }

    public mutating func moveAction(in kind: ClipContentKind, fromIndex: Int, toIndex: Int) {
        moveAction(in: RadialWheelCategory.from(kind: kind), fromIndex: fromIndex, toIndex: toIndex)
    }

    public mutating func addSubAction(_ sub: RadialMorphAction, to parent: RadialMorphAction, in category: RadialWheelCategory? = nil, at index: Int? = nil) {
        let storageKey = category.map { Self.scopedSubKey(parent: parent, category: $0) } ?? parent.rawValue
        var current = subSlices(for: parent, in: category)
        if let existing = current.firstIndex(of: sub) {
            if let targetIdx = index {
                let clamped = min(max(targetIdx, 0), current.count - 1)
                let moved = current.remove(at: existing)
                current.insert(moved, at: clamped)
                subSlicesByParent[storageKey] = current
            }
            return
        }
        guard current.count < Self.maxSubSlices else { return }
        let clamped = min(max(index ?? current.count, 0), current.count)
        current.insert(sub, at: clamped)
        subSlicesByParent[storageKey] = current
    }

    public mutating func removeSubAction(_ sub: RadialMorphAction, from parent: RadialMorphAction, in category: RadialWheelCategory? = nil) {
        let storageKey = category.map { Self.scopedSubKey(parent: parent, category: $0) } ?? parent.rawValue
        var current = subSlices(for: parent, in: category)
        current.removeAll { $0 == sub }
        subSlicesByParent[storageKey] = current
    }

    public mutating func moveSubAction(in parent: RadialMorphAction, category: RadialWheelCategory? = nil, fromIndex: Int, toIndex: Int) {
        let storageKey = category.map { Self.scopedSubKey(parent: parent, category: $0) } ?? parent.rawValue
        var current = subSlices(for: parent, in: category)
        guard current.indices.contains(fromIndex), current.indices.contains(toIndex), fromIndex != toIndex else { return }
        let element = current.remove(at: fromIndex)
        current.insert(element, at: toIndex)
        subSlicesByParent[storageKey] = current
    }

    public mutating func resetCategory(_ category: RadialWheelCategory) {
        slicesByKind[category.rawValue] = Self.defaultSlices(for: category)
        for act in RadialMorphAction.catalog(for: category) {
            subSlicesByParent.removeValue(forKey: Self.scopedSubKey(parent: act, category: category))
            subSlicesByParent.removeValue(forKey: act.rawValue)
        }
    }

    public mutating func resetKind(_ kind: ClipContentKind) {
        resetCategory(RadialWheelCategory.from(kind: kind))
    }

    public mutating func resetAll() {
        isEnabled = true
        sensitivity = .balanced
        slicesByKind = Self.defaultSlicesByCategory()
        subSlicesByParent = [:]
    }

    public static func load(from defaults: UserDefaults = .standard) -> RadialWheelConfiguration {
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(RadialWheelConfiguration.self, from: data) {
            return decoded
        }
        // Seamless v4 -> v5 migration: preserve all 8 existing user categories & submenus
        // while seeding the new `citation` category with its defaults.
        if let v4Data = defaults.data(forKey: legacyV4StorageKey),
           var migrated = try? JSONDecoder().decode(RadialWheelConfiguration.self, from: v4Data) {
            if migrated.slicesByKind[RadialWheelCategory.citation.rawValue] == nil {
                migrated.slicesByKind[RadialWheelCategory.citation.rawValue] = defaultSlices(for: .citation)
            }
            migrated.save(to: defaults)
            return migrated
        }
        // Seamless v3 -> v5 migration: preserve all existing user slice/submenu customizations
        // while seeding `pdfDocs`, `media`, and `citation` with their defaults.
        if let v3Data = defaults.data(forKey: legacyV3StorageKey),
           var migrated = try? JSONDecoder().decode(RadialWheelConfiguration.self, from: v3Data) {
            if migrated.slicesByKind[RadialWheelCategory.pdfDocs.rawValue] == nil {
                migrated.slicesByKind[RadialWheelCategory.pdfDocs.rawValue] = defaultSlices(for: .pdfDocs)
            }
            if migrated.slicesByKind[RadialWheelCategory.media.rawValue] == nil {
                migrated.slicesByKind[RadialWheelCategory.media.rawValue] = defaultSlices(for: .media)
            }
            if migrated.slicesByKind[RadialWheelCategory.citation.rawValue] == nil {
                migrated.slicesByKind[RadialWheelCategory.citation.rawValue] = defaultSlices(for: .citation)
            }
            migrated.save(to: defaults)
            return migrated
        }
        if let legacyData = defaults.data(forKey: legacyV2StorageKey),
           let legacy = try? JSONDecoder().decode(RadialWheelConfiguration.self, from: legacyData) {
            let migrated = RadialWheelConfiguration(
                isEnabled: legacy.isEnabled,
                sensitivity: legacy.sensitivity
            )
            migrated.save(to: defaults)
            return migrated
        }
        return RadialWheelConfiguration()
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let encoded = try? JSONEncoder().encode(self) {
            defaults.set(encoded, forKey: Self.storageKey)
        }
    }
}
