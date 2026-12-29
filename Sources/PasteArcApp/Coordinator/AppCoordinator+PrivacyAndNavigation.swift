import AppKit
import Foundation
import AppCore
import CoreModels
import PasteDispatch
import PrivacyShield
import PlatformServices

/// SRP Module: Privacy Shield Rules, Transient Overlays, Feature Guide, Projection Queries,
/// Quick Edit, Foreground App Sync & Collection Navigation.
extension AppCoordinator {

    // MARK: - Privacy Shield & Transient Overlays

    public func addExcludedApp(bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !excludedBundleIDs.contains(trimmed) else { return }
        excludedBundleIDs = (excludedBundleIDs + [trimmed]).sorted()
        showTransientFeedback("Excluded \(trimmed)")
    }

    public func removeExcludedApp(bundleID: String) {
        excludedBundleIDs.removeAll { $0 == bundleID }
    }

    public func muteInlineHook(forBundleID bundleID: String, appName: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !inlineHookMutedBundleIDs.contains(trimmed) else { return }
        inlineHookMutedBundleIDs = (inlineHookMutedBundleIDs + [trimmed]).sorted()
        showTransientFeedback("Inline Hook muted for \(appName)")
    }

    public func unmuteInlineHook(forBundleID bundleID: String) {
        inlineHookMutedBundleIDs.removeAll { $0 == bundleID }
    }

    public func resetExcludedAppsToDefault() {
        excludedBundleIDs = Array(DefaultPrivacyShield.defaultExcludedBundleIDs).sorted()
        showTransientFeedback("Restored Default Privacy Ignore List")
    }

    public func clearSystemClipboard() {
        PasteboardCoordinator.shared.clear()
        showTransientFeedback("System Clipboard Cleared")
    }

    public func triggerGentlemanShimmer(for clipID: UUID) {
        lastActionShimmerClipID = clipID
        lastActionShimmerTrigger += 1
    }

    public func triggerCaptureAmbientPulse(for item: ClipItem) {
        capturePulseResetTask?.cancel()
        let detected = (item.kind == .color) ? analyzer.detectColor(in: item.plainTextPreview) : nil
        let tint = CapturePulseTintCore.tint(for: item, detectedColor: detected)
        lastCaptureTint = (tint.r, tint.g, tint.b)
        ambientPulseTrigger += 1
        capturePulseResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(950))
            guard !Task.isCancelled else { return }
            self?.lastCaptureTint = nil
        }
    }

    public func openFeatureGuide() {
        resetTransientOverlays()
        featureGuideStep = 0
        showFeatureGuide = true
    }

    public func completeFeatureGuide() {
        showFeatureGuide = false
        featureGuideStep = 0
        if !hasCompletedFeatureGuide {
            hasCompletedFeatureGuide = true
        }
    }

    public func resetTransientOverlays() {
        if editingClipID != nil { editingClipID = nil }
        if isEditingInsideInspector { isEditingInsideInspector = false }
        if inspectedItem != nil { inspectedItem = nil }
        if lightboxImageItem != nil { lightboxImageItem = nil }
        if templateItemToFill != nil { templateItemToFill = nil }
        if showNewSnippetSheet { showNewSnippetSheet = false }
        if showFeatureGuide { showFeatureGuide = false }
        if showShortcutsSheet { showShortcutsSheet = false }
        speechController.stop()
    }

    public func prepareForReopen() {
        refreshActiveContext()
        refreshAccessibilityStatus()
        selectedClipID = nil
        selectedIndex = 0
        selectionAnchorIndex = nil
        let preserveFirstRunGuide = !hasCompletedFeatureGuide
        if !isWindowPinned {
            resetTransientOverlays()
            if preserveFirstRunGuide {
                featureGuideStep = 0
                showFeatureGuide = true
            }
            updateFilter(reload: .none) { state in
                state.searchText = ""
                state.selectedKind = nil
                state.selectedSmartPinboard = nil
                state.sourceAppFilter = nil
                state.hasOCROnly = false
                state.timeMachineMinutesBack = 0
                state.showRecentlyDeleted = false
            }
        }
        Task { await reloadItems(resetToStart: true, animateScroll: false) }
    }

    public func triggerSearchFocus() {
        searchFocusTrigger += 1
        onFocusSearchRequested?()
    }

    public func loadMoreItems() {
        pageLimit += 500
        Task { await reloadVisibleClips() }
    }

    // MARK: - Collections, Projection & Navigation

    private func currentProjection() -> (displayed: [ClipItem], grouped: [(title: String, items: [ClipItem])], visual: [ClipItem]) {
        let key = ClipProjectionKey(
            catalogRevision: catalogRevision,
            showRecentlyDeleted: showRecentlyDeleted,
            selectedKind: selectedKind,
            selectedSmartPinboard: selectedSmartPinboard,
            hasOCROnly: hasOCROnly,
            timeMachineMinutesBack: timeMachineMinutesBack,
            searchText: searchText,
            sourceAppFilter: sourceAppFilter,
            groupingMode: groupingMode,
            usageRevision: usageRevision
        )
        return projectionCache.resolve(
            key: key,
            activeItems: items,
            trashItems: trashItems,
            timeMachineMinutesBack: timeMachineMinutesBack,
            usageCount: { self.usageCount(for: $0) }
        )
    }

    public var displayedItems: [ClipItem] {
        currentProjection().displayed
    }

    public var activeCollectionName: String {
        CollectionNavigationCore.activeCollectionName(
            showRecentlyDeleted: showRecentlyDeleted,
            selectedSmartPinboard: selectedSmartPinboard,
            showPinnedOnly: showPinnedOnly,
            selectedPinboardID: selectedPinboardID,
            pinboards: pinboards
        )
    }

    public func smartPinboardCount(for smart: SmartPinboard) -> Int {
        let source = recentUnfilteredItems.isEmpty ? items : recentUnfilteredItems
        let now = Date()
        let bucketMinute = Int(now.timeIntervalSinceReferenceDate / 60.0)
        if let cached = cachedSmartPinboardCounts,
           cached.revision == smartPinboardSourceRevision,
           cached.sourceCount == source.count,
           cached.bucketMinute == bucketMinute {
            return cached.counts[smart] ?? 0
        }
        let counts = SmartPinboardCounterCore.computeCounts(in: source, now: now)
        cachedSmartPinboardCounts = (smartPinboardSourceRevision, source.count, bucketMinute, counts)
        return counts[smart] ?? 0
    }

    public func selectSmartPinboard(_ smart: SmartPinboard?) {
        let needsSQLiteReload = showPinnedOnly || showRecentlyDeleted || selectedPinboardID != nil
        let changed = (selectedSmartPinboard != smart) || needsSQLiteReload
        if changed {
            clearMultiSelection()
            resetTransientOverlays()
        }
        updateFilter(reload: needsSQLiteReload ? .immediate(animateScroll: true) : .none) { state in
            state.showPinnedOnly = false
            state.showRecentlyDeleted = false
            state.selectedPinboardID = nil
            state.selectedSmartPinboard = smart
        }
        selectedClipID = nil
        selectedIndex = 0
        selectionAnchorIndex = nil
        if changed {
            HapticDetentEngine.scrubTick()
        }
        if !needsSQLiteReload {
            reconcileSelectionAfterListChange(preferringID: nil)
            selectionStore.requestScrollToStart(animated: true)
        }
    }

    public var groupedDisplayedItems: [(title: String, items: [ClipItem])] {
        currentProjection().grouped
    }

    /// Single Source of Truth for visual item order across all 4 clipboard views, keyboard navigation,
    /// `⌘1–9` quick-paste badges, and `Shift+Click` / `Shift+Arrow` range selection.
    public var visualDisplayedItems: [ClipItem] {
        currentProjection().visual
    }

    public var selectedItem: ClipItem? {
        let list = visualDisplayedItems
        guard !list.isEmpty else { return nil }
        if let id = selectedClipID, let match = list.first(where: { $0.id == id }) {
            return match
        }
        return list[min(max(selectedIndex, 0), list.count - 1)]
    }

    public func selectClip(at visualIndex: Int) {
        let list = visualDisplayedItems
        guard !list.isEmpty else {
            selectedIndex = 0
            selectedClipID = nil
            selectionAnchorIndex = nil
            return
        }
        let clamped = min(max(visualIndex, 0), list.count - 1)
        selectedIndex = clamped
        selectedClipID = list[clamped].id
        selectionAnchorIndex = clamped
    }

    public func selectClip(id: UUID, revealInStage: Bool = false) {
        let list = visualDisplayedItems
        if let idx = list.firstIndex(where: { $0.id == id }) {
            selectedIndex = idx
            selectedClipID = id
            selectionAnchorIndex = idx
            if revealInStage {
                selectionStore.requestScrollReveal(clipID: id, index: idx, animated: true)
            }
        }
    }

    func reconcileSelectionAfterListChange(preferringID: UUID?) {
        let result = CollectionNavigationCore.reconcileSelection(
            visualIDs: visualDisplayedItems.map(\.id),
            preferringID: preferringID,
            currentIndex: selectedIndex
        )
        selectedIndex = result.selectedIndex
        selectedClipID = result.selectedClipID
        if result.resetAnchor {
            selectionAnchorIndex = nil
        }
    }

    /// Enters Quick Edit for a clip without permanently overwriting the user's preferred view mode.
    public func beginQuickEdit(for item: ClipItem) {
        guard !showRecentlyDeleted, item.sensitivity != .sensitiveSecret, item.kind != .image, item.kind != .file else { return }
        selectClip(id: item.id, revealInStage: true)
        let wasElevating = quickEditSession.isElevatingToSplitList
        quickEditSession.begin(clipID: item.id, currentPreferredViewMode: preferences.viewMode)
        if quickEditSession.isElevatingToSplitList != wasElevating {
            onLayoutContextChanged?()
        }
    }

    public func endQuickEdit() {
        let wasElevating = quickEditSession.isElevatingToSplitList
        quickEditSession.end()
        if wasElevating {
            onLayoutContextChanged?()
        }
    }

    public func refreshActiveContext() {
        if let app = NSWorkspace.shared.frontmostApplication,
           app.bundleIdentifier != Bundle.main.bundleIdentifier {
            activeForegroundBundleID = app.bundleIdentifier
            activeForegroundAppName = app.localizedName
        }
    }

    public func syncForegroundApp(_ app: NSRunningApplication?) {
        guard let app, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        activeForegroundBundleID = app.bundleIdentifier
        activeForegroundAppName = app.localizedName
    }

    public func moveSelection(by delta: Int) {
        let list = visualDisplayedItems
        guard !list.isEmpty else { return }
        let clamped = min(max(selectedIndex + delta, 0), list.count - 1)
        selectedIndex = clamped
        selectedClipID = list[clamped].id
        selectionAnchorIndex = clamped
        selectionStore.requestScrollReveal(clipID: list[clamped].id, index: clamped, animated: true)
    }

    public func cycleCollectionTab(forward: Bool) {
        let target = CollectionNavigationCore.nextCollectionTab(
            forward: forward,
            showRecentlyDeleted: showRecentlyDeleted,
            showPinnedOnly: showPinnedOnly,
            selectedPinboardID: selectedPinboardID,
            pinboards: pinboards
        )
        selectCollection(
            pinnedOnly: target.pinnedOnly,
            recentlyDeleted: target.recentlyDeleted,
            pinboardID: target.pinboardID
        )
    }

    public func selectCollection(pinnedOnly: Bool, recentlyDeleted: Bool, pinboardID: UUID?) {
        let changed = (showPinnedOnly != pinnedOnly) || (showRecentlyDeleted != recentlyDeleted) || (selectedPinboardID != pinboardID) || (selectedSmartPinboard != nil)
        if changed {
            clearMultiSelection()
            resetTransientOverlays()
        }
        if changed {
            HapticDetentEngine.scrubTick()
        }
        updateFilter(reload: .immediate(animateScroll: true)) { state in
            state.showPinnedOnly = pinnedOnly
            state.showRecentlyDeleted = recentlyDeleted
            state.selectedPinboardID = pinboardID
            state.selectedSmartPinboard = nil
        }
    }
}
