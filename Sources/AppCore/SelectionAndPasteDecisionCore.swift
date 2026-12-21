import AppKit
import Foundation
import ContentIntelligence
import CoreModels
import PasteDispatch

/// Pure, AppKit-window-free multi-select state & range calculation engine.
/// Extracted from `AppCoordinator+SelectionAndSequence` so selection invariants are 100% testable in `AppCore`.
public enum MultiSelectSelectionCore {
    public struct ToggleResult: Equatable, Sendable {
        public let selectedIDs: Set<UUID>
        public let selectedOrder: [UUID]
        public let anchorIndex: Int?
        public let isMultiSelectMode: Bool
    }

    public struct RangeResult: Equatable, Sendable {
        public let selectedIDs: Set<UUID>
        public let selectedOrder: [UUID]
        public let anchorIndex: Int
        public let selectedIndex: Int
        public let selectedClipID: UUID
        public let isMultiSelectMode: Bool
    }

    public static func toggle(
        itemID: UUID,
        currentFocusID: UUID?,
        includeCurrentFocusIfStarting: Bool,
        visualIDs: [UUID],
        selectedIDs: Set<UUID>,
        selectedOrder: [UUID],
        existingAnchorIndex: Int?
    ) -> ToggleResult {
        var nextIDs = selectedIDs
        var nextOrder = selectedOrder
        if includeCurrentFocusIfStarting,
           nextIDs.isEmpty,
           let focusID = currentFocusID,
           focusID != itemID {
            nextIDs.insert(focusID)
            nextOrder.append(focusID)
        }
        if nextIDs.contains(itemID) {
            nextIDs.remove(itemID)
            nextOrder.removeAll { $0 == itemID }
        } else {
            nextIDs.insert(itemID)
            nextOrder.append(itemID)
        }
        let anchor = visualIDs.firstIndex(of: itemID) ?? existingAnchorIndex
        return ToggleResult(
            selectedIDs: nextIDs,
            selectedOrder: nextOrder,
            anchorIndex: anchor,
            isMultiSelectMode: !nextIDs.isEmpty
        )
    }

    public static func selectRange(
        existingAnchorIndex: Int?,
        currentSelectedIndex: Int,
        targetIndex: Int,
        visualIDs: [UUID]
    ) -> RangeResult? {
        guard !visualIDs.isEmpty, targetIndex >= 0, targetIndex < visualIDs.count else { return nil }
        let anchor = min(max(existingAnchorIndex ?? currentSelectedIndex, 0), visualIDs.count - 1)
        let range = anchor <= targetIndex ? Array(anchor...targetIndex) : Array(targetIndex...anchor).reversed()
        let rangeIDs = range.map { visualIDs[$0] }
        let idSet = Set(rangeIDs)
        return RangeResult(
            selectedIDs: idSet,
            selectedOrder: rangeIDs,
            anchorIndex: anchor,
            selectedIndex: targetIndex,
            selectedClipID: visualIDs[targetIndex],
            isMultiSelectMode: !idSet.isEmpty
        )
    }

    public static func orderedSelectedClips(
        visualItems: [ClipItem],
        selectedOrder: [UUID],
        selectedIDs: Set<UUID>
    ) -> [ClipItem] {
        let lookup = Dictionary(uniqueKeysWithValues: visualItems.map { ($0.id, $0) })
        let ordered = selectedOrder.compactMap { lookup[$0] }
        if !ordered.isEmpty { return ordered }
        return visualItems.filter { selectedIDs.contains($0.id) }
    }

    public static func isMergeTextEligible(_ item: ClipItem) -> Bool {
        if item.kind != .image && item.kind != .file { return true }
        if item.kind == .image,
           let ocr = item.ocrText,
           !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }
}

/// Deterministic strategy planner for Multi-Select commit (`Return` / `⌘C`).
public enum MultiSelectCommitPlanner {
    public enum Plan: Equatable, Sendable {
        case empty
        case single(ClipItem)
        case allFiles
        case allText
        case sequentialAutoPaste
        case multiMediaCopy
        case handoffToSequence
    }

    public static func plan(
        chosen: [ClipItem],
        triggerAutoPaste: Bool,
        autoPasteReady: Bool
    ) -> Plan {
        guard !chosen.isEmpty else { return .empty }
        if chosen.count == 1, let only = chosen.first {
            return .single(only)
        }
        let allFiles = chosen.allSatisfy { $0.kind == .file }
        if allFiles { return .allFiles }
        let allText = chosen.allSatisfy { $0.kind != .file && $0.kind != .image }
        if allText { return .allText }
        if triggerAutoPaste && autoPasteReady { return .sequentialAutoPaste }
        let allMediaOrFiles = chosen.allSatisfy { $0.kind == .file || $0.kind == .image }
        if allMediaOrFiles { return .multiMediaCopy }
        return .handoffToSequence
    }
}

/// Pure Context-Aware Auto-Rule & secondary-format resolution engine.
public enum ContextPasteResolutionCore {
    /// Resolves secondary/alternate format mode (`Shift+Return`, Plain/Rich pill):
    /// inverts `defaultPlainTextPaste` on `.richText` so users can still paste formatting on demand.
    public static func secondaryFormatAsPlainText(
        for item: ClipItem,
        defaultPlainTextPaste: Bool
    ) -> Bool {
        if item.kind == .richText && defaultPlainTextPaste {
            return false
        }
        return true
    }

    /// Resolves any matching Context-Aware Auto-Rule for the current destination app and clip kind.
    public static func resolvePasteRequest(
        for item: ClipItem,
        asPlainText: Bool,
        applyDefaultPlainText: Bool,
        defaultPlainTextPaste: Bool,
        contextAutoRulesEnabled: Bool,
        activeForegroundBundleID: String?,
        rules: [ContextPasteRule],
        analyzer: any ContentAnalyzing
    ) -> (request: PasteRequest, ruleBadge: String?) {
        let supportsDefaultPlain = (item.kind != .image && item.kind != .file)
        let fallbackPlain = asPlainText || (applyDefaultPlainText && defaultPlainTextPaste && supportsDefaultPlain)
        guard contextAutoRulesEnabled,
              !asPlainText,
              item.sensitivity != .sensitiveSecret,
              let rule = ContextPasteRulesEngine.match(
                for: item.kind,
                destinationBundleID: activeForegroundBundleID,
                rules: rules
              ) else {
            return (PasteRequest(item: item, asPlainText: fallbackPlain), nil)
        }
        switch rule.action {
        case .forcePlainText:
            return (PasteRequest(item: item, asPlainText: true), rule.action.shortBadge)
        case .shellEscapePath:
            let urls = item.fileURLStrings.compactMap { URL(string: $0) }
            let escaped = urls.isEmpty
                ? RadialActionEngine.shellEscapedPath(item.plainTextPreview)
                : urls.map { RadialActionEngine.shellEscapedPath($0.path) }.joined(separator: " ")
            return (PasteRequest(item: item, asPlainText: true, overrideText: escaped), rule.action.shortBadge)
        case .colorToHex:
            if let color = analyzer.detectColor(in: item.plainTextPreview) {
                return (PasteRequest(item: item, asPlainText: true, overrideText: color.hexString), rule.action.shortBadge)
            }
            return (PasteRequest(item: item, asPlainText: fallbackPlain), nil)
        case .stripURLTrackers:
            let cleaned = analyzer.apply(.stripURLTrackers, to: item.plainTextPreview)
            if cleaned != item.plainTextPreview {
                return (PasteRequest(item: item, asPlainText: true, overrideText: cleaned), rule.action.shortBadge)
            }
            return (PasteRequest(item: item, asPlainText: fallbackPlain), nil)
        case .trimWhitespace:
            let trimmed = analyzer.apply(.trimWhitespace, to: item.plainTextPreview)
            return (PasteRequest(item: item, asPlainText: true, overrideText: trimmed), rule.action.shortBadge)
        }
    }
}
