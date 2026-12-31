import AppKit
import Foundation
import Observation
import ServiceManagement
import AppCore
import CoreModels
import ClipboardEngine
import ContentIntelligence
import PasteDispatch
import PrivacyShield
import StorageEngine
import PlatformServices

/// Thin @MainActor application coordinator wiring all decoupled PasteArc modules.
/// Domain responsibilities are cleanly separated into focused SRP extensions:
/// - `AppCoordinator+SelectionAndSequence.swift` (multi-select, copy/paste, snippets, transforms, Paste Sequence)
/// - `AppCoordinator+MediaAndOCR.swift` (Content Lens, async thumbnails, Color DNA, Media Squisher, Vision OCR)
/// - `AppCoordinator+RadialMorph.swift` (Shake-to-Morph Radial Wheel execution & external drag classification)
/// - `AppCoordinator+DragPayloads.swift` (internal & external drag sessions, lazy dynamic pasteboard/item providers)
/// - `AppCoordinator+SystemIntegration.swift` (Dock, Launch at Login, Pin to Air, Spotlight, Shortcuts, Quick Look, Accessibility)
/// - `AppCoordinator+PinboardsAndTrash.swift` (timed pause/resume, Pinboards, Trash, multi-item Undo stack)
/// - `AppCoordinator+CaptureAndReload.swift` (capture pipeline, maintenance, FTS5/fuzzy querying, reload scheduling, ephemeral secrets)
/// - `AppCoordinator+LifecycleAndStorage.swift` (start/stop, sleep/wake, idle & memory-pressure caches, screenshots watcher, storage paths)
/// - `AppCoordinator+PrivacyAndNavigation.swift` (Privacy Shield rules, transient overlays, projection queries, Quick Edit, tab navigation)
/// - `AppCoordinator+Backup.swift` & `AppCoordinator+NativePasteboards.swift`

@MainActor
@Observable
public final class AppCoordinator {
    public internal(set) var items: [ClipItem] = [] {
        didSet {
            catalogRevision &+= 1
            smartPinboardSourceRevision &+= 1
        }
    }
    /// Always-fresh, unfiltered active recent clips (excluding Trash) shared consistently by Revolver, Inline Hook & Shortcuts.
    public internal(set) var recentUnfilteredItems: [ClipItem] = [] {
        didSet {
            smartPinboardSourceRevision &+= 1
            onCatalogMutated?()
        }
    }
    public internal(set) var trashItems: [ClipItem] = [] {
        didSet { catalogRevision &+= 1 }
    }
    public internal(set) var pinboards: [Pinboard] = []
    @ObservationIgnored var catalogRevision: UInt64 = 0
    @ObservationIgnored var usageRevision: UInt64 = 0
    @ObservationIgnored var smartPinboardSourceRevision: UInt64 = 0
    @ObservationIgnored var cachedSmartPinboardCounts: (revision: UInt64, sourceCount: Int, bucketMinute: Int, counts: [SmartPinboard: Int])?
    @ObservationIgnored let projectionCache = ClipProjectionCache()
    @ObservationIgnored public let preferences = UserPreferencesStore()
    @ObservationIgnored public let dragSession = DragSessionState()
    @ObservationIgnored public let quickEditSession = QuickEditSessionState()
    @ObservationIgnored public let feedbackStore = TransientFeedbackStore()
    @ObservationIgnored public let selectionStore = SelectionStateStore()
    @ObservationIgnored public let overlayStore = OverlayStateStore()
    @ObservationIgnored public var events = CoordinatorEvents()

    // MARK: - Domain Event Forwarding (backed by @ObservationIgnored `events`)
    public var onCatalogMutated: (() -> Void)? { get { events.catalog.onMutated } set { events.catalog.onMutated = newValue } }
    public var onInitialCatalogLoaded: (() -> Void)? { get { events.catalog.onInitialLoaded } set { events.catalog.onInitialLoaded = newValue } }
    public var onCaptureStatusChanged: (() -> Void)? { get { events.catalog.onCaptureStatusChanged } set { events.catalog.onCaptureStatusChanged = newValue } }
    public var onScreenSharingChanged: ((Bool) -> Void)? { get { events.stage.onScreenSharingChanged } set { events.stage.onScreenSharingChanged = newValue } }
    public var onAutoPasteRequested: (() -> Void)? { get { events.stage.onAutoPasteRequested } set { events.stage.onAutoPasteRequested = newValue } }
    public var onResetWindowPosition: (() -> Void)? { get { events.stage.onResetWindowPosition } set { events.stage.onResetWindowPosition = newValue } }
    public var onFocusSearchRequested: (() -> Void)? { get { events.stage.onFocusSearchRequested } set { events.stage.onFocusSearchRequested = newValue } }
    public var onLayoutContextChanged: (() -> Void)? { get { events.stage.onLayoutContextChanged } set { events.stage.onLayoutContextChanged = newValue } }
    public var onSequenceStateChanged: (() -> Void)? { get { events.stage.onSequenceStateChanged } set { events.stage.onSequenceStateChanged = newValue } }
    public var onMenuBarVisibilityChanged: ((Bool) -> Void)? { get { events.stage.onMenuBarVisibilityChanged } set { events.stage.onMenuBarVisibilityChanged = newValue } }
    public var onDisplayEnvironmentChanged: (() -> Void)? { get { events.stage.onDisplayEnvironmentChanged } set { events.stage.onDisplayEnvironmentChanged = newValue } }
    public var onDockTransition: ((@escaping () -> Void) -> Void)? { get { events.stage.onDockTransition } set { events.stage.onDockTransition = newValue } }
    public var onIdleMemoryTrim: (() -> Void)? { get { events.stage.onIdleMemoryTrim } set { events.stage.onIdleMemoryTrim = newValue } }
    public var onAirClipConfigChanged: ((AirClipConfiguration) -> Void)? { get { events.airClips.onConfigChanged } set { events.airClips.onConfigChanged = newValue } }
    public var onPinToAirRequested: ((ClipItem, String?, Data?, NSPoint?) -> Void)? { get { events.airClips.onPinRequested } set { events.airClips.onPinRequested = newValue } }
    public var onToggleAllAirGhostRequested: (() -> Void)? { get { events.airClips.onToggleAllGhostRequested } set { events.airClips.onToggleAllGhostRequested = newValue } }
    public var onCloseAllAirClipsRequested: (() -> Void)? { get { events.airClips.onCloseAllRequested } set { events.airClips.onCloseAllRequested = newValue } }
    public var onDismissAirClipForClipID: ((UUID) -> Void)? { get { events.airClips.onDismissForClipID } set { events.airClips.onDismissForClipID = newValue } }
    public var onFinderCutConfigChanged: (() -> Void)? { get { events.tools.onFinderCutConfigChanged } set { events.tools.onFinderCutConfigChanged = newValue } }
    public var onCancelFinderCutRequested: (() -> Void)? { get { events.tools.onCancelFinderCutRequested } set { events.tools.onCancelFinderCutRequested = newValue } }
    public var onPreviewFinderCutHUDRequested: (() -> Void)? { get { events.tools.onPreviewFinderCutHUDRequested } set { events.tools.onPreviewFinderCutHUDRequested = newValue } }
    public var onBurnCopyConfigChanged: (() -> Void)? { get { events.tools.onBurnCopyConfigChanged } set { events.tools.onBurnCopyConfigChanged = newValue } }
    public var onTriggerBurnCopyRequested: (() -> Void)? { get { events.tools.onTriggerBurnCopyRequested } set { events.tools.onTriggerBurnCopyRequested = newValue } }
    public var onBurnCopyNowRequested: (() -> Void)? { get { events.tools.onBurnCopyNowRequested } set { events.tools.onBurnCopyNowRequested = newValue } }
    public var onInlineHookConfigChanged: (() -> Void)? { get { events.tools.onInlineHookConfigChanged } set { events.tools.onInlineHookConfigChanged = newValue } }
    public var onRevolverEnabledChanged: ((Bool) -> Void)? { get { events.tools.onRevolverEnabledChanged } set { events.tools.onRevolverEnabledChanged = newValue } }
    public var onPasteSequenceEnabledChanged: ((Bool) -> Void)? { get { events.tools.onPasteSequenceEnabledChanged } set { events.tools.onPasteSequenceEnabledChanged = newValue } }
    public var onRadialWheelConfigChanged: (() -> Void)? { get { events.tools.onRadialWheelConfigChanged } set { events.tools.onRadialWheelConfigChanged = newValue } }

    // Search, Advanced Filters, Grouping, Pagination & Time Machine (atomic value-typed filter state)
    public private(set) var filterState = CollectionFilterState()

    public var searchText: String {
        get { filterState.searchText }
        set { updateFilter { $0.searchText = newValue } }
    }
    public var selectedKind: ClipContentKind? {
        get { filterState.selectedKind }
        set { updateFilter { $0.selectedKind = newValue } }
    }
    public var selectedPinboardID: UUID? {
        get { filterState.selectedPinboardID }
        set { updateFilter { $0.selectedPinboardID = newValue } }
    }
    public var selectedSmartPinboard: SmartPinboard? {
        get { filterState.selectedSmartPinboard }
        set { updateFilter { $0.selectedSmartPinboard = newValue } }
    }
    public var showPinnedOnly: Bool {
        get { filterState.showPinnedOnly }
        set { updateFilter { $0.showPinnedOnly = newValue } }
    }
    public var showRecentlyDeleted: Bool {
        get { filterState.showRecentlyDeleted }
        set { updateFilter { $0.showRecentlyDeleted = newValue } }
    }
    public var hasOCROnly: Bool {
        get { filterState.hasOCROnly }
        set { updateFilter { $0.hasOCROnly = newValue } }
    }
    public var timeMachineMinutesBack: Double {
        get { filterState.timeMachineMinutesBack }
        set { updateFilter { $0.timeMachineMinutesBack = newValue } }
    }
    public var sourceAppFilter: String? {
        get { filterState.sourceAppFilter }
        set { updateFilter { $0.sourceAppFilter = newValue } }
    }

    /// Atomically mutates one or more collection filter fields, diffing once and scheduling at most one reload.
    public func updateFilter(
        reload: FilterReloadPolicy = .automatic,
        _ mutate: (inout CollectionFilterState) -> Void
    ) {
        let old = filterState
        var next = old
        mutate(&next)
        if next != old {
            filterState = next
        }

        switch FilterTransitionPlanner.plan(old: old, next: next, reload: reload) {
        case .noOp:
            return
        case .immediateReload(let animateScroll, let resetSelection):
            if resetSelection {
                selectedClipID = nil
                selectedIndex = 0
                selectionAnchorIndex = nil
            }
            Task { await reloadVisibleClips(resetToStart: true, animateScroll: animateScroll) }
        case .immediateSearchClearReload:
            clearMultiSelection()
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
            Task { @MainActor [weak self] in
                await self?.reloadVisibleClips(resetToStart: true, animateScroll: false)
            }
        case .debouncedSearchReload:
            clearMultiSelection()
            scheduleDebouncedReload(resetToStart: true, animateScroll: false)
        case .debouncedTimelineReload(let returningToLive):
            selectedClipID = nil
            selectedIndex = 0
            scheduleDebouncedTimelineReload(animateScroll: returningToLive)
        case .smartPinboardReload(let needsSQLiteReload):
            clearMultiSelection()
            selectedClipID = nil
            selectedIndex = 0
            selectionAnchorIndex = nil
            if needsSQLiteReload {
                Task { await reloadVisibleClips(resetToStart: true, animateScroll: true) }
            } else {
                reconcileSelectionAfterListChange(preferringID: nil)
                selectionStore.requestScrollToStart(animated: true)
            }
        case .fullReload(let clearMulti):
            if clearMulti { clearMultiSelection() }
            selectedClipID = nil
            selectedIndex = 0
            selectionAnchorIndex = nil
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
            timelineDebounceTask?.cancel()
            timelineDebounceTask = nil
            Task { await reloadVisibleClips(resetToStart: true, animateScroll: true) }
        case .reconcileSelectionOnly(let clearMulti):
            if clearMulti { clearMultiSelection() }
            selectedClipID = nil
            selectedIndex = 0
            selectionAnchorIndex = nil
            reconcileSelectionAfterListChange(preferringID: nil)
            selectionStore.requestScrollToStart(animated: true)
        }
    }
    public var timelineUseSevenDayRange: Bool = false
    public var groupingMode: ClipGroupingMode = .timeline {
        didSet {
            if groupingMode != oldValue {
                clearMultiSelection()
                selectionAnchorIndex = nil
                selectedClipID = nil
                selectedIndex = 0
                reconcileSelectionAfterListChange(preferringID: nil)
                selectionStore.requestScrollToStart(animated: true)
            }
        }
    }
    public var showTimeMachine: Bool = false {
        didSet {
            if showTimeMachine && !oldValue {
                Task { await refreshTimelineHistogram(now: Date()) }
            } else if !showTimeMachine && oldValue {
                timelineActivityDates.removeAll()
            }
            if !showTimeMachine && timeMachineMinutesBack != 0 {
                timeMachineMinutesBack = 0
            }
            onLayoutContextChanged?()
        }
    }
    /// Synchronized atomically with `FloatingPanelController`'s NSPanel frame so Timeline & Paste Sequence
    /// appear/disappear inside reserved slots with zero layout shift on the main clipboard stage.
    public var isTimelineSlotAllocated: Bool = false
    public var isSequenceSlotAllocated: Bool = false
    public var pageLimit: Int = 500
    public internal(set) var canLoadMore: Bool = false
    public internal(set) var availableSourceApps: [String] = []
    public internal(set) var storageSummary: StorageUsageSummary = StorageUsageSummary(totalClips: 0, imageClips: 0, pinnedClips: 0, totalPayloadBytes: 0)
    public internal(set) var ocrInProgressIDs: Set<UUID> = []
    public internal(set) var transformInProgressIDs: Set<UUID> = []

    // Direct Distribution, Auto-Paste, Single-Click, Inline Text-Box Hook & Launch at Login (delegated to `preferences`)
    public var autoPasteEnabled: Bool {
        get { preferences.autoPasteEnabled }
        set { preferences.autoPasteEnabled = newValue }
    }
    public var revolverEnabled: Bool {
        get { preferences.revolverEnabled }
        set {
            let oldValue = preferences.revolverEnabled
            preferences.revolverEnabled = newValue
            if newValue != oldValue {
                onRevolverEnabledChanged?(newValue)
                onInlineHookConfigChanged?()
            }
        }
    }
    public var revolverShowItemIcons: Bool {
        get { preferences.revolverShowItemIcons }
        set { preferences.revolverShowItemIcons = newValue }
    }
    public var pasteSequenceEnabled: Bool {
        get { preferences.pasteSequenceEnabled }
        set {
            let oldValue = preferences.pasteSequenceEnabled
            preferences.pasteSequenceEnabled = newValue
            if newValue != oldValue {
                if !newValue {
                    cancelPasteAllSequence()
                    pasteQueue.isRecording = false
                    pasteQueue.isDrawerExpanded = false
                    pasteQueue.dismissCopyBurstSuggestion()
                }
                onPasteSequenceEnabledChanged?(newValue)
                onSequenceStateChanged?()
            }
        }
    }
    public var autoOCREnabled: Bool {
        get { preferences.autoOCREnabled }
        set { preferences.autoOCREnabled = newValue }
    }
    public var showSmartPinboards: Bool {
        get { preferences.showSmartPinboards }
        set {
            preferences.showSmartPinboards = newValue
            if !newValue && selectedSmartPinboard != nil {
                selectedSmartPinboard = nil
            }
        }
    }
    public var inlineTextHookEnabled: Bool {
        get { preferences.inlineTextHookEnabled }
        set {
            preferences.inlineTextHookEnabled = newValue
            onInlineHookConfigChanged?()
        }
    }
    public var inlineTextHookMode: InlineTextHookMode {
        get { preferences.inlineTextHookMode }
        set {
            preferences.inlineTextHookMode = newValue
            onInlineHookConfigChanged?()
        }
    }
    public var inlineHookMutedBundleIDs: [String] {
        get { preferences.inlineHookMutedBundleIDs }
        set {
            preferences.inlineHookMutedBundleIDs = newValue
            onInlineHookConfigChanged?()
        }
    }
    public var finderCutEnabled: Bool {
        get { preferences.finderCutEnabled }
        set {
            let oldValue = preferences.finderCutEnabled
            preferences.finderCutEnabled = newValue
            if newValue != oldValue {
                onFinderCutConfigChanged?()
            }
        }
    }
    public var finderCutShowHUD: Bool {
        get { preferences.finderCutShowHUD }
        set {
            preferences.finderCutShowHUD = newValue
            onFinderCutConfigChanged?()
        }
    }
    public var finderCutStickyMiniPill: Bool {
        get { preferences.finderCutStickyMiniPill }
        set {
            preferences.finderCutStickyMiniPill = newValue
            onFinderCutConfigChanged?()
        }
    }
    public var finderCutHUDPosition: FinderCutHUDPosition {
        get { preferences.finderCutHUDPosition }
        set {
            let oldValue = preferences.finderCutHUDPosition
            preferences.finderCutHUDPosition = newValue
            if newValue != oldValue {
                onFinderCutConfigChanged?()
                onPreviewFinderCutHUDRequested?()
            }
        }
    }
    public var finderCutHUDSize: FinderCutHUDSize {
        get { preferences.finderCutHUDSize }
        set {
            let oldValue = preferences.finderCutHUDSize
            preferences.finderCutHUDSize = newValue
            if newValue != oldValue {
                onFinderCutConfigChanged?()
                onPreviewFinderCutHUDRequested?()
            }
        }
    }
    public var finderCutHapticFeedback: Bool {
        get { preferences.finderCutHapticFeedback }
        set { preferences.finderCutHapticFeedback = newValue }
    }
    public var finderCutCancelOnEscape: Bool {
        get { preferences.finderCutCancelOnEscape }
        set { preferences.finderCutCancelOnEscape = newValue }
    }
    public var finderCutSkipHistory: Bool {
        get { preferences.finderCutSkipHistory }
        set { preferences.finderCutSkipHistory = newValue }
    }
    public var activeFinderCutLabel: String? = nil
    public var activeFinderCutCount: Int = 0
    public var burnCopyEnabled: Bool {
        get { preferences.burnCopyEnabled }
        set {
            let oldValue = preferences.burnCopyEnabled
            preferences.burnCopyEnabled = newValue
            if newValue != oldValue {
                onBurnCopyConfigChanged?()
            }
        }
    }
    public var burnCopyTimeoutSeconds: Int {
        get { preferences.burnCopyTimeoutSeconds }
        set {
            let clamped = BurnCopyPolicy.clampTimeoutSeconds(newValue)
            preferences.burnCopyTimeoutSeconds = clamped
            onBurnCopyConfigChanged?()
        }
    }
    public var isBurnCopyArmed: Bool = false
    public var burnCopyRemainingSeconds: Int = 0
    @ObservationIgnored public var shouldSuppressClipboardChangeCount: (@MainActor (Int) -> Bool)? {
        didSet { (monitor as? PasteboardMonitor)?.shouldIgnoreChangeCount = shouldSuppressClipboardChangeCount }
    }
    public var airClipConfig: AirClipConfiguration {
        get { preferences.airClipConfig }
        set {
            let oldValue = preferences.airClipConfig
            preferences.airClipConfig = newValue
            if newValue != oldValue {
                onAirClipConfigChanged?(newValue)
            }
        }
    }
    public var activeAirClipCount: Int = 0
    public var hasGhostAirClips: Bool = false
    public internal(set) var isAccessibilityGranted: Bool = AccessibilityPermissionHelper.isAccessibilityGranted
    public var dismissAccessibilityBanner: Bool {
        get { preferences.dismissAccessibilityBanner }
        set { preferences.dismissAccessibilityBanner = newValue }
    }
    public var hadAccessibilityPermissionBefore: Bool {
        get { preferences.hadAccessibilityPermissionBefore }
        set { preferences.hadAccessibilityPermissionBefore = newValue }
    }
    /// True when PasteArc previously had Accessibility permission, but macOS has since revoked or reset it (e.g. after an update/rebuild).
    public var isAccessibilityPermissionReset: Bool {
        AccessibilityPermissionHelper.isDirectBuild && hadAccessibilityPermissionBefore && !isAccessibilityGranted
    }
    /// Enabled features that actively rely on macOS Accessibility permission.
    public var accessibilityDependentFeatures: [String] {
        var features: [String] = []
        if autoPasteEnabled {
            features.append("Direct Auto-Paste")
        }
        if revolverEnabled && inlineTextHookEnabled {
            features.append("Revolver Text-Box Button")
        } else if revolverEnabled {
            features.append("Revolver Cursor Anchoring")
        }
        if finderCutEnabled {
            features.append("Finder Cut (⌘X → ⌘V)")
        }
        if burnCopyEnabled {
            features.append("Burn Copy")
        }
        return features
    }
    /// Compact human-readable list of affected features for banners.
    public var accessibilityAffectedSummary: String {
        let features = accessibilityDependentFeatures
        switch features.count {
        case 0: return "Direct Auto-Paste"
        case 1: return features[0]
        case 2: return "\(features[0]) & \(features[1])"
        default: return "\(features[0]), \(features[1]) & more"
        }
    }
    /// True when at least one enabled feature requires Accessibility and permission is currently missing.
    public var needsAccessibilityAttention: Bool {
        AccessibilityPermissionHelper.isDirectBuild && !isAccessibilityGranted && !accessibilityDependentFeatures.isEmpty
    }
    public var defaultPlainTextPaste: Bool {
        get { preferences.defaultPlainTextPaste }
        set { preferences.defaultPlainTextPaste = newValue }
    }
    public var singleClickToCopy: Bool {
        get { preferences.singleClickToCopy }
        set { preferences.singleClickToCopy = newValue }
    }
    public var launchAtLogin: Bool = false

    // Live Ambient Activity Pulse, 120Hz Thanos Snap Dissolve & Gentlemanly Action Shimmer State (0% Idle CPU)
    // Transient feedback properties forward to `feedbackStore` so toast/shimmer/pulse ticks never invalidate `AppCoordinator`.
    public var ambientPulseTrigger: Int {
        get { feedbackStore.ambientPulseTrigger }
        set { feedbackStore.ambientPulseTrigger = newValue }
    }
    public var lastCaptureTint: (r: Double, g: Double, b: Double)? {
        get { feedbackStore.lastCaptureTint }
        set { feedbackStore.lastCaptureTint = newValue }
    }
    @ObservationIgnored var capturePulseResetTask: Task<Void, Never>?
    public var dissolvingClipIDs: Set<UUID> { feedbackStore.dissolvingClipIDs }
    public var dissolvingClipStartDates: [UUID: Date] { feedbackStore.dissolvingClipStartDates }
    public var reassemblingClipIDs: Set<UUID> { feedbackStore.reassemblingClipIDs }
    public var reassemblingClipStartDates: [UUID: Date] { feedbackStore.reassemblingClipStartDates }
    public var lastActionShimmerClipID: UUID? {
        get { feedbackStore.lastActionShimmerClipID }
        set { feedbackStore.lastActionShimmerClipID = newValue }
    }
    public var lastActionShimmerTrigger: Int {
        get { feedbackStore.lastActionShimmerTrigger }
        set { feedbackStore.lastActionShimmerTrigger = newValue }
    }

    public var activeForegroundBundleID: String?
    public var activeForegroundAppName: String?

    // Privacy Shield Live Settings (delegated to `preferences`)
    public var excludedBundleIDs: [String] {
        get { preferences.excludedBundleIDs }
        set {
            preferences.excludedBundleIDs = newValue
            privacyShield.excludedBundleIDs = Set(newValue)
            onInlineHookConfigChanged?()
        }
    }
    public var secretAutoExpireSeconds: Double {
        get { preferences.secretAutoExpireSeconds }
        set {
            preferences.secretAutoExpireSeconds = newValue
            privacyShield.secretAutoExpireInterval = newValue
        }
    }
    public var autoDetectSecretsEnabled: Bool {
        get { preferences.autoDetectSecretsEnabled }
        set {
            preferences.autoDetectSecretsEnabled = newValue
            privacyShield.autoDetectSecretsEnabled = newValue
        }
    }
    public var safeModeForCreativeApps: Bool {
        get { preferences.safeModeForCreativeApps }
        set {
            preferences.safeModeForCreativeApps = newValue
            (monitor as? PasteboardMonitor)?.safeModeForCreativeApps = newValue
        }
    }
    public var ignoreUniversalClipboard: Bool {
        get { preferences.ignoreUniversalClipboard }
        set {
            preferences.ignoreUniversalClipboard = newValue
            privacyShield.ignoreUniversalClipboard = newValue
        }
    }

    // Multi-Select (click-ordered, fixed-anchor range) & Smart Merge — isolated in `selectionStore`
    public var isMultiSelectMode: Bool {
        get { selectionStore.isMultiSelectMode }
        set { selectionStore.isMultiSelectMode = newValue }
    }
    public var selectedClipIDs: Set<UUID> {
        get { selectionStore.selectedClipIDs }
        set { selectionStore.selectedClipIDs = newValue }
    }
    public internal(set) var selectedClipOrder: [UUID] {
        get { selectionStore.selectedClipOrder }
        set { selectionStore.selectedClipOrder = newValue }
    }
    public internal(set) var selectionAnchorIndex: Int? {
        get { selectionStore.selectionAnchorIndex }
        set { selectionStore.selectionAnchorIndex = newValue }
    }
    public internal(set) var selectedClipID: UUID? {
        get { selectionStore.selectedClipID }
        set { selectionStore.selectedClipID = newValue }
    }

    // Multi-Item Batch Persistent Undo Delete Stack (Mutation-First), Manual Snippet Creation & Internal Drag-to-Pinboard State
    var deletedClipUndoStack: [UndoDeleteTransaction] = []
    public struct LastDeletedPinboardSnapshot: Sendable {
        public let board: Pinboard
        public let assignedClipIDs: [UUID]
        public let deletedAt: Date

        public init(board: Pinboard, assignedClipIDs: [UUID], deletedAt: Date = Date()) {
            self.board = board
            self.assignedClipIDs = assignedClipIDs
            self.deletedAt = deletedAt
        }
    }

    public var lastDeletedPinboard: LastDeletedPinboardSnapshot? = nil
    public var lastDeletedClipID: UUID? { deletedClipUndoStack.last?.clipIDs.last }
    public var canUndoAction: Bool { lastDeletedClipID != nil || lastDeletedPinboard != nil }
    public var showNewSnippetSheet: Bool {
        get { overlayStore.showNewSnippetSheet }
        set { overlayStore.showNewSnippetSheet = newValue }
    }
    public var lightboxImageItem: ClipItem? {
        get { overlayStore.lightboxImageItem }
        set { overlayStore.lightboxImageItem = newValue }
    }
    public var activeDraggedItems: [ClipItem] {
        get { dragSession.activeItems }
        set { dragSession.activeItems = newValue }
    }
    public var activeDraggedItem: ClipItem? {
        get { dragSession.activeItems.first }
        set { dragSession.activeItems = newValue.map { [$0] } ?? [] }
    }
    public var didHandleInternalDrop: Bool { dragSession.didHandleInternalDrop }
    public var didUseShakeWheelInCurrentDrag: Bool {
        get { dragSession.didUseShakeWheel }
        set { dragSession.didUseShakeWheel = newValue }
    }
    public var activeDragPayloadSessionID: UUID? {
        get { dragSession.payloadSessionID }
        set { dragSession.payloadSessionID = newValue }
    }

    // Usage frequency tracking for "Most Used" grouping
    var usageCounts: [String: Int] = [:]

    // Modular Workspace, Appearance & Dismissal Controls (backed by `preferences` + `quickEditSession`)
    public var lastNonSplitViewMode: ClipboardViewMode {
        preferences.lastNonSplitViewMode
    }
    public var viewMode: ClipboardViewMode {
        get {
            quickEditSession.isElevatingToSplitList ? .splitList : preferences.viewMode
        }
        set {
            quickEditSession.clearSplitListElevation()
            preferences.viewMode = newValue
            onLayoutContextChanged?()
        }
    }
    public var surfaceAppearance: SurfaceAppearanceStyle {
        get { preferences.surfaceAppearance }
        set {
            let oldValue = preferences.surfaceAppearance
            preferences.surfaceAppearance = newValue
            if newValue != oldValue { onDisplayEnvironmentChanged?() }
        }
    }
    public var colorThemeMode: ColorThemeMode {
        get { preferences.colorThemeMode }
        set {
            let oldValue = preferences.colorThemeMode
            preferences.colorThemeMode = newValue
            if newValue != oldValue {
                applyColorThemeMode()
                onDisplayEnvironmentChanged?()
            }
        }
    }
    public func applyColorThemeMode() {
        switch colorThemeMode {
        case .system:
            NSApp?.appearance = nil
        case .light:
            NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }
    public var isWindowPinned: Bool {
        get { preferences.isWindowPinned }
        set { preferences.isWindowPinned = newValue }
    }
    public var isCompactDensity: Bool {
        get { preferences.isCompactDensity }
        set { preferences.isCompactDensity = newValue }
    }
    public var showScrollbars: Bool {
        get { preferences.showScrollbars }
        set { preferences.showScrollbars = newValue }
    }
    public var showShortcutHints: Bool {
        get { preferences.showShortcutHints }
        set { preferences.showShortcutHints = newValue }
    }

    public var editingClipID: UUID? {
        get { quickEditSession.editingClipID }
        set {
            let wasElevating = quickEditSession.isElevatingToSplitList
            if let newID = newValue {
                if quickEditSession.editingClipID != newID {
                    quickEditSession.begin(clipID: newID, currentPreferredViewMode: preferences.viewMode)
                }
            } else {
                quickEditSession.end()
            }
            if wasElevating != quickEditSession.isElevatingToSplitList {
                onLayoutContextChanged?()
            }
        }
    }

    /// Unfiltered 24h/7d timestamps so Timeline histogram never vanishes while scrubbing.
    public internal(set) var timelineActivityDates: [Date] = []
    /// Unfiltered clip counts per Pinboard so switching Pinboards never zeroes other badges.
    public internal(set) var pinboardClipCounts: [UUID: Int] = [:]

    /// Smart Dismissal Policy: auto-hide on outside click unless user pinned the window or is actively editing/creating/onboarding.
    public var shouldAutoDismissOnFocusLoss: Bool {
        DismissalPolicyCore.shouldAutoDismissOnFocusLoss(
            isWindowPinned: isWindowPinned,
            isEditingClip: editingClipID != nil,
            isEditingInsideInspector: isEditingInsideInspector,
            hasTemplateToFill: templateItemToFill != nil,
            showNewSnippetSheet: showNewSnippetSheet,
            showFeatureGuide: showFeatureGuide,
            hasLightboxImage: lightboxImageItem != nil,
            isEditingSequenceInlineText: pasteQueue.isEditingInlineText
        )
    }

    // Inspector, Templates, Surface & Preferences — modal overlays isolated in `overlayStore`
    public var inspectedItem: ClipItem? {
        get { overlayStore.inspectedItem }
        set { overlayStore.inspectedItem = newValue }
    }
    public var isEditingInsideInspector: Bool {
        get { overlayStore.isEditingInsideInspector }
        set { overlayStore.isEditingInsideInspector = newValue }
    }
    public var templateItemToFill: ClipItem? {
        get { overlayStore.templateItemToFill }
        set { overlayStore.templateItemToFill = newValue }
    }
    public var showFeatureGuide: Bool {
        get { overlayStore.showFeatureGuide }
        set { overlayStore.showFeatureGuide = newValue }
    }
    public var showShortcutsSheet: Bool {
        get { overlayStore.showShortcutsSheet }
        set { overlayStore.showShortcutsSheet = newValue }
    }
    public var featureGuideStep: Int {
        get { overlayStore.featureGuideStep }
        set { overlayStore.featureGuideStep = newValue }
    }
    public var hasCompletedFeatureGuide: Bool {
        get { preferences.hasCompletedFeatureGuide }
        set { preferences.hasCompletedFeatureGuide = newValue }
    }
    public var selectedSettingsSection: SettingsSection = .general
    public var selectedIndex: Int {
        get { selectionStore.selectedIndex }
        set { selectionStore.selectedIndex = newValue }
    }
    public var retentionPolicy: RetentionPolicy {
        get { preferences.retentionPolicy }
        set {
            preferences.retentionPolicy = newValue
            Task { @MainActor [weak self] in
                await self?.performMaintenance()
                await self?.reloadItems()
            }
        }
    }
    public var storageQuota: StorageQuota {
        get { preferences.storageQuota }
        set {
            guard preferences.storageQuota != newValue else { return }
            preferences.storageQuota = newValue
            Task { @MainActor [weak self] in
                await self?.performMaintenance()
                await self?.reloadItems()
            }
        }
    }
    public var lastBackupDate: Date? {
        get { preferences.lastBackupDate }
        set { preferences.lastBackupDate = newValue }
    }
    public var shortcutConfig: ShortcutConfiguration {
        get { preferences.shortcutConfig }
        set { preferences.shortcutConfig = newValue }
    }
    public var radialWheelConfig: RadialWheelConfiguration = RadialWheelConfiguration.load() {
        didSet {
            scheduleDebouncedRadialConfigSave()
            if radialWheelConfig.isEnabled != oldValue.isEnabled {
                onRadialWheelConfigChanged?()
            }
        }
    }
    @ObservationIgnored var radialConfigSaveTask: Task<Void, Never>?

    private func scheduleDebouncedRadialConfigSave() {
        radialConfigSaveTask?.cancel()
        let snapshot = radialWheelConfig
        radialConfigSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            snapshot.save()
        }
    }
    /// One-click Presentation / Privacy Mode: pauses capture, temporarily hides PasteArc in screen sharing/recording, closes Air Clips, and clears ephemeral RAM secrets.
    /// Deliberately decoupled from `preferences.hideInScreenSharing` so Presentation Mode never leaves the persistent setting stuck ON after relaunch.
    public var isPresentationModeActive: Bool = false
    @ObservationIgnored var wasCapturePausedBeforePresentationMode: Bool = false

    /// Effective screen-sharing/recording invisibility across all PasteArc windows.
    public var effectiveHideInScreenSharing: Bool {
        preferences.hideInScreenSharing || isPresentationModeActive
    }

    public func togglePresentationMode() {
        if isPresentationModeActive {
            isPresentationModeActive = false
            onScreenSharingChanged?(effectiveHideInScreenSharing)
            if !wasCapturePausedBeforePresentationMode {
                resumeCapture(showToast: false)
            }
            showTransientFeedback("Presentation Mode Off")
        } else {
            wasCapturePausedBeforePresentationMode = isCapturePaused
            isPresentationModeActive = true
            onScreenSharingChanged?(effectiveHideInScreenSharing)
            pauseCapture(for: nil)
            onCloseAllAirClipsRequested?()
            if !ephemeralSecrets.isEmpty {
                let secretIDs = Set(ephemeralSecrets.map(\.id))
                ephemeralSecrets.removeAll()
                items.removeAll { secretIDs.contains($0.id) }
                recentUnfilteredItems.removeAll { secretIDs.contains($0.id) }
                clearDeletedReferences(for: secretIDs)
            }
            showTransientFeedback("Presentation Mode On — Capture Paused & Hidden in Screen Sharing")
        }
    }

    public var isCapturePaused: Bool = false {
        didSet {
            monitor.isPaused = isCapturePaused
            if !isCapturePaused {
                pauseAutoResumeTask?.cancel()
                pauseAutoResumeTask = nil
                if let obs = pauseAppSwitchObserver {
                    NSWorkspace.shared.notificationCenter.removeObserver(obs)
                    pauseAppSwitchObserver = nil
                }
                pauseUntilDate = nil
            }
            if isCapturePaused != oldValue {
                onCaptureStatusChanged?()
            }
        }
    }
    public var pauseUntilDate: Date?
    @ObservationIgnored var pauseAutoResumeTask: Task<Void, Never>?
    @ObservationIgnored var pauseAppSwitchObserver: (any NSObjectProtocol)?
    @ObservationIgnored let accessibilityGrantObserver = AccessibilityGrantObserver()
    public var hideInScreenSharing: Bool {
        get { preferences.hideInScreenSharing }
        set {
            preferences.hideInScreenSharing = newValue
            onScreenSharingChanged?(effectiveHideInScreenSharing)
        }
    }
    public var searchFocusTrigger: Int = 0

    @ObservationIgnored var searchDebounceTask: Task<Void, Never>?
    @ObservationIgnored var timelineDebounceTask: Task<Void, Never>?
    @ObservationIgnored var secretExpiryTask: Task<Void, Never>?
    @ObservationIgnored var feedbackDismissTask: Task<Void, Never>?
    @ObservationIgnored var activeSecurityScopedURL: URL?

    public var showInDock: Bool {
        get { preferences.showInDock }
        set {
            let oldValue = preferences.showInDock
            preferences.showInDock = newValue
            if newValue != oldValue {
                applyDockIconPolicy()
            }
        }
    }
    public var showInMenuBar: Bool {
        get { preferences.showInMenuBar }
        set {
            let oldValue = preferences.showInMenuBar
            preferences.showInMenuBar = newValue
            if newValue != oldValue {
                onMenuBarVisibilityChanged?(newValue)
            }
        }
    }
    public static let supportedSoundVolumeLevels: [Int] = UserPreferencesStore.supportedSoundVolumeLevels

    public var soundVolumePercent: Int {
        get { preferences.soundVolumePercent }
        set { preferences.soundVolumePercent = newValue }
    }
    public var soundFeedbackEnabled: Bool {
        get { preferences.soundFeedbackEnabled }
        set { preferences.soundFeedbackEnabled = newValue }
    }
    public var hapticFeedbackStrength: HapticFeedbackStrength {
        get { preferences.hapticFeedbackStrength }
        set { preferences.hapticFeedbackStrength = newValue }
    }
    public var hapticFeedbackEnabled: Bool {
        get { preferences.hapticFeedbackEnabled }
        set { preferences.hapticFeedbackEnabled = newValue }
    }

    public static func snapSoundVolume(_ raw: Int) -> Int {
        UserPreferencesStore.snapSoundVolume(raw)
    }
    public var spotlightIndexingEnabled: Bool {
        get { preferences.spotlightIndexingEnabled }
        set {
            preferences.spotlightIndexingEnabled = newValue
            let source = recentUnfilteredItems.isEmpty ? items : recentUnfilteredItems
            SpotlightIndexManager.syncIndex(items: source, enabled: newValue)
        }
    }
    public var requireTouchIDForSecrets: Bool {
        get { preferences.requireTouchIDForSecrets }
        set { preferences.requireTouchIDForSecrets = newValue }
    }
    public var contextAutoRulesEnabled: Bool {
        get { preferences.contextAutoRulesEnabled }
        set { preferences.contextAutoRulesEnabled = newValue }
    }
    public var contextPasteRules: [ContextPasteRule] {
        get { preferences.contextPasteRules }
        set { preferences.contextPasteRules = newValue }
    }
    public var userFontScale: CGFloat {
        get { preferences.userFontScale }
        set {
            let oldValue = preferences.userFontScale
            preferences.userFontScale = newValue
            if newValue != oldValue { onDisplayEnvironmentChanged?() }
        }
    }
    public var watchedScreenshotsPath: String? {
        get { preferences.watchedScreenshotsPath }
        set { preferences.watchedScreenshotsPath = newValue }
    }
    public var lastFeedbackBanner: String? {
        get { feedbackStore.toastBanner }
        set { feedbackStore.toastBanner = newValue }
    }

    public let pasteQueue = PasteQueueController()
    public let speechController = NativeSpeechController()
    public let thumbnailCache: MemoryAwareThumbnailCache
    public let analyzer: any ContentAnalyzing
    public let shortcutManager = GlobalShortcutManager()
    public let ghostTyper: any GhostTyping
    @ObservationIgnored public lazy var radialMorphOrchestrator = RadialMorphOrchestrator(coordinator: self)
    @ObservationIgnored public lazy var sequenceOrchestrator = PasteSequenceOrchestrator(coordinator: self)

    /// RAM-only vault for sensitive secrets (passwords, API keys, OTPs). Never written to SQLite disk.
    var ephemeralSecrets: [ClipItem] = []
    /// Main floating panel visibility (pauses hidden GPU animations & drives idle cache trimming).
    public internal(set) var isMainPanelVisible: Bool = false
    @ObservationIgnored var idleCacheTrimTask: Task<Void, Never>?
    @ObservationIgnored var thumbnailCells: [String: MediaThumbnailCell] = [:]
    @ObservationIgnored var inFlightThumbnailKeys = Set<String>()
    @ObservationIgnored var paletteCache: [String: [ColorValue]] = [:]
    @ObservationIgnored var paletteCells: [String: MediaPaletteCell] = [:]
    @ObservationIgnored var inFlightPaletteRefs = Set<String>()
    @ObservationIgnored var colorDNACache: [String: ColorDNAReport] = [:]
    @ObservationIgnored var colorDNACells: [String: MediaColorDNACell] = [:]
    @ObservationIgnored var inFlightColorDNARefs = Set<String>()
    @ObservationIgnored var ghostTypeTask: Task<Void, Never>?
    public internal(set) var isGhostTyping: Bool = false
    @ObservationIgnored var pasteAllSequenceTask: Task<Void, Never>?
    @ObservationIgnored var visibleReloadGeneration: UInt64 = 0

    public private(set) var isUsingInMemoryFallback: Bool = false
    public private(set) var storageStartupError: String?
    @ObservationIgnored var pasteDispatchGeneration: UInt64 = 0

    let store: any ClipStoring
    let blobStore: ContentAddressedBlobStore?
    let privacyShield: DefaultPrivacyShield
    let monitor: any ClipboardMonitoring
    let screenshotMonitor: ScreenshotFolderMonitor
    let dispatcher: any PasteDispatching
    let ocrEngine: VisionOCREngine

    public init(
        store: (any ClipStoring)? = nil,
        blobStore: ContentAddressedBlobStore? = nil,
        monitor: (any ClipboardMonitoring)? = nil,
        dispatcher: (any PasteDispatching)? = nil,
        ghostTyper: (any GhostTyping)? = nil,
        analyzer: any ContentAnalyzing = DefaultContentAnalyzer(),
        ocrEngine: VisionOCREngine = VisionOCREngine(),
        thumbnailCache: MemoryAwareThumbnailCache = MemoryAwareThumbnailCache()
    ) {
        let resolvedPaths = Self.defaultStorageURLs()
        var startupErr: String?
        let resolvedBlobStore: ContentAddressedBlobStore?
        if let blobStore {
            resolvedBlobStore = blobStore
        } else {
            do {
                resolvedBlobStore = try ContentAddressedBlobStore(rootDirectory: resolvedPaths.blobsDirectory)
            } catch {
                resolvedBlobStore = nil
                startupErr = error.localizedDescription
            }
        }
        let resolvedStore: any ClipStoring
        var fellBackToMemory = false
        if let store {
            resolvedStore = store
        } else {
            do {
                resolvedStore = try SQLiteFTS5ClipStore(databaseURL: resolvedPaths.databaseURL)
            } catch {
                resolvedStore = InMemoryClipStore()
                fellBackToMemory = true
                startupErr = error.localizedDescription
            }
        }
        self.isUsingInMemoryFallback = fellBackToMemory
        self.storageStartupError = startupErr

        let shield = DefaultPrivacyShield(
            excludedBundleIDs: Set(preferences.excludedBundleIDs),
            secretAutoExpireInterval: preferences.secretAutoExpireSeconds,
            autoDetectSecretsEnabled: preferences.autoDetectSecretsEnabled,
            ignoreUniversalClipboard: preferences.ignoreUniversalClipboard
        )

        let resolvedMonitor = monitor ?? PasteboardMonitor(privacyShield: shield, blobStore: resolvedBlobStore)
        (resolvedMonitor as? PasteboardMonitor)?.safeModeForCreativeApps = preferences.safeModeForCreativeApps

        self.privacyShield = shield
        self.thumbnailCache = thumbnailCache
        self.blobStore = resolvedBlobStore
        self.store = resolvedStore
        self.monitor = resolvedMonitor
        self.screenshotMonitor = ScreenshotFolderMonitor(blobStore: resolvedBlobStore)
        self.dispatcher = dispatcher ?? SandboxPasteDispatcher(blobStore: resolvedBlobStore)
        self.ghostTyper = ghostTyper ?? GhostTyperEngine()
        self.analyzer = analyzer
        self.ocrEngine = ocrEngine

        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        if let counts = SettingsStore.dictionary(for: .usageCounts) as? [String: Int] {
            self.usageCounts = counts
        }
        if !preferences.hasCompletedFeatureGuide {
            self.overlayStore.featureGuideStep = 0
            self.overlayStore.showFeatureGuide = true
        }
        self.pasteQueue.onDrawerExpandedChanged = { [weak self] in
            self?.onLayoutContextChanged?()
        }
        self.pasteQueue.onCompletionFinished = { [weak self] in
            self?.onSequenceStateChanged?()
        }
    }

}


