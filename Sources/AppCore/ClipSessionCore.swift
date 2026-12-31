import Foundation
import Observation
import CoreModels
import StorageEngine

/// Atomic undo record for Mutation-First soft-delete batches.
public struct UndoDeleteTransaction: Equatable, Sendable {
    public let id: UUID
    public let clipIDs: [UUID]
    public let snapshots: [ClipItem]
    public let createdAt: Date

    public init(clipIDs: [UUID], snapshots: [ClipItem], createdAt: Date = Date()) {
        self.id = UUID()
        self.clipIDs = clipIDs
        self.snapshots = snapshots
        self.createdAt = createdAt
    }
}

/// Isolated `@Observable` store for transient visual feedback (toasts, shimmers, ambient pulses)
/// so updating a toast or shimmer NEVER invalidates clip list views.
@MainActor
@Observable
public final class TransientFeedbackStore {
    public static let reassemblyDuration: Duration = .milliseconds(720)

    public var toastBanner: String?
    public var ambientPulseTrigger: Int = 0
    public var lastCaptureTint: (r: Double, g: Double, b: Double)?
    public var lastActionShimmerClipID: UUID?
    public var lastActionShimmerTrigger: Int = 0
    public private(set) var dissolvingClipIDs: Set<UUID> = []
    public private(set) var dissolvingClipStartDates: [UUID: Date] = [:]
    public private(set) var reassemblingClipIDs: Set<UUID> = []
    public private(set) var reassemblingClipStartDates: [UUID: Date] = [:]

    public init() {}

    /// Marks an expiring or trashed clip for the dissolve animation without invalidating `AppCoordinator`.
    public func markDissolving(id: UUID) {
        dissolvingClipStartDates[id] = Date()
        dissolvingClipIDs.insert(id)
    }

    /// Marks a batch of clips for simultaneous dissolve animation.
    public func markDissolving(ids: some Collection<UUID>) {
        let start = Date()
        for id in ids {
            dissolvingClipStartDates[id] = start
            dissolvingClipIDs.insert(id)
        }
    }

    /// Clears a clip's dissolve animation state.
    public func clearDissolving(id: UUID) {
        dissolvingClipIDs.remove(id)
        dissolvingClipStartDates.removeValue(forKey: id)
    }

    /// Clears a batch of clips from dissolve animation state.
    public func clearDissolving(ids: some Collection<UUID>) {
        for id in ids {
            dissolvingClipIDs.remove(id)
            dissolvingClipStartDates.removeValue(forKey: id)
        }
    }

    /// Marks restored clips for the brief reassembly shimmer without invalidating `AppCoordinator`.
    public func markReassembling(ids: some Collection<UUID>) {
        let idList = Array(ids)
        guard !idList.isEmpty else { return }
        let start = Date()
        for id in idList {
            reassemblingClipStartDates[id] = start
        }
        reassemblingClipIDs.formUnion(idList)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.reassemblyDuration)
            guard let self else { return }
            for id in idList where self.reassemblingClipStartDates[id] == start {
                self.reassemblingClipIDs.remove(id)
                self.reassemblingClipStartDates.removeValue(forKey: id)
            }
        }
    }
}

/// Monotonic scroll-to-start intent emitted whenever the stage's dataset context changes
/// (Pinboard switch, Type/App/OCR filter, Grouping mode, Timeline scrub, Search, or Reopen).
public struct StageScrollResetRequest: Equatable, Sendable {
    public let id: UInt64
    public let animated: Bool

    public init(id: UInt64 = 0, animated: Bool = true) {
        self.id = id
        self.animated = animated
    }
}

/// Monotonic scroll-to-item intent emitted by keyboard navigation or explicit programmatic focus
/// (distinct from mouse clicks so clicking a visible card never yanks the scroll viewport).
public struct StageScrollRevealRequest: Equatable, Sendable {
    public let id: UInt64
    public let clipID: UUID
    public let index: Int
    public let animated: Bool

    public init(id: UInt64, clipID: UUID, index: Int, animated: Bool = true) {
        self.id = id
        self.clipID = clipID
        self.index = index
        self.animated = animated
    }
}

/// Isolated `@Observable` store for focus index, active clip ID, multi-select, and scroll intents
/// so keyboard navigation or scroll resets do not invalidate unrelated settings/catalog observers.
@MainActor
@Observable
public final class SelectionStateStore {
    public var isMultiSelectMode: Bool = false
    public var selectedClipIDs: Set<UUID> = []
    public var selectedClipOrder: [UUID] = []
    public var selectionAnchorIndex: Int? = nil
    public var selectedClipID: UUID? = nil
    public var selectedIndex: Int = 0
    public var scrollResetRequest: StageScrollResetRequest = StageScrollResetRequest()
    public var scrollRevealRequest: StageScrollRevealRequest? = nil

    @ObservationIgnored private var scrollTokenCounter: UInt64 = 0

    public init() {}

    public func requestScrollToStart(animated: Bool = true) {
        scrollTokenCounter &+= 1
        scrollResetRequest = StageScrollResetRequest(id: scrollTokenCounter, animated: animated)
    }

    public func requestScrollReveal(clipID: UUID, index: Int, animated: Bool = true) {
        scrollTokenCounter &+= 1
        scrollRevealRequest = StageScrollRevealRequest(
            id: scrollTokenCounter,
            clipID: clipID,
            index: index,
            animated: animated
        )
    }
}

/// Isolated `@Observable` store for modal/inspector/lightbox/template overlays
/// so opening or closing overlays does not invalidate catalog or filter observers on `AppCoordinator`.
@MainActor
@Observable
public final class OverlayStateStore {
    public var inspectedItem: ClipItem? {
        didSet {
            if inspectedItem == nil { isEditingInsideInspector = false }
        }
    }
    public var isEditingInsideInspector: Bool = false
    public var templateItemToFill: ClipItem?
    public var showNewSnippetSheet: Bool = false
    public var lightboxImageItem: ClipItem?
    public var showFeatureGuide: Bool = false
    public var featureGuideStep: Int = 0
    public var showShortcutsSheet: Bool = false

    public init() {}
}

/// Fingerprint identifying the exact inputs to clip filtering & grouping projections.
public struct ClipProjectionKey: Equatable, Sendable {
    public let catalogRevision: UInt64
    public let showRecentlyDeleted: Bool
    public let selectedKind: ClipContentKind?
    public let selectedSmartPinboard: SmartPinboard?
    public let hasOCROnly: Bool
    public let timeMachineBucket: Int
    public let searchText: String
    public let sourceAppFilter: String?
    public let groupingMode: ClipGroupingMode
    public let usageRevision: UInt64

    public init(
        catalogRevision: UInt64,
        showRecentlyDeleted: Bool,
        selectedKind: ClipContentKind?,
        selectedSmartPinboard: SmartPinboard? = nil,
        hasOCROnly: Bool,
        timeMachineMinutesBack: Double,
        searchText: String,
        sourceAppFilter: String?,
        groupingMode: ClipGroupingMode,
        usageRevision: UInt64
    ) {
        self.catalogRevision = catalogRevision
        self.showRecentlyDeleted = showRecentlyDeleted
        self.selectedKind = selectedKind
        self.selectedSmartPinboard = selectedSmartPinboard
        self.hasOCROnly = hasOCROnly
        self.timeMachineBucket = Int(timeMachineMinutesBack.rounded())
        self.searchText = searchText
        self.sourceAppFilter = sourceAppFilter
        self.groupingMode = groupingMode
        self.usageRevision = usageRevision
    }
}

/// O(1) memoized projection engine eliminating repeated filter/sort/group work inside SwiftUI `body`.
@MainActor
public final class ClipProjectionCache {
    private var lastKey: ClipProjectionKey?
    private var cachedDisplayed: [ClipItem] = []
    private var cachedGrouped: [(title: String, items: [ClipItem])] = []
    private var cachedVisual: [ClipItem] = []

    public init() {}

    public func invalidate() {
        lastKey = nil
    }

    public func resolve(
        key: ClipProjectionKey,
        activeItems: [ClipItem],
        trashItems: [ClipItem],
        timeMachineMinutesBack: Double,
        usageCount: (ClipItem) -> Int
    ) -> (displayed: [ClipItem], grouped: [(title: String, items: [ClipItem])], visual: [ClipItem]) {
        if key == lastKey {
            return (cachedDisplayed, cachedGrouped, cachedVisual)
        }

        var base = key.showRecentlyDeleted ? trashItems : activeItems
        if key.showRecentlyDeleted {
            if let kindFilter = key.selectedKind {
                base = base.filter { $0.kind == kindFilter }
            }
            if key.hasOCROnly {
                base = base.filter { !($0.ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            if timeMachineMinutesBack > 0 {
                let cutoff = Date().addingTimeInterval(-timeMachineMinutesBack * 60.0)
                base = base.filter { $0.createdAt <= cutoff }
            }
            let trimmed = key.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                base = base.filter { SearchTextNormalizer.matches(query: trimmed, in: $0) }
            }
        } else if let smartBoard = key.selectedSmartPinboard {
            let now = Date()
            base = base.filter { smartBoard.matches($0, now: now) }
        }
        if let appFilter = key.sourceAppFilter, !appFilter.isEmpty {
            base = base.filter { ($0.sourceAppName ?? "").localizedCaseInsensitiveCompare(appFilter) == .orderedSame }
        }

        let grouped: [(title: String, items: [ClipItem])]
        switch key.groupingMode {
        case .timeline:
            grouped = [("", base)]
        case .mostUsed:
            let sorted = base.sorted { lhs, rhs in
                let lc = usageCount(lhs)
                let rc = usageCount(rhs)
                if lc != rc { return lc > rc }
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            let frequent = sorted.filter { usageCount($0) > 0 }
            let rest = sorted.filter { usageCount($0) == 0 }
            var sections: [(String, [ClipItem])] = []
            if !frequent.isEmpty { sections.append(("Frequently Pasted", frequent)) }
            if !rest.isEmpty { sections.append(("Recent", rest)) }
            grouped = sections.isEmpty ? [("", sorted)] : sections
        case .byDay:
            let cal = Calendar.current
            let groups = Dictionary(grouping: base) { item -> String in
                if cal.isDateInToday(item.lastUsedAt) { return "Today" }
                if cal.isDateInYesterday(item.lastUsedAt) { return "Yesterday" }
                return "Earlier"
            }
            grouped = ["Today", "Yesterday", "Earlier"].compactMap { label in
                guard let vals = groups[label], !vals.isEmpty else { return nil }
                return (label, vals)
            }
        case .byApp:
            if key.sourceAppFilter != nil {
                grouped = [("", base)]
            } else {
                let groups = Dictionary(grouping: base) { $0.sourceAppName ?? "Other Apps" }
                grouped = groups.keys.sorted().compactMap { label in
                    guard let vals = groups[label], !vals.isEmpty else { return nil }
                    return (label, vals)
                }
            }
        case .byKind:
            if key.selectedKind != nil {
                grouped = [("", base)]
            } else {
                let groups = Dictionary(grouping: base) { $0.kind.displayName }
                grouped = groups.keys.sorted().compactMap { label in
                    guard let vals = groups[label], !vals.isEmpty else { return nil }
                    return (label, vals)
                }
            }
        }

        let visual = grouped.flatMap(\.items)
        self.lastKey = key
        self.cachedDisplayed = base
        self.cachedGrouped = grouped
        self.cachedVisual = visual
        return (base, grouped, visual)
    }
}
