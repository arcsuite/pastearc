import AppKit
import CryptoKit
import Foundation
import Observation
import os
import AppCore
import ContentIntelligence
import CoreModels
import PasteDispatch
import StorageEngine

/// Suite 19: Cross-Feature Interaction & Shared-Resource Guardrails.
/// Verifies that changes in one feature (Main Stage, Revolver, Shake Wheel, Inline Hook,
/// Finder Cut, Pin to Air, Paste Sequence, Pasteboard, or Storage) cannot silently break
/// neighboring features through shared surfaces, focus, pasteboard echo, or store invalidation.
@MainActor
func runCrossFeatureInteractionSuite(
    tempDir: URL,
    check: (Bool, String) -> Void
) async throws {
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // MARK: - 19A: SurfaceArbitrator x Revolver x ShakeWheel x InlineHook x FinderCut Mutual Exclusion
    let arbitrator = SurfaceArbitrator()
    var surfaceHistory: [ActiveSurface] = []
    arbitrator.onActiveSurfaceChanged = { surface in
        surfaceHistory.append(surface)
    }

    var revolverSM = RevolverStateMachine()
    var shakeSM = ShakeWheelStateMachine()
    var mainStageVisible = false
    var settingsVisible = false

    arbitrator.registerDismisser(for: .mainStage) {
        mainStageVisible = false
    }
    arbitrator.registerDismisser(for: .revolver) {
        let gen = revolverSM.beginHide(animated: false)
        _ = revolverSM.finalizeHide(generation: gen)
    }
    arbitrator.registerDismisser(for: .shakeWheel) {
        shakeSM.reset()
    }
    arbitrator.registerDismisser(for: .settings) {
        settingsVisible = false
    }

    let primaryScreen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let sampleTextField = InlineTextHookContext(
        bundleIdentifier: "com.apple.Notes",
        role: "AXTextArea",
        subrole: nil,
        isEditable: true,
        isSecureInputEnabled: false,
        textLength: 5,
        elementFrame: CGRect(x: 200, y: 400, width: 420, height: 120),
        isRTL: false,
        screenFrames: [primaryScreen]
    )

    // 1. Open Main Stage -> suppresses InlineHook and FinderCut
    mainStageVisible = true
    arbitrator.willPresent(.mainStage)
    let isAnySurfaceVisible1 = arbitrator.activeSurface != .none
    check(
        !InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: sampleTextField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: isAnySurfaceVisible1
        ),
        "CrossFeature 19A: InlineHook yields while Main Stage is active"
    )
    check(
        !FinderCutPolicy.shouldInterceptCut(
            isEnabled: true, isFinderFrontmost: true, isEditingText: false,
            isSyntheticEvent: false, isAnyPasteArcSurfaceVisible: isAnySurfaceVisible1
        ),
        "CrossFeature 19A: FinderCut yields while Main Stage is active"
    )

    // 2. Dragging a card from Main Stage into Shake Wheel must keep Main Stage alive while dismissing Revolver/MenuBar
    shakeSM.beginDrag(isInternal: true)
    shakeSM.openWheel(isPreview: false)
    arbitrator.willPresent(.shakeWheel)
    check(mainStageVisible == true, "CrossFeature 19A: Presenting Shake Wheel during internal drag preserves Main Stage")
    check(arbitrator.activeSurface == .shakeWheel && shakeSM.isWheelVisible, "CrossFeature 19A: Shake Wheel becomes active owner")

    // 3. Presenting Revolver dismisses BOTH Main Stage and Shake Wheel cleanly
    let revShowGen = revolverSM.beginShow()
    _ = revolverSM.markAppeared(generation: revShowGen)
    arbitrator.willPresent(.revolver)
    check(!mainStageVisible && !shakeSM.isActive, "CrossFeature 19A: Presenting Revolver dismisses both Main Stage and Shake Wheel")
    check(arbitrator.activeSurface == .revolver && revolverSM.phase == .visible, "CrossFeature 19A: Revolver takes exclusive surface ownership")

    // 4. Opening Settings dismisses Revolver; closing Settings returns cleanly to .none so InlineHook & FinderCut resume
    settingsVisible = true
    arbitrator.willPresent(.settings)
    check(revolverSM.phase == .idle && arbitrator.activeSurface == .settings, "CrossFeature 19A: Opening Settings cleanly dismisses Revolver")
    settingsVisible = false
    arbitrator.didDismiss(.settings)
    check(arbitrator.activeSurface == .none && !settingsVisible, "CrossFeature 19A: Closing Settings returns cleanly to .none")
    check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: sampleTextField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: arbitrator.activeSurface != .none
        ),
        "CrossFeature 19A: InlineHook resumes cleanly once all surfaces dismiss"
    )
    check(
        FinderCutPolicy.shouldInterceptCut(
            isEnabled: true, isFinderFrontmost: true, isEditingText: false,
            isSyntheticEvent: false, isAnyPasteArcSurfaceVisible: arbitrator.activeSurface != .none
        ),
        "CrossFeature 19A: FinderCut resumes cleanly once all surfaces dismiss"
    )
    check(surfaceHistory.contains(.mainStage) && surfaceHistory.contains(.shakeWheel) && surfaceHistory.contains(.revolver) && surfaceHistory.last == ActiveSurface.none, "CrossFeature 19A: SurfaceArbitrator emits deterministic surface transition log")

    // MARK: - 19B: FinderCut x Paste Sequence x Isolated PasteboardCoordinator Echo/Sensitivity Markers
    var cutSM = FinderCutSessionStateMachine()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    cutSM.beginCut(baselineChangeCount: 500, skipHistory: true, now: t0)
    _ = cutSM.confirmCutCaptured(changeCount: 501, itemCount: 1, firstItemName: "Slides.key", skipHistory: true, now: t0)

    // Paste Sequence hijack must preempt FinderCut Cmd+V without invalidating the cut state
    let cutShouldInterceptDuringSequence = FinderCutPolicy.shouldInterceptPaste(
        isEnabled: true, isFinderFrontmost: true, isEditingText: false, isSyntheticEvent: false,
        isAnyPasteArcSurfaceVisible: false, isPasteSequenceHijacking: true,
        hasActiveCut: cutSM.hasActiveCut, currentChangeCount: 501, cutChangeCount: 501
    )
    check(!cutShouldInterceptDuringSequence && cutSM.hasActiveCut, "CrossFeature 19B: Active Paste Sequence preempts FinderCut Cmd+V without corrupting cut state")

    // External clipboard write (e.g. Revolver or user copy) must disarm stale FinderCut
    let disarmedByCopy = cutSM.invalidateIfPasteboardChanged(currentChangeCount: 502)
    check(disarmedByCopy && !cutSM.hasActiveCut, "CrossFeature 19B: Subsequent clipboard change disarms pending FinderCut so stale file is never moved")

    // Deterministic PasteboardWriting mock (sandbox-safe, never touches user's NSPasteboard.general)
    final class MockPasteboardWriter: PasteboardWriting {
        var strings: [NSPasteboard.PasteboardType: String] = [:]
        var datas: [NSPasteboard.PasteboardType: Data] = [:]
        var fileURLs: [URL] = []

        func clearAll() {
            strings.removeAll()
            datas.removeAll()
            fileURLs.removeAll()
        }
        func writeString(_ string: String, forType type: NSPasteboard.PasteboardType) {
            strings[type] = string
        }
        func writeData(_ data: Data, forType type: NSPasteboard.PasteboardType) {
            datas[type] = data
        }
        func writeFileURLs(_ urls: [URL]) {
            fileURLs = urls
        }
    }

    let mockPB = MockPasteboardWriter()
    let dispatcher = SandboxPasteDispatcher(pasteboard: mockPB, blobStore: nil)
    let normalDispatchClip = ClipItem(contentHash: "cf-pb-norm", kind: .plainText, plainTextPreview: "Normal paste")
    dispatcher.dispatch(PasteRequest(item: normalDispatchClip, asPlainText: true))
    let hasInternalNormal = mockPB.datas[SandboxPasteDispatcher.internalMarkerType] != nil
    let hasTransientNormal = mockPB.datas[SandboxPasteDispatcher.transientMarkerType] != nil
    check(
        mockPB.strings[.string] == "Normal paste" && hasInternalNormal && !hasTransientNormal,
        "CrossFeature 19B: Non-sensitive dispatch tags com.pastearc.internal without TransientType"
    )

    let secretDispatchClip = ClipItem(contentHash: "cf-pb-sec", kind: .plainText, plainTextPreview: "sk_live_secret", sensitivity: .sensitiveSecret)
    dispatcher.dispatch(PasteRequest(item: secretDispatchClip, asPlainText: true))
    let hasInternalSecret = mockPB.datas[SandboxPasteDispatcher.internalMarkerType] != nil
    let hasTransientSecret = mockPB.datas[SandboxPasteDispatcher.transientMarkerType] != nil
    check(
        mockPB.strings[.string] == "sk_live_secret" && hasInternalSecret && hasTransientSecret,
        "CrossFeature 19B: Sensitive dispatch tags both com.pastearc.internal and TransientType"
    )

    // MARK: - 19C: Pin to Air x Storage Lifecycle x PrivacyShield / SmartPinboard Isolation
    let dbURL = tempDir.appendingPathComponent("cross-feature.sqlite")
    let store = try SQLiteFTS5ClipStore(databaseURL: dbURL)
    let airManager = AirClipManagerCore()
    let airCfg = AirClipConfiguration()

    let normalClip = ClipItem(contentHash: "cf-normal", kind: .plainText, plainTextPreview: "Quarterly plan notes")
    let secretClip = ClipItem(contentHash: "cf-secret", kind: .code, plainTextPreview: "export TOKEN=secret123", sensitivity: .sensitiveSecret)
    let importedCount = try await store.importBackup(pinboards: [], clips: [normalClip, secretClip])
    check(importedCount == 1, "CrossFeature 19C: SQLite importBackup strictly excludes sensitiveSecret clips from persisted storage")

    let pinResult = airManager.pin(item: normalClip, fullText: normalClip.plainTextPreview, config: airCfg)
    try await store.softDelete(id: normalClip.id)
    let activeNow = try await store.fetch(matching: ClipQuery(limit: 50))
    let trashNow = try await store.fetchRecentlyDeleted(limit: 50)
    check(activeNow.isEmpty && trashNow.map(\.id) == [normalClip.id], "CrossFeature 19C: Soft-deleting a pinned-to-air clip moves it cleanly to Trash")
    check(airManager.activeCount == 1 && pinResult.instance.item.id == normalClip.id, "CrossFeature 19C: Floating AirClip remains stable until explicitly unpinned")
    _ = airManager.unpin(id: pinResult.instance.id)
    check(airManager.activeCount == 0, "CrossFeature 19C: Unpinning floating AirClip cleans up cleanly")

    // MARK: - 19D: Isolated Store Observation x ClipProjectionCache Cross-Revision Stability
    let feedback = TransientFeedbackStore()
    let selection = SelectionStateStore()
    let overlay = OverlayStateStore()
    let cache = ClipProjectionCache()

    let selectionMutated = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
        _ = selection.selectedIndex
    } onChange: {
        selectionMutated.withLock { $0 = true }
    }

    overlay.inspectedItem = normalClip
    overlay.isEditingInsideInspector = true
    feedback.toastBanner = "Moved to Trash"
    feedback.ambientPulseTrigger += 1
    check(selectionMutated.withLock { $0 } == false, "CrossFeature 19D: Inspector + Toast mutations never invalidate SelectionStateStore")

    let rev1Key = ClipProjectionKey(
        catalogRevision: 1, showRecentlyDeleted: false, selectedKind: nil,
        hasOCROnly: false, timeMachineMinutesBack: 0, searchText: "",
        sourceAppFilter: nil, groupingMode: .timeline, usageRevision: 0
    )
    let rev2Key = ClipProjectionKey(
        catalogRevision: 2, showRecentlyDeleted: false, selectedKind: nil,
        hasOCROnly: false, timeMachineMinutesBack: 0, searchText: "",
        sourceAppFilter: nil, groupingMode: .timeline, usageRevision: 0
    )
    let p1 = cache.resolve(key: rev1Key, activeItems: [normalClip], trashItems: [], timeMachineMinutesBack: 0) { _ in 0 }
    let p2 = cache.resolve(key: rev2Key, activeItems: [], trashItems: [normalClip], timeMachineMinutesBack: 0) { _ in 0 }
    check(p1.displayed.count == 1 && p2.displayed.isEmpty, "CrossFeature 19D: Bumping catalogRevision invalidates stale projection cache immediately")

    // MARK: - 19E: PasteArcApp Shared-Gateway Source Tripwires (Non-Invasive)
    let cwd = FileManager.default.currentDirectoryPath
    let appEntryPath = URL(fileURLWithPath: cwd).appendingPathComponent("Sources/PasteArcApp/App/PasteArcApp.swift")
    if let appEntrySrc = try? String(contentsOf: appEntryPath, encoding: .utf8) {
        check(appEntrySrc.contains("SurfaceArbitrator.shared"), "CrossFeature 19E: PasteArcApp wires all surfaces through SurfaceArbitrator.shared")
    }
    let coordSeqPath = URL(fileURLWithPath: cwd).appendingPathComponent("Sources/PasteArcApp/Coordinator/AppCoordinator+SelectionAndSequence.swift")
    if let coordSeqSrc = try? String(contentsOf: coordSeqPath, encoding: .utf8) {
        check(coordSeqSrc.contains("TargetAppTracker.shared"), "CrossFeature 19E: AppCoordinator uses TargetAppTracker.shared as single focus source")
    }

    // MARK: - 19F: Extracted SelectionAndPasteDecisionCore (Multi-Select, Commit Planner & Context Auto-Rules)
    let m1 = ClipItem(contentHash: "ms-1", kind: .plainText, plainTextPreview: "First note")
    let m2 = ClipItem(contentHash: "ms-2", kind: .richText, plainTextPreview: "Rich formatted note")
    let m3 = ClipItem(contentHash: "ms-3", kind: .file, plainTextPreview: "doc.pdf", fileURLStrings: ["file:///tmp/my doc.pdf"])
    let m4 = ClipItem(contentHash: "ms-4", kind: .image, plainTextPreview: "Screenshot", ocrText: "Detected text")
    let m5 = ClipItem(contentHash: "ms-5", kind: .image, plainTextPreview: "Blank Photo")
    let visual = [m1, m2, m3, m4, m5]
    let visualIDs = visual.map(\.id)

    let t1 = MultiSelectSelectionCore.toggle(
        itemID: m2.id,
        currentFocusID: m1.id,
        includeCurrentFocusIfStarting: true,
        visualIDs: visualIDs,
        selectedIDs: [],
        selectedOrder: [],
        existingAnchorIndex: nil
    )
    check(t1.selectedOrder == [m1.id, m2.id] && t1.isMultiSelectMode && t1.anchorIndex == 1, "CrossFeature 19F: Shift/Cmd toggle starting from focus includes focused item in exact order")

    let r1 = MultiSelectSelectionCore.selectRange(
        existingAnchorIndex: 3,
        currentSelectedIndex: 3,
        targetIndex: 1,
        visualIDs: visualIDs
    )
    check(r1?.selectedOrder == [m4.id, m3.id, m2.id] && r1?.selectedIndex == 1 && r1?.selectedClipID == m2.id, "CrossFeature 19F: Reverse range selection preserves anchor-to-target order")
    check(MultiSelectSelectionCore.isMergeTextEligible(m4) && !MultiSelectSelectionCore.isMergeTextEligible(m5), "CrossFeature 19F: OCR image is merge-eligible while non-OCR image is excluded")

    check(MultiSelectCommitPlanner.plan(chosen: [m1, m2], triggerAutoPaste: true, autoPasteReady: true) == .allText, "CrossFeature 19F: Text-only multi-select plans .allText merge")
    check(MultiSelectCommitPlanner.plan(chosen: [m3, m3], triggerAutoPaste: false, autoPasteReady: false) == .allFiles, "CrossFeature 19F: File-only multi-select plans .allFiles")
    check(MultiSelectCommitPlanner.plan(chosen: [m1, m4], triggerAutoPaste: true, autoPasteReady: true) == .sequentialAutoPaste, "CrossFeature 19F: Mixed text+image with Auto-Paste plans .sequentialAutoPaste")
    check(MultiSelectCommitPlanner.plan(chosen: [m1, m4], triggerAutoPaste: false, autoPasteReady: false) == .handoffToSequence, "CrossFeature 19F: Mixed text+image without Auto-Paste hands off cleanly to Paste Sequence")
    check(MultiSelectCommitPlanner.plan(chosen: [m3, m4], triggerAutoPaste: false, autoPasteReady: false) == .multiMediaCopy, "CrossFeature 19F: Media+file selection without Auto-Paste plans .multiMediaCopy")

    check(ContextPasteResolutionCore.secondaryFormatAsPlainText(for: m2, defaultPlainTextPaste: true) == false, "CrossFeature 19F: Secondary format inverts defaultPlainTextPaste on .richText so rich paste stays accessible")
    check(ContextPasteResolutionCore.secondaryFormatAsPlainText(for: m1, defaultPlainTextPaste: true) == true, "CrossFeature 19F: Secondary format stays plain on .plainText")

    let imageDefaultPlain = ContextPasteResolutionCore.resolvePasteRequest(
        for: m4, asPlainText: false, applyDefaultPlainText: true, defaultPlainTextPaste: true,
        contextAutoRulesEnabled: false, activeForegroundBundleID: nil, rules: [], analyzer: DefaultContentAnalyzer()
    )
    check(imageDefaultPlain.request.asPlainText == false, "CrossFeature 19F: Global defaultPlainTextPaste never downgrades images to text")

    let terminalRule = ContextPasteRule(
        appDisplayName: "Terminal",
        bundleIDs: ["com.apple.Terminal"],
        targetKind: .file,
        action: .shellEscapePath
    )
    let shellResolved = ContextPasteResolutionCore.resolvePasteRequest(
        for: m3, asPlainText: false, applyDefaultPlainText: true, defaultPlainTextPaste: false,
        contextAutoRulesEnabled: true, activeForegroundBundleID: "com.apple.Terminal",
        rules: [terminalRule], analyzer: DefaultContentAnalyzer()
    )
    check(shellResolved.ruleBadge != nil && (shellResolved.request.overrideText?.contains("my doc.pdf") ?? false), "CrossFeature 19F: Context auto-rule shell-escapes file path for Terminal")

    // MARK: - 19G: Extracted CollectionFilterAndNavigationCore (Filter Diffing, Tab Cycling, Selection & Secret Vault)
    let f0 = CollectionFilterState()
    var fSearch = f0; fSearch.searchText = "swift"
    check(FilterTransitionPlanner.plan(old: f0, next: fSearch, reload: .automatic) == .debouncedSearchReload, "CrossFeature 19G: Typing search text plans debounced search reload")
    check(FilterTransitionPlanner.plan(old: fSearch, next: f0, reload: .automatic) == .immediateSearchClearReload, "CrossFeature 19G: Clearing search text plans immediate search-clear reload")

    var fTime = f0; fTime.timeMachineMinutesBack = 30
    check(FilterTransitionPlanner.plan(old: f0, next: fTime, reload: .automatic) == .debouncedTimelineReload(returningToLive: false), "CrossFeature 19G: Scrubbing Time Machine plans debounced timeline reload")
    check(FilterTransitionPlanner.plan(old: fTime, next: f0, reload: .automatic) == .debouncedTimelineReload(returningToLive: true), "CrossFeature 19G: Returning Time Machine to live flags returningToLive=true")

    var fSmart = f0; fSmart.selectedSmartPinboard = .codeAndCommands
    check(FilterTransitionPlanner.plan(old: f0, next: fSmart, reload: .automatic) == .smartPinboardReload(needsSQLiteReload: false), "CrossFeature 19G: Switching SmartPinboard from All Clips avoids unnecessary SQLite reload")
    check(FilterTransitionPlanner.plan(old: f0, next: f0, reload: .none) == .noOp, "CrossFeature 19G: Identical filter with .none is a strict no-op")

    let pbWork = Pinboard(name: "Work")
    let tab1 = CollectionNavigationCore.nextCollectionTab(forward: true, showRecentlyDeleted: false, showPinnedOnly: false, selectedPinboardID: nil, pinboards: [pbWork])
    let tab2 = CollectionNavigationCore.nextCollectionTab(forward: true, showRecentlyDeleted: false, showPinnedOnly: true, selectedPinboardID: nil, pinboards: [pbWork])
    let tab3 = CollectionNavigationCore.nextCollectionTab(forward: true, showRecentlyDeleted: false, showPinnedOnly: false, selectedPinboardID: pbWork.id, pinboards: [pbWork])
    let tab4 = CollectionNavigationCore.nextCollectionTab(forward: true, showRecentlyDeleted: true, showPinnedOnly: false, selectedPinboardID: nil, pinboards: [pbWork])
    check(tab1.pinnedOnly && tab2.pinboardID == pbWork.id && tab3.recentlyDeleted && !tab4.pinnedOnly && !tab4.recentlyDeleted && tab4.pinboardID == nil, "CrossFeature 19G: Collection tab cycling wraps deterministically All -> Pinned -> Boards -> Trash -> All")

    let rec1 = CollectionNavigationCore.reconcileSelection(visualIDs: [m1.id, m2.id, m3.id], preferringID: m3.id, currentIndex: 0)
    let recEmpty = CollectionNavigationCore.reconcileSelection(visualIDs: [], preferringID: m1.id, currentIndex: 2)
    check(rec1.selectedIndex == 2 && rec1.selectedClipID == m3.id && !rec1.resetAnchor, "CrossFeature 19G: Reconcile preserves preferred clip across list updates")
    check(recEmpty.selectedIndex == 0 && recEmpty.selectedClipID == nil && recEmpty.resetAnchor, "CrossFeature 19G: Reconcile resets cleanly when list becomes empty")

    let nowSec = Date(timeIntervalSince1970: 1_700_001_000)
    let expiredSec = ClipItem(contentHash: "sec-exp", kind: .plainText, plainTextPreview: "old_tok", sensitivity: .sensitiveSecret, expiresAt: nowSec.addingTimeInterval(-10))
    let liveSec = ClipItem(contentHash: "sec-live", kind: .plainText, plainTextPreview: "api_key_999", sensitivity: .sensitiveSecret, expiresAt: nowSec.addingTimeInterval(45))
    let vaulted = EphemeralSecretVaultCore.insertSecret(liveSec, into: [expiredSec, liveSec])
    let pruned = EphemeralSecretVaultCore.pruneExpired(vaulted, now: nowSec)
    check(pruned.map(\.id) == [liveSec.id], "CrossFeature 19G: EphemeralSecretVaultCore deduplicates and prunes expired RAM secrets")
    var fTrash = f0; fTrash.showRecentlyDeleted = true
    let filteredInTrash = EphemeralSecretVaultCore.filterActiveSecrets(pruned, now: nowSec, filter: fTrash, trimmedSearch: "", cutoffBefore: nil)
    let nextExp = EphemeralSecretVaultCore.nextExpiringSecret(in: pruned, now: nowSec)
    check(filteredInTrash.isEmpty && nextExp?.clipID == liveSec.id, "CrossFeature 19G: Ephemeral secrets stay hidden in Trash and compute next expiry deterministically")

    // MARK: - 19H: Extracted CoordinatorPolicyCore (Ambient Pulse Tint, Smart Dismissal & Bounded Usage Counter)
    let secretTint = CapturePulseTintCore.tint(for: liveSec, detectedColor: nil)
    let codeClip = ClipItem(contentHash: "c1", kind: .code, plainTextPreview: "let x = 1")
    let codeTint = CapturePulseTintCore.tint(for: codeClip, detectedColor: nil)
    let customColor = ColorValue(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0)
    let colorClip = ClipItem(contentHash: "col1", kind: .color, plainTextPreview: "#3366CC")
    let colorTint = CapturePulseTintCore.tint(for: colorClip, detectedColor: customColor)
    check(secretTint == CapturePulseTintCore.RGBTint(r: 1.0, g: 0.62, b: 0.04), "CrossFeature 19H: Sensitive secret uses amber ambient pulse tint")
    check(codeTint == CapturePulseTintCore.RGBTint(r: 0.35, g: 0.34, b: 0.84), "CrossFeature 19H: Code clip uses indigo ambient pulse tint")
    check(colorTint == CapturePulseTintCore.RGBTint(r: 0.2, g: 0.4, b: 0.8), "CrossFeature 19H: Color clip reflects detected RGB tint")

    check(
        DismissalPolicyCore.shouldAutoDismissOnFocusLoss(
            isWindowPinned: false, isEditingClip: false, isEditingInsideInspector: false,
            hasTemplateToFill: false, showNewSnippetSheet: false, showFeatureGuide: false,
            hasLightboxImage: false, isEditingSequenceInlineText: false
        ) == true,
        "CrossFeature 19H: Unpinned idle stage auto-dismisses on focus loss"
    )
    check(
        DismissalPolicyCore.shouldAutoDismissOnFocusLoss(
            isWindowPinned: false, isEditingClip: false, isEditingInsideInspector: false,
            hasTemplateToFill: false, showNewSnippetSheet: false, showFeatureGuide: false,
            hasLightboxImage: false, isEditingSequenceInlineText: true
        ) == false,
        "CrossFeature 19H: Inline sequence editing blocks focus-loss auto-dismissal"
    )

    var usageMap: [String: Int] = [:]
    let topID = UUID()
    usageMap[topID.uuidString] = 99
    for _ in 0..<10 {
        usageMap[UUID().uuidString] = 1
    }
    let trimmedUsage = UsageCounterCore.increment(clipID: topID, in: usageMap, maxEntries: 10, trimTo: 5)
    check(trimmedUsage.count == 5 && trimmedUsage[topID.uuidString] == 100, "CrossFeature 19H: UsageCounterCore deterministically caps size while retaining highest-frequency clips")

    // MARK: - 19I: Extracted StageGeometryCore & SpotlightResizeHitTestCore
    let visibleStage = CGRect(x: 0, y: 25, width: 1512, height: 957)
    let hGrid = StageGeometryCore.preferredHeight(viewMode: .horizontalGrid, showTimeline: false, visibleHeight: visibleStage.height)
    let hGridTimeline = StageGeometryCore.preferredHeight(viewMode: .horizontalGrid, showTimeline: true, visibleHeight: visibleStage.height)
    let hSplitSmall = StageGeometryCore.preferredHeight(viewMode: .splitList, showTimeline: true, visibleHeight: 500)
    check(hGrid == 484 && hGridTimeline == 484 + StageGeometryCore.timelineSlotExtraHeight && hSplitSmall == 464, "CrossFeature 19I: StageGeometryCore computes exact heights per viewMode/Timeline and clamps to compact displays")

    let anchorCenter = StageGeometryCore.RestingAnchor(centerX: visibleStage.midX, topY: 750)
    let baseFrame = StageGeometryCore.resolvedClampedFrame(anchor: anchorCenter, baseWidth: 900, height: 484, showSequenceRail: false, in: visibleStage)
    let railFrame = StageGeometryCore.resolvedClampedFrame(anchor: anchorCenter, baseWidth: 900, height: 484, showSequenceRail: true, in: visibleStage)
    check(
        railFrame.width == 900 + StageGeometryCore.sequenceRailExtraWidth && abs(railFrame.midX - baseFrame.midX) <= 1 && railFrame.maxY == baseFrame.maxY,
        "CrossFeature 19I: Opening Sequence Rail expands symmetrically around restingAnchor without vertical or horizontal drift"
    )

    let edgeAnchor = StageGeometryCore.RestingAnchor(centerX: 1490, topY: 1200)
    let clampedEdge = StageGeometryCore.resolvedClampedFrame(anchor: edgeAnchor, baseWidth: 900, height: 484, showSequenceRail: false, in: visibleStage)
    check(
        clampedEdge.maxX <= visibleStage.maxX - 14 && clampedEdge.maxY <= visibleStage.maxY - 14 && clampedEdge.minY >= visibleStage.minY + 14,
        "CrossFeature 19I: Off-screen resting anchor clamps cleanly inside visible display margin"
    )

    let normCentered = StageGeometryCore.normalizedAnchor(for: baseFrame, in: visibleStage, snappedToCenter: true)
    let restoredCentered = StageGeometryCore.denormalizedAnchor(normalized: normCentered, in: visibleStage, baseHeight: 484)
    let fallbackInvalid = StageGeometryCore.denormalizedAnchor(normalized: CGPoint(x: CGFloat.nan, y: -1), in: visibleStage, baseHeight: 484)
    check(
        normCentered?.x == 0.5 && abs(restoredCentered.centerX - visibleStage.midX) < 1 && abs(fallbackInvalid.centerX - visibleStage.midX) < 1,
        "CrossFeature 19I: Normalized stage anchor round-trips center snap and falls back cleanly on invalid coordinates"
    )

    let pillCompact = StageGeometryCore.queuePillFrame(position: .topCenter, density: .compact, in: visibleStage)
    let pillBottomRight = StageGeometryCore.queuePillFrame(position: .bottomRight, density: .standard, in: visibleStage)
    check(
        pillCompact.size == CGSize(width: 288, height: 68) && abs(pillCompact.midX - visibleStage.midX) < 1 && pillBottomRight.size == CGSize(width: 448, height: 76) && pillBottomRight.maxX == visibleStage.maxX - 14,
        "CrossFeature 19I: Queue Pill placement computes exact edge coordinates for compact and standard densities"
    )

    let panelSize = CGSize(width: 900, height: 500)
    let insets = SpotlightResizeHitTestCore.EdgeInsets(top: 18, left: 18, bottom: 20, right: 18)
    let hitInterior = SpotlightResizeHitTestCore.resizeEdge(at: CGPoint(x: 450, y: 250), frameSize: panelSize, visibleInsets: insets)
    let hitOuterShadow = SpotlightResizeHitTestCore.resizeEdge(at: CGPoint(x: 2, y: 250), frameSize: panelSize, visibleInsets: insets)
    let hitLeft = SpotlightResizeHitTestCore.resizeEdge(at: CGPoint(x: 18, y: 250), frameSize: panelSize, visibleInsets: insets)
    let hitTopRight = SpotlightResizeHitTestCore.resizeEdge(at: CGPoint(x: 882, y: 482), frameSize: panelSize, visibleInsets: insets)
    let hitBottomLeft = SpotlightResizeHitTestCore.resizeEdge(at: CGPoint(x: 18, y: 20), frameSize: panelSize, visibleInsets: insets)
    check(
        hitInterior == .none && hitOuterShadow == .none && hitLeft == .left && hitTopRight == .topRight && hitBottomLeft == .bottomLeft,
        "CrossFeature 19I: SpotlightResizeHitTestCore excludes outer shadow & interior while detecting visible borders and corners"
    )

    // MARK: - 19J: Offline Ed25519 LicenseKeyCodec & Clock-Rollback-Resistant TrialPolicyCore
    let privKey = Curve25519.Signing.PrivateKey()
    let pubKeyBase64 = privKey.publicKey.rawRepresentation.base64EncodedString()
    let privKeyBase64 = privKey.rawRepresentation.base64EncodedString()
    let otherPubBase64 = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()

    let issued = Date(timeIntervalSince1970: 1_766_000_000)
    let samplePayload = LicensePayload(
        edition: "lifetime",
        licensee: "Alireza Test",
        email: "test@example.com",
        issuedAt: issued,
        keyID: "LIC-001"
    )
    let signedKey = LicenseKeyCodec.sign(payload: samplePayload, privateKeyBase64: privKeyBase64) ?? ""
    let verifiedRes = LicenseKeyCodec.verify(key: signedKey, publicKeyBase64: pubKeyBase64)
    check(
        (try? verifiedRes.get()) == samplePayload,
        "CrossFeature 19J: Ed25519 LicenseKeyCodec signs and verifies lifetime payload offline"
    )

    var tamperedV1 = Array(signedKey)
    let v1SigMid = tamperedV1.count - 10
    tamperedV1[v1SigMid] = tamperedV1[v1SigMid] == "A" ? "B" : "A"
    check(
        LicenseKeyCodec.verify(key: String(tamperedV1), publicKeyBase64: pubKeyBase64) == .failure(.invalidSignature),
        "CrossFeature 19J: Tampered signature is rejected"
    )
    check(
        LicenseKeyCodec.verify(key: signedKey, publicKeyBase64: otherPubBase64) == .failure(.invalidSignature),
        "CrossFeature 19J: Wrong Ed25519 public key rejects valid signature"
    )
    check(
        LicenseKeyCodec.verify(key: "PA1.bad", publicKeyBase64: pubKeyBase64) == .failure(.malformedFormat),
        "CrossFeature 19J: Malformed key format is rejected"
    )
    check(
        LicenseKeyCodec.verify(key: signedKey, publicKeyBase64: "") == .failure(.publicKeyMissing),
        "CrossFeature 19J: Missing public key reports .publicKeyMissing explicitly"
    )

    let compactKey = LicenseKeyCodec.signCompact(editionByte: 0x01, issuedAt: issued, privateKeyBase64: privKeyBase64) ?? ""
    check(
        compactKey.hasPrefix("PA2.") && compactKey.count < 115,
        "CrossFeature 19J: Compact PA2 Ed25519 key stays under 115 characters (\(compactKey.count) chars)"
    )
    if case .success(let compactPayload) = LicenseKeyCodec.verify(key: compactKey, publicKeyBase64: pubKeyBase64) {
        check(
            compactPayload.edition == "lifetime" && compactPayload.keyID.hasPrefix("PA-") && Int(compactPayload.issuedAt.timeIntervalSince1970) == Int(issued.timeIntervalSince1970),
            "CrossFeature 19J: Compact PA2 key round-trips edition, timestamp & keyID offline"
        )
    } else {
        check(false, "CrossFeature 19J: Compact PA2 key round-trips edition, timestamp & keyID offline")
    }
    var tamperedChars = Array(compactKey)
    let sigMid = tamperedChars.count - 10
    tamperedChars[sigMid] = tamperedChars[sigMid] == "A" ? "B" : "A"
    check(
        LicenseKeyCodec.verify(key: String(tamperedChars), publicKeyBase64: pubKeyBase64) == .failure(.invalidSignature),
        "CrossFeature 19J: Tampered PA2 signature is rejected"
    )
    check(
        LicenseKeyCodec.verify(key: compactKey, publicKeyBase64: otherPubBase64) == .failure(.invalidSignature),
        "CrossFeature 19J: Wrong Ed25519 public key rejects valid PA2 signature"
    )

    let launchDate = Date(timeIntervalSince1970: 1_766_000_000)
    let day1 = TrialPolicyCore.evaluate(firstLaunchAt: launchDate, lastObservedAt: launchDate, now: launchDate.addingTimeInterval(3600), verifiedLicense: nil)
    let day14 = TrialPolicyCore.evaluate(firstLaunchAt: launchDate, lastObservedAt: launchDate.addingTimeInterval(13 * 86_400), now: launchDate.addingTimeInterval(13.5 * 86_400), verifiedLicense: nil)
    let expired = TrialPolicyCore.evaluate(firstLaunchAt: launchDate, lastObservedAt: launchDate.addingTimeInterval(14 * 86_400), now: launchDate.addingTimeInterval(14.01 * 86_400), verifiedLicense: nil)
    let rollbackAttempt = TrialPolicyCore.evaluate(firstLaunchAt: launchDate, lastObservedAt: launchDate.addingTimeInterval(15 * 86_400), now: launchDate.addingTimeInterval(2 * 86_400), verifiedLicense: nil)
    let licensedStatus = TrialPolicyCore.evaluate(firstLaunchAt: launchDate, lastObservedAt: launchDate.addingTimeInterval(20 * 86_400), now: launchDate.addingTimeInterval(20 * 86_400), verifiedLicense: samplePayload)

    if case .trialActive(let d1, _) = day1, case .trialActive(let d14, _) = day14 {
        check(d1 == 14 && d14 == 1 && TrialPolicyCore.isCaptureAllowed(status: day1), "CrossFeature 19J: 14-day trial counts down cleanly from 14 to 1 day remaining")
    } else {
        check(false, "CrossFeature 19J: 14-day trial counts down cleanly from 14 to 1 day remaining")
    }
    check(expired.isTrialExpired && !TrialPolicyCore.isCaptureAllowed(status: expired), "CrossFeature 19J: Expired trial switches to Read-Only (capture blocked)")
    check(rollbackAttempt.isTrialExpired, "CrossFeature 19J: Rolling system clock backward cannot extend an expired trial")
    check(licensedStatus.isLicensed && TrialPolicyCore.isCaptureAllowed(status: licensedStatus), "CrossFeature 19J: Verified Lifetime license unlocks capture permanently")

    await store.checkpointWAL()
    print("✅ Suite 19 (Cross-Feature Interaction — Surfaces, Focus, Pasteboard, PinToAir, Stores, SelectionCore, FilterCore, PolicyCore, StageGeometry, LicenseCore & Tripwires): PASS")
}
