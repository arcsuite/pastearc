import Foundation
import ContentIntelligence
import CoreModels

/// Atomic, value-typed snapshot of all active collection & search filters in `AppCoordinator`.
/// Mutating multiple filter dimensions through `AppCoordinator.updateFilter(_:)` diffs once
/// and triggers at most a single reload — eliminating boolean suppression flags.
public struct CollectionFilterState: Equatable, Sendable {
    public var searchText: String = ""
    public var selectedKind: ClipContentKind? = nil
    public var selectedPinboardID: UUID? = nil
    public var selectedSmartPinboard: SmartPinboard? = nil
    public var showPinnedOnly: Bool = false
    public var showRecentlyDeleted: Bool = false
    public var hasOCROnly: Bool = false
    public var timeMachineMinutesBack: Double = 0
    public var sourceAppFilter: String? = nil

    public init() {}
}

/// Reload behavior for atomic `AppCoordinator.updateFilter(reload:_:)` mutations.
public enum FilterReloadPolicy: Equatable, Sendable {
    /// Automatically picks debounced search, debounced timeline, in-memory smart filter, or immediate SQLite reload based on diff.
    case automatic
    /// Updates state only; caller performs its own `reloadItems()` / `reloadVisibleClips()`.
    case none
    /// Forces an immediate SQLite reload regardless of which fields changed.
    case immediate(animateScroll: Bool)
}

/// Deterministic side-effect plan produced by diffing two `CollectionFilterState` snapshots.
public enum FilterTransitionAction: Equatable, Sendable {
    case noOp
    case immediateReload(animateScroll: Bool, resetSelection: Bool)
    case immediateSearchClearReload
    case debouncedSearchReload
    case debouncedTimelineReload(returningToLive: Bool)
    case smartPinboardReload(needsSQLiteReload: Bool)
    case fullReload(clearMultiSelection: Bool)
    case reconcileSelectionOnly(clearMultiSelection: Bool)
}

/// Pure, unit-testable planner for atomic filter transitions in `AppCoordinator.updateFilter`.
public enum FilterTransitionPlanner: Sendable {
    public static func plan(
        old: CollectionFilterState,
        next: CollectionFilterState,
        reload: FilterReloadPolicy
    ) -> FilterTransitionAction {
        guard next != old else {
            if case .immediate(let animateScroll) = reload {
                return .immediateReload(animateScroll: animateScroll, resetSelection: false)
            }
            return .noOp
        }

        switch reload {
        case .none:
            return .noOp
        case .immediate(let animateScroll):
            return .immediateReload(animateScroll: animateScroll, resetSelection: true)
        case .automatic:
            break
        }

        let searchChanged = next.searchText != old.searchText
        let kindChanged = next.selectedKind != old.selectedKind
        let pinboardChanged = next.selectedPinboardID != old.selectedPinboardID
        let smartChanged = next.selectedSmartPinboard != old.selectedSmartPinboard
        let pinnedChanged = next.showPinnedOnly != old.showPinnedOnly
        let trashChanged = next.showRecentlyDeleted != old.showRecentlyDeleted
        let ocrChanged = next.hasOCROnly != old.hasOCROnly
        let timelineChanged = next.timeMachineMinutesBack != old.timeMachineMinutesBack
        let appChanged = next.sourceAppFilter != old.sourceAppFilter
        let sqliteFieldChanged = kindChanged || pinboardChanged || pinnedChanged || trashChanged || ocrChanged || appChanged

        if searchChanged && !sqliteFieldChanged && !smartChanged && !timelineChanged {
            if next.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .immediateSearchClearReload
            }
            return .debouncedSearchReload
        }

        if timelineChanged && !sqliteFieldChanged && !smartChanged && !searchChanged {
            let returningToLive = (next.timeMachineMinutesBack == 0 && old.timeMachineMinutesBack > 0)
            return .debouncedTimelineReload(returningToLive: returningToLive)
        }

        if smartChanged && !sqliteFieldChanged && !searchChanged && !timelineChanged {
            let needsSQLite = next.showPinnedOnly || next.showRecentlyDeleted || next.selectedPinboardID != nil
            return .smartPinboardReload(needsSQLiteReload: needsSQLite)
        }

        let shouldClearMulti = kindChanged || smartChanged || ocrChanged || appChanged || searchChanged
        if sqliteFieldChanged || searchChanged || timelineChanged {
            return .fullReload(clearMultiSelection: shouldClearMulti)
        }
        return .reconcileSelectionOnly(clearMultiSelection: shouldClearMulti)
    }
}

/// Pure, deterministic collection tab cycling, naming, and selection reconciliation engine.
public enum CollectionNavigationCore: Sendable {
    public struct CollectionTabTarget: Equatable, Sendable {
        public let pinnedOnly: Bool
        public let recentlyDeleted: Bool
        public let pinboardID: UUID?

        public init(pinnedOnly: Bool, recentlyDeleted: Bool, pinboardID: UUID?) {
            self.pinnedOnly = pinnedOnly
            self.recentlyDeleted = recentlyDeleted
            self.pinboardID = pinboardID
        }
    }

    public struct ReconciledSelection: Equatable, Sendable {
        public let selectedIndex: Int
        public let selectedClipID: UUID?
        public let resetAnchor: Bool
    }

    public static func activeCollectionName(
        showRecentlyDeleted: Bool,
        selectedSmartPinboard: SmartPinboard?,
        showPinnedOnly: Bool,
        selectedPinboardID: UUID?,
        pinboards: [Pinboard]
    ) -> String {
        if showRecentlyDeleted { return "Trash" }
        if let smart = selectedSmartPinboard { return smart.displayName }
        if showPinnedOnly { return "Pinned" }
        if let id = selectedPinboardID, let board = pinboards.first(where: { $0.id == id }) {
            return board.name
        }
        return "All Clips"
    }

    public static func nextCollectionTab(
        forward: Bool,
        showRecentlyDeleted: Bool,
        showPinnedOnly: Bool,
        selectedPinboardID: UUID?,
        pinboards: [Pinboard]
    ) -> CollectionTabTarget {
        enum Tab: Equatable { case all, pinned, board(UUID), trash }
        var tabs: [Tab] = [.all, .pinned]
        tabs.append(contentsOf: pinboards.map { .board($0.id) })
        tabs.append(.trash)

        let current: Tab
        if showRecentlyDeleted {
            current = .trash
        } else if showPinnedOnly {
            current = .pinned
        } else if let bid = selectedPinboardID {
            current = .board(bid)
        } else {
            current = .all
        }

        let idx = tabs.firstIndex(of: current) ?? 0
        let nextIdx = (idx + (forward ? 1 : -1) + tabs.count) % tabs.count
        switch tabs[nextIdx] {
        case .all: return CollectionTabTarget(pinnedOnly: false, recentlyDeleted: false, pinboardID: nil)
        case .pinned: return CollectionTabTarget(pinnedOnly: true, recentlyDeleted: false, pinboardID: nil)
        case .board(let id): return CollectionTabTarget(pinnedOnly: false, recentlyDeleted: false, pinboardID: id)
        case .trash: return CollectionTabTarget(pinnedOnly: false, recentlyDeleted: true, pinboardID: nil)
        }
    }

    public static func reconcileSelection(
        visualIDs: [UUID],
        preferringID: UUID?,
        currentIndex: Int
    ) -> ReconciledSelection {
        guard !visualIDs.isEmpty else {
            return ReconciledSelection(selectedIndex: 0, selectedClipID: nil, resetAnchor: true)
        }
        if let targetID = preferringID, let idx = visualIDs.firstIndex(of: targetID) {
            return ReconciledSelection(selectedIndex: idx, selectedClipID: targetID, resetAnchor: false)
        }
        let clamped = min(max(currentIndex, 0), visualIDs.count - 1)
        return ReconciledSelection(selectedIndex: clamped, selectedClipID: visualIDs[clamped], resetAnchor: false)
    }
}

/// Pure RAM-only ephemeral secret vault policy (deduplication, cap, TTL expiry, and filter matching).
public enum EphemeralSecretVaultCore: Sendable {
    public struct NextExpiry: Equatable, Sendable {
        public let clipID: UUID
        public let expiresAt: Date
        public let preSnapDelaySeconds: TimeInterval
    }

    public static func pruneExpired(_ secrets: [ClipItem], now: Date) -> [ClipItem] {
        secrets.filter { secret in
            if let exp = secret.expiresAt, exp <= now { return false }
            return true
        }
    }

    public static func insertSecret(_ item: ClipItem, into secrets: [ClipItem], maxCount: Int = 20) -> [ClipItem] {
        var next = secrets.filter { $0.contentHash != item.contentHash }
        next.insert(item, at: 0)
        if next.count > maxCount {
            return Array(next.prefix(maxCount))
        }
        return next
    }

    public static func filterActiveSecrets(
        _ secrets: [ClipItem],
        now: Date,
        filter: CollectionFilterState,
        trimmedSearch: String,
        cutoffBefore: Date?
    ) -> [ClipItem] {
        let live = pruneExpired(secrets, now: now)
        guard !filter.showRecentlyDeleted,
              !filter.showPinnedOnly,
              filter.selectedPinboardID == nil,
              !filter.hasOCROnly else {
            return []
        }
        return live.filter { secret in
            if let cutoffBefore, secret.createdAt > cutoffBefore { return false }
            if let kindFilter = filter.selectedKind, secret.kind != kindFilter { return false }
            if let appFilter = filter.sourceAppFilter, !appFilter.isEmpty,
               (secret.sourceAppName ?? "").localizedCaseInsensitiveCompare(appFilter) != .orderedSame { return false }
            if !trimmedSearch.isEmpty && !SearchTextNormalizer.matches(query: trimmedSearch, in: secret) { return false }
            return true
        }
    }

    public static func nextExpiringSecret(in clips: [ClipItem], now: Date) -> NextExpiry? {
        let soonest = clips
            .compactMap { clip -> (ClipItem, Date)? in
                guard !clip.isPinned, let exp = clip.expiresAt, exp > now else { return nil }
                return (clip, exp)
            }
            .min(by: { $0.1 < $1.1 })
        guard let (clip, exp) = soonest else { return nil }
        let delay = max(0.1, exp.timeIntervalSince(now) - 0.38)
        return NextExpiry(clipID: clip.id, expiresAt: exp, preSnapDelaySeconds: delay)
    }
}

/// Pure Smart Pinboard count aggregator (zero coordinator coupling).
public enum SmartPinboardCounterCore: Sendable {
    public static func computeCounts(in source: [ClipItem], now: Date) -> [SmartPinboard: Int] {
        var counts: [SmartPinboard: Int] = [:]
        for board in SmartPinboard.allCases { counts[board] = 0 }
        for item in source {
            for board in SmartPinboard.allCases where board.matches(item, now: now) {
                counts[board, default: 0] += 1
            }
        }
        return counts
    }
}
