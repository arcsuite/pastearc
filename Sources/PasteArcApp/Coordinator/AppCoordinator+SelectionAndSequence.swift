import AppKit
import Foundation
import AppCore
import ClipboardEngine
import CoreModels
import ContentIntelligence
import PasteDispatch
import StorageEngine
import PlatformServices

/// SRP Module: Multi-Select, Smart Copy/Paste, Snippets, Transformations, Ghost Typer & Paste Sequence Dispatch.
extension AppCoordinator {

    // MARK: - Multi-Select & Smart Merge (Visual-Order Single Source of Truth)

    public func toggleMultiSelect(_ item: ClipItem, includeCurrentFocusIfStarting: Bool = false) {
        let result = MultiSelectSelectionCore.toggle(
            itemID: item.id,
            currentFocusID: selectedItem?.id,
            includeCurrentFocusIfStarting: includeCurrentFocusIfStarting,
            visualIDs: visualDisplayedItems.map(\.id),
            selectedIDs: selectedClipIDs,
            selectedOrder: selectedClipOrder,
            existingAnchorIndex: selectionAnchorIndex
        )
        selectedClipIDs = result.selectedIDs
        selectedClipOrder = result.selectedOrder
        selectionAnchorIndex = result.anchorIndex
        isMultiSelectMode = result.isMultiSelectMode
    }

    public func selectMultiSelectRange(to targetIndex: Int) {
        guard let result = MultiSelectSelectionCore.selectRange(
            existingAnchorIndex: selectionAnchorIndex,
            currentSelectedIndex: selectedIndex,
            targetIndex: targetIndex,
            visualIDs: visualDisplayedItems.map(\.id)
        ) else { return }
        selectionAnchorIndex = result.anchorIndex
        selectedClipIDs = result.selectedIDs
        selectedClipOrder = result.selectedOrder
        selectedIndex = result.selectedIndex
        selectedClipID = result.selectedClipID
        isMultiSelectMode = result.isMultiSelectMode
    }

    public func extendSelection(by delta: Int) {
        let list = visualDisplayedItems
        guard !list.isEmpty else { return }
        if selectionAnchorIndex == nil {
            selectionAnchorIndex = min(max(selectedIndex, 0), list.count - 1)
        }
        let target = min(max(selectedIndex + delta, 0), list.count - 1)
        selectMultiSelectRange(to: target)
        selectionStore.requestScrollReveal(clipID: list[target].id, index: target, animated: true)
    }

    public func selectAllDisplayed() {
        let allIDs = visualDisplayedItems.map(\.id)
        guard !allIDs.isEmpty else { return }
        isMultiSelectMode = true
        selectedClipIDs = Set(allIDs)
        selectedClipOrder = allIDs
    }

    public func clearMultiSelection() {
        selectedClipIDs.removeAll()
        selectedClipOrder.removeAll()
        selectionAnchorIndex = nil
        isMultiSelectMode = false
    }

    public func orderedSelectedClips() -> [ClipItem] {
        MultiSelectSelectionCore.orderedSelectedClips(
            visualItems: visualDisplayedItems,
            selectedOrder: selectedClipOrder,
            selectedIDs: selectedClipIDs
        )
    }

    public func isClipMergeTextEligible(_ item: ClipItem) -> Bool {
        MultiSelectSelectionCore.isMergeTextEligible(item)
    }

    public var selectedClipsMergeableCount: Int {
        orderedSelectedClips().filter { isClipMergeTextEligible($0) }.count
    }

    public var selectedClipsAllTextCompatible: Bool {
        selectedClipsMergeableCount >= 2
    }

    /// Removes temporary PNGs created for multi-item Drag & Drop / copy.
    /// Pass `olderThanSeconds: 0` on startup/exit to wipe the entire temp directory cleanly.
    public static func cleanupMultiDragTempFiles(olderThanSeconds: TimeInterval = 0) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("PasteArcMultiDrag", isDirectory: true)
        guard fm.fileExists(atPath: dir.path) else { return }
        if olderThanSeconds <= 0 {
            try? fm.removeItem(at: dir)
            return
        }
        let cutoff = Date().addingTimeInterval(-olderThanSeconds)
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for url in entries {
            let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modDate < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// Materializes real on-disk file URLs for a batch of `.file` and `.image` clips so both
    /// AppKit multi-item Drag & Drop (`[NSDraggingItem]`) and multi-file clipboard copy deliver actual files/PNGs.
    public func materializedURLsForMultiDrag(clips: [ClipItem]) -> [URL] {
        Self.cleanupMultiDragTempFiles(olderThanSeconds: 3600)
        let fm = FileManager.default
        var urls: [URL] = []
        var tempDir: URL?
        for (idx, clip) in clips.enumerated() {
            if clip.kind == .file {
                let existing = FileVisualMetadataCache.shared.urls(for: clip).filter { fm.fileExists(atPath: $0.path) }
                urls.append(contentsOf: existing)
            } else if clip.kind == .image, let blobRef = clip.blobReference, let blobStore,
                      let srcURL = blobStore.safeBlobURL(for: blobRef), fm.fileExists(atPath: srcURL.path) {
                let dir: URL
                if let existingDir = tempDir {
                    dir = existingDir
                } else {
                    let created = fm.temporaryDirectory.appendingPathComponent("PasteArcMultiDrag", isDirectory: true)
                    try? fm.createDirectory(at: created, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    tempDir = created
                    dir = created
                }
                let ext: String = {
                    switch clip.payloadUTI {
                    case "public.jpeg": return "jpg"
                    case "public.heic": return "heic"
                    case "public.tiff": return "tiff"
                    default: return "png"
                    }
                }()
                let dest = dir.appendingPathComponent("PasteArc-Image-\(idx + 1)-\(clip.id.uuidString.prefix(6)).\(ext)")
                try? fm.removeItem(at: dest)
                if (try? fm.copyItem(at: srcURL, to: dest)) != nil {
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
                    urls.append(dest)
                } else {
                    urls.append(srcURL)
                }
            }
        }
        return urls
    }

    private func hasOffloadedTextBlob(_ item: ClipItem) -> Bool {
        guard item.kind != .image && item.kind != .file, item.blobReference != nil, blobStore != nil else { return false }
        return item.payloadUTI == NSPasteboard.PasteboardType.string.rawValue
            || item.kind == .plainText
            || item.kind == .code
            || item.kind == .url
    }

    private func resolveFullMergeTextAsync(for item: ClipItem) async -> String {
        if item.kind == .image {
            return item.ocrText ?? ""
        }
        if hasOffloadedTextBlob(item), let blobRef = item.blobReference, let blobStoreRef = blobStore {
            let url = blobStoreRef.blobURL(for: blobRef)
            if let data = await Task.detached(priority: .userInitiated, operation: {
                try? Data(contentsOf: url, options: .mappedIfSafe)
            }).value, let full = String(data: data, encoding: .utf8), !full.isEmpty {
                return full
            }
        }
        return item.plainTextPreview
    }

    @discardableResult
    public func mergeSelectedClips(
        style: ClipMergeStyle,
        reverseOrder: Bool = false,
        saveAsNewClip: Bool = false,
        triggerAutoPaste: Bool = true,
        bypassSecretAuth: Bool = false,
        onReadyToAutoPaste: (() -> Void)? = nil
    ) -> Bool {
        let allChosen = orderedSelectedClips()
        let chosen = allChosen.filter { isClipMergeTextEligible($0) }
        let skippedCount = allChosen.count - chosen.count
        guard !chosen.isEmpty else {
            showTransientFeedback("No text clips selected to merge")
            return false
        }

        let containsSecrets = chosen.contains { $0.sensitivity == .sensitiveSecret }
        let needsAuth = !bypassSecretAuth && requireTouchIDForSecrets && containsSecrets
        let needsAsyncBlob = chosen.contains { hasOffloadedTextBlob($0) }

        if needsAuth || needsAsyncBlob {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if needsAuth {
                    let ok = await BiometricAuthManager.authenticate(
                        reason: "Authenticate to merge protected secrets from PasteArc"
                    )
                    guard ok else {
                        self.showTransientFeedback("Authentication cancelled")
                        return
                    }
                }
                var texts: [String] = []
                texts.reserveCapacity(chosen.count)
                for item in chosen {
                    texts.append(await self.resolveFullMergeTextAsync(for: item))
                }
                self.finalizeMergedTexts(
                    texts,
                    chosen: chosen,
                    skippedCount: skippedCount,
                    style: style,
                    reverseOrder: reverseOrder,
                    saveAsNewClip: saveAsNewClip,
                    triggerAutoPaste: triggerAutoPaste,
                    onReadyToAutoPaste: onReadyToAutoPaste
                )
            }
            return false
        }

        let texts = chosen.map { $0.kind == .image ? ($0.ocrText ?? "") : $0.plainTextPreview }
        return finalizeMergedTexts(
            texts,
            chosen: chosen,
            skippedCount: skippedCount,
            style: style,
            reverseOrder: reverseOrder,
            saveAsNewClip: saveAsNewClip,
            triggerAutoPaste: triggerAutoPaste,
            onReadyToAutoPaste: onReadyToAutoPaste
        )
    }

    @discardableResult
    private func finalizeMergedTexts(
        _ texts: [String],
        chosen: [ClipItem],
        skippedCount: Int,
        style: ClipMergeStyle,
        reverseOrder: Bool,
        saveAsNewClip: Bool,
        triggerAutoPaste: Bool,
        onReadyToAutoPaste: (() -> Void)?
    ) -> Bool {
        let merged = ClipMerger.merge(texts, options: ClipMergeOptions(style: style, reverseOrder: reverseOrder))
        guard !merged.isEmpty else {
            showTransientFeedback("Selected clips contain no text to merge")
            return false
        }
        let containsSecrets = chosen.contains { $0.sensitivity == .sensitiveSecret }
        for item in chosen { recordUsage(for: item) }
        clearMultiSelection()

        var detail = style.displayName
        if reverseOrder { detail += ", Reversed" }
        if skippedCount > 0 { detail += " · \(skippedCount) non-text skipped" }

        if saveAsNewClip {
            if containsSecrets {
                copyCustomText(merged, label: "Merged \(chosen.count) clips (secrets not saved to history)")
            } else {
                copyCustomText(merged, label: "Saved Merged Clip (\(chosen.count) items)")
                let kind: ClipContentKind = analyzer.detectColor(in: merged) != nil
                    ? .color
                    : PasteboardContentExtractor.classifyText(merged)
                let pinboardID = selectedPinboardID
                let chosenCount = chosen.count
                let clipStore = store
                let blobStoreRef = blobStore
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    var preview = merged
                    var blobRef: String?
                    var payloadUTI: String?
                    if merged.count > PasteboardMonitor.oversizeTextThresholdCharacters,
                       let blobStoreRef,
                       let utf8Data = merged.data(using: .utf8) {
                        preview = String(merged.prefix(PasteboardMonitor.maxInlinePreviewCharacters))
                        blobRef = try? await blobStoreRef.store(utf8Data)
                        if blobRef != nil {
                            payloadUTI = NSPasteboard.PasteboardType.string.rawValue
                        }
                    }
                    let savedClip = ClipItem(
                        contentHash: "merged-\(UUID().uuidString)",
                        kind: kind,
                        title: "Merged (\(chosenCount) clips)",
                        plainTextPreview: preview,
                        sourceBundleID: Bundle.main.bundleIdentifier,
                        sourceAppName: "PasteArc Merge",
                        isPinned: false,
                        pinboardID: pinboardID,
                        blobReference: blobRef,
                        payloadUTI: payloadUTI,
                        payloadByteSize: merged.utf8.count
                    )
                    _ = await self.performStorageMutation("save merged clip") {
                        try await clipStore.save(savedClip)
                    }
                    await self.reloadItems()
                }
            }
        } else {
            copyCustomText(merged, label: "Merged \(chosen.count) clips (\(detail))")
        }

        if triggerAutoPaste {
            onReadyToAutoPaste?()
        }
        return true
    }

    /// Unified, predictable batch dispatch for Multi-Select (`Return`, `⌘C`, Multi-Select Bar, and Batch Context Menu):
    /// - All files -> copies/pastes all real file URLs together in one pasteboard write
    /// - All text/code/url/color -> merges & pastes/copies cleanly
    /// - Multiple images or mixed formats -> sequential Auto-Paste when Accessibility is active,
    ///   or multi-file PNG clipboard copy (for media-only) / Paste Sequence handoff (for mixed text + media).
    /// Returns `true` when the caller should dismiss the panel & trigger a single `⌘V` auto-paste.
    @discardableResult
    public func commitSelectedClips(
        triggerAutoPaste: Bool,
        restoreTargetFocus: (() -> Void)? = nil
    ) -> Bool {
        let chosen = orderedSelectedClips()
        guard !chosen.isEmpty else { return false }
        if chosen.count == 1, let only = chosen.first {
            clearMultiSelection()
            if triggerAutoPaste {
                return handleSmartSelect(only, asPlainText: false)
            } else {
                copyProtectedAware(only, asPlainText: false, applyDefaultPlainText: true, triggerAutoPaste: false)
                return false
            }
        }

        if requireTouchIDForSecrets && chosen.contains(where: { $0.sensitivity == .sensitiveSecret }) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ok = await BiometricAuthManager.authenticate(
                    reason: "Authenticate to copy protected secrets from PasteArc"
                )
                if ok {
                    let shouldSinglePaste = self.executeMultiSelectCommit(chosen: chosen, triggerAutoPaste: triggerAutoPaste, restoreTargetFocus: restoreTargetFocus)
                    if shouldSinglePaste && triggerAutoPaste {
                        self.onAutoPasteRequested?()
                    }
                } else {
                    self.showTransientFeedback("Authentication cancelled")
                }
            }
            return false
        }

        return executeMultiSelectCommit(chosen: chosen, triggerAutoPaste: triggerAutoPaste, restoreTargetFocus: restoreTargetFocus)
    }

    private func executeMultiSelectCommit(
        chosen: [ClipItem],
        triggerAutoPaste: Bool,
        restoreTargetFocus: (() -> Void)?
    ) -> Bool {
        let autoPasteReady = autoPasteEnabled && AccessibilityPermissionHelper.isAccessibilityGranted
        let plan = MultiSelectCommitPlanner.plan(
            chosen: chosen,
            triggerAutoPaste: triggerAutoPaste,
            autoPasteReady: autoPasteReady
        )
        switch plan {
        case .empty:
            return false
        case .single(let only):
            clearMultiSelection()
            if triggerAutoPaste {
                return handleSmartSelect(only, asPlainText: false)
            } else {
                copyProtectedAware(only, asPlainText: false, applyDefaultPlainText: true, triggerAutoPaste: false)
                return false
            }
        case .allFiles:
            let urls = materializedURLsForMultiDrag(clips: chosen)
            guard !urls.isEmpty else {
                showTransientFeedback("Original files no longer exist on disk")
                return false
            }
            clearMultiSelection()
            PasteboardCoordinator.shared.writeFileURLs(urls)
            for item in chosen { recordUsage(for: item) }
            HapticDetentEngine.stampConfirm()
            FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
            showTransientFeedback(triggerAutoPaste && autoPasteReady ? "Pasted \(urls.count) files" : "Copied \(urls.count) files")
            return triggerAutoPaste
        case .allText:
            let needsAsyncBlob = chosen.contains { hasOffloadedTextBlob($0) }
            let didSyncMerge = mergeSelectedClips(
                style: .newline,
                triggerAutoPaste: triggerAutoPaste,
                bypassSecretAuth: true,
                onReadyToAutoPaste: (needsAsyncBlob && triggerAutoPaste) ? onAutoPasteRequested : nil
            )
            return !needsAsyncBlob && didSyncMerge && triggerAutoPaste
        case .sequentialAutoPaste:
            clearMultiSelection()
            pasteBatchSequentially(clips: chosen, restoreTargetFocus: restoreTargetFocus)
            return false
        case .multiMediaCopy:
            let urls = materializedURLsForMultiDrag(clips: chosen)
            guard !urls.isEmpty else {
                showTransientFeedback("Selected media files are unavailable on disk")
                return false
            }
            clearMultiSelection()
            PasteboardCoordinator.shared.writeFileURLs(urls)
            for item in chosen { recordUsage(for: item) }
            HapticDetentEngine.stampConfirm()
            FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
            showTransientFeedback("Copied \(urls.count) media files — Press ⌘V")
            return false
        case .handoffToSequence:
            // Mixed text + media without Auto-Paste: hand off cleanly to Paste Sequence so nothing is lost
            enqueueSelectedClips()
            showTransientFeedback("Loaded \(chosen.count) mixed clips into Paste Sequence")
            return false
        }
    }

    private func pasteBatchSequentially(clips: [ClipItem], restoreTargetFocus: (() -> Void)?) {
        guard !clips.isEmpty else { return }
        if DirectStampDispatcher.isSecureInputEnabled {
            showTransientFeedback("Secure Input active — Auto-Paste paused by macOS")
            return
        }
        cancelPasteAllSequence()
        let targetApp = TargetAppTracker.shared.resolvedTargetApp()
        let frontBundleID = activeForegroundBundleID ?? targetApp?.bundleIdentifier
        restoreTargetFocus?()
        let escapeScope = EscapeCancellationScope.install { [weak self] in
            self?.cancelPasteAllSequence()
        }
        pasteAllSequenceTask = Task { @MainActor [weak self] in
            defer {
                escapeScope.invalidate()
                self?.pasteAllSequenceTask = nil
            }
            guard let self else { return }
            if let targetApp {
                TargetAppTracker.shared.restoreFocus(to: targetApp)
            }
            let timingProfile = await FocusHandoffEngine.prepareTargetForDispatch(
                targetApp: targetApp,
                bundleIDOverride: frontBundleID,
                minimumSettleMs: 45
            )
            for (idx, clip) in clips.enumerated() {
                if Task.isCancelled { return }
                await self.selectAndCopyAsync(clip, asPlainText: false, applyDefaultPlainText: true)
                guard await FocusHandoffEngine.triggerSteppedPaste(
                    for: targetApp,
                    timingProfile: timingProfile,
                    minimumSettleMs: 30
                ) != nil else { return }
                if idx < clips.count - 1 {
                    try? await Task.sleep(for: .milliseconds(max(130, timingProfile.settleDelayMs * 2)))
                }
            }
            HapticDetentEngine.stampConfirm()
            self.showTransientFeedback("Pasted \(clips.count) clips")
        }
    }

    public func pinSelectedClips() {
        let chosen = orderedSelectedClips()
        guard !chosen.isEmpty else { return }
        pinDraggedItems(chosen)
    }

    public func assignSelectedClips(to pinboardID: UUID?) {
        let chosen = orderedSelectedClips()
        guard !chosen.isEmpty else { return }
        if let pinboardID, let board = pinboards.first(where: { $0.id == pinboardID }) {
            dropItemsOntoPinboard(chosen, board: board, duplicateIfAlreadyAssigned: false)
        } else {
            dropItemsOntoAllTab(chosen)
        }
    }

    /// Single Source of Truth for adding 1 or more clips to Paste Sequence.
    /// Enforces Privacy Shield (RAM-only secrets are never persisted to Sequence) and handles feedback.
    @discardableResult
    public func enqueueClipsIntoSequence(
        _ clips: [ClipItem],
        insertBefore targetStepID: UUID? = nil,
        openDrawer: Bool = false
    ) -> Int {
        guard pasteSequenceEnabled else {
            showTransientFeedback("Paste Sequence is disabled in Settings")
            return 0
        }
        guard !clips.isEmpty else { return 0 }
        let eligible = clips.filter { $0.sensitivity != .sensitiveSecret }
        let blockedSecrets = clips.count - eligible.count
        guard !eligible.isEmpty else {
            showTransientFeedback("Secrets stay in RAM and can't be added to Paste Sequence")
            return 0
        }
        let addedCount: Int
        if let targetStepID {
            addedCount = pasteQueue.insertAll(eligible, before: targetStepID)
        } else if eligible.count == 1, let only = eligible.first {
            addedCount = pasteQueue.enqueue(only) ? 1 : 0
        } else {
            for item in eligible {
                pasteQueue.enqueue(item)
            }
            addedCount = eligible.count
        }
        if openDrawer {
            pasteQueue.isDrawerExpanded = true
        }
        HapticDetentEngine.stampConfirm()
        onSequenceStateChanged?()
        if blockedSecrets > 0 {
            showTransientFeedback("Added \(addedCount) to Sequence (\(blockedSecrets) secret skipped)")
        } else if targetStepID != nil {
            showTransientFeedback(addedCount == 1 ? "Inserted into Paste Sequence (\(pasteQueue.count))" : "Inserted \(addedCount) clips into Sequence (\(pasteQueue.count))")
        } else {
            showTransientFeedback(addedCount == 1 ? "Added to Paste Sequence (\(pasteQueue.count))" : "Added \(addedCount) clips to Paste Sequence (\(pasteQueue.count))")
        }
        return addedCount
    }

    public func enqueueSelectedClips() {
        let chosen = orderedSelectedClips()
        clearMultiSelection()
        enqueueClipsIntoSequence(chosen, openDrawer: true)
    }

    public func restoreSelectedClips() {
        let selectedClips = orderedSelectedClips()
        let ordered = selectedClips.map(\.id)
        let ids = Set(ordered)
        guard !ids.isEmpty else { return }
        clearMultiSelection()
        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()

        // Frame-0 atomic restore
        trashItems.removeAll { ids.contains($0.id) }
        scrubFromUndoStack(ids: ids)
        let existingRecent = Set(recentUnfilteredItems.map(\.id))
        let missingRecent = selectedClips.filter { !existingRecent.contains($0.id) }
        if !missingRecent.isEmpty {
            recentUnfilteredItems = (missingRecent + recentUnfilteredItems).sorted { $0.lastUsedAt > $1.lastUsedAt }
        }
        feedbackStore.markReassembling(ids: ordered)
        showTransientFeedback(ordered.count == 1 ? "Restored Clip" : "Restored \(ordered.count) clips from Trash")

        let clipStore = store
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performStorageMutation("restore clips") {
                for id in ordered { try await clipStore.restore(id: id) }
            }
            await self.reloadItems()
        }
    }

    public func deleteSelectedClips() {
        let selectedClips = orderedSelectedClips()
        guard !selectedClips.isEmpty else { return }
        deleteItems(selectedClips)
    }

    public func confirmAndDeleteSelectedClips() {
        let selectedClips = orderedSelectedClips()
        guard !selectedClips.isEmpty else { return }
        confirmAndDeleteItems(selectedClips)
    }

    /// Selects all currently visible clips, or clears selection if all visible clips are already selected.
    public func toggleSelectAllDisplayedClips() {
        let visible = visualDisplayedItems
        guard !visible.isEmpty else { return }
        let visibleIDs = Set(visible.map(\.id))
        if visibleIDs.isSubset(of: selectedClipIDs) && !selectedClipIDs.isEmpty {
            clearMultiSelection()
        } else {
            isMultiSelectMode = true
            selectedClipIDs = visibleIDs
            selectedClipOrder = visible.map(\.id)
            showTransientFeedback("Selected \(visible.count) \(visible.count == 1 ? "clip" : "clips")")
        }
    }

    // MARK: - Smart Copy, Paste, Snippets, Transforms & Ghost Typer

    public enum RevolverCommitPreparation: Sendable {
        case readyToStamp(ClipItem, asPlainText: Bool, overrideText: String?)
        case openTemplateFillOnMainStage(ClipItem)
        case cancelled
    }

    public func prepareRevolverCommit(for item: ClipItem, asPlainText: Bool) async -> RevolverCommitPreparation {
        if !asPlainText, item.sensitivity != .sensitiveSecret, TemplateEngine.hasAnyPlaceholder(in: item.plainTextPreview) {
            let customSpecs = TemplateEngine.customPlaceholderSpecs(in: item.plainTextPreview)
            if customSpecs.isEmpty {
                let currentPB = PasteboardCoordinator.shared.readCurrentString() ?? ""
                let rendered = TemplateEngine.render(template: item.plainTextPreview, values: [:], clipboardText: currentPB)
                return .readyToStamp(item, asPlainText: true, overrideText: rendered)
            } else {
                return .openTemplateFillOnMainStage(item)
            }
        }
        if requireTouchIDForSecrets && item.sensitivity == .sensitiveSecret {
            let ok = await BiometricAuthManager.authenticate(
                reason: "Authenticate to copy protected secret from PasteArc"
            )
            guard ok else {
                showTransientFeedback("Authentication cancelled")
                return .cancelled
            }
        }
        return .readyToStamp(item, asPlainText: asPlainText, overrideText: nil)
    }

    /// Resolves the secondary/alternate format mode (Shift+Return, Plain/Rich pill, or context menu):
    /// Inverts defaultPlainTextPaste on .richText so users with Plain Text by Default can still paste rich formatting on demand.
    public func secondaryFormatAsPlainText(for item: ClipItem) -> Bool {
        ContextPasteResolutionCore.secondaryFormatAsPlainText(
            for: item,
            defaultPlainTextPaste: defaultPlainTextPaste
        )
    }

    public func handleAlternateFormatSelect(_ item: ClipItem) -> Bool {
        let asPlain = secondaryFormatAsPlainText(for: item)
        return handleSmartSelect(item, asPlainText: asPlain, applyDefaultPlainText: false)
    }

    public func handleSmartSelect(_ item: ClipItem, asPlainText: Bool = false, applyDefaultPlainText: Bool = true) -> Bool {
        if isMultiSelectMode {
            toggleMultiSelect(item)
            return false
        }
        if !asPlainText, item.sensitivity != .sensitiveSecret, TemplateEngine.hasAnyPlaceholder(in: item.plainTextPreview) {
            let customSpecs = TemplateEngine.customPlaceholderSpecs(in: item.plainTextPreview)
            if customSpecs.isEmpty {
                let currentPB = PasteboardCoordinator.shared.readCurrentString() ?? ""
                let rendered = TemplateEngine.render(template: item.plainTextPreview, values: [:], clipboardText: currentPB)
                recordUsage(for: item)
                copyCustomText(rendered, label: "Copied Dynamic Template")
                return true
            } else {
                templateItemToFill = item
                return false
            }
        }
        if requireTouchIDForSecrets && item.sensitivity == .sensitiveSecret {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ok = await BiometricAuthManager.authenticate(
                    reason: "Authenticate to copy protected secret from PasteArc"
                )
                if ok {
                    await self.selectAndCopyAsync(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
                    self.onAutoPasteRequested?()
                } else {
                    self.showTransientFeedback("Authentication cancelled")
                }
            }
            return false
        }
        let resolved = resolveContextAutoRulePasteRequest(for: item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
        if requiresAsyncBlobLoad(resolved.request) {
            pasteDispatchGeneration &+= 1
            let token = pasteDispatchGeneration
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.selectAndCopyAsync(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
                guard self.pasteDispatchGeneration == token else { return }
                self.onAutoPasteRequested?()
            }
            return false
        }
        selectAndCopy(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
        return true
    }

    private func requiresAsyncBlobLoad(_ request: PasteRequest) -> Bool {
        guard blobStore != nil, request.overrideText == nil, request.item.kind != .file, request.item.blobReference != nil else {
            return false
        }
        if request.asPlainText {
            return request.item.payloadUTI == NSPasteboard.PasteboardType.string.rawValue
        }
        return true
    }

    /// Copies a clip while strictly enforcing `requireTouchIDForSecrets` on all non-primary paths
    /// (`⌘C`, `Plain` buttons, Content Lens).
    @discardableResult
    public func copyProtectedAware(
        _ item: ClipItem,
        asPlainText: Bool,
        applyDefaultPlainText: Bool = false,
        triggerAutoPaste: Bool = false
    ) -> Bool {
        if requireTouchIDForSecrets && item.sensitivity == .sensitiveSecret {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ok = await BiometricAuthManager.authenticate(
                    reason: "Authenticate to copy protected secret from PasteArc"
                )
                if ok {
                    self.selectAndCopy(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
                    if triggerAutoPaste {
                        self.onAutoPasteRequested?()
                    }
                } else {
                    self.showTransientFeedback("Authentication cancelled")
                }
            }
            return false
        }
        if triggerAutoPaste {
            let resolved = resolveContextAutoRulePasteRequest(
                for: item,
                asPlainText: asPlainText,
                applyDefaultPlainText: applyDefaultPlainText
            )
            if requiresAsyncBlobLoad(resolved.request) {
                pasteDispatchGeneration &+= 1
                let token = pasteDispatchGeneration
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.selectAndCopyAsync(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
                    guard self.pasteDispatchGeneration == token else { return }
                    self.onAutoPasteRequested?()
                }
                return false
            }
        }
        selectAndCopy(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
        return true
    }

    /// Unified direct-paste pipeline for non-stage surfaces (Air Clip "Paste into Active App",
    /// Menu Bar plain-text paste, and Global "Paste Latest as Plain Text" shortcut).
    /// Handles Touch ID, async blob loading, optional target-app focus restoration, and fires
    /// `onAutoPasteRequested` exactly once without caller-side double-paste branching.
    public func dispatchDirectPaste(
        _ item: ClipItem,
        asPlainText: Bool,
        applyDefaultPlainText: Bool = true,
        restoreFocusTo targetApp: NSRunningApplication? = nil
    ) {
        if requireTouchIDForSecrets && item.sensitivity == .sensitiveSecret {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ok = await BiometricAuthManager.authenticate(
                    reason: "Authenticate to copy protected secret from PasteArc"
                )
                if ok {
                    await self.selectAndCopyAsync(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
                    if let targetApp { TargetAppTracker.shared.restoreFocus(to: targetApp) }
                    self.onAutoPasteRequested?()
                } else {
                    self.showTransientFeedback("Authentication cancelled")
                }
            }
            return
        }
        let resolved = resolveContextAutoRulePasteRequest(
            for: item,
            asPlainText: asPlainText,
            applyDefaultPlainText: applyDefaultPlainText
        )
        if requiresAsyncBlobLoad(resolved.request) {
            pasteDispatchGeneration &+= 1
            let token = pasteDispatchGeneration
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.selectAndCopyAsync(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
                guard self.pasteDispatchGeneration == token else { return }
                if let targetApp { TargetAppTracker.shared.restoreFocus(to: targetApp) }
                self.onAutoPasteRequested?()
            }
            return
        }
        selectAndCopy(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
        if let targetApp { TargetAppTracker.shared.restoreFocus(to: targetApp) }
        onAutoPasteRequested?()
    }

    /// Resolves any matching Context-Aware Auto-Rule for the current destination app and clip kind.
    /// Explicit `asPlainText == true` (e.g. Shift+Return) bypasses auto-rules; global `defaultPlainTextPaste`
    /// still allows Context-Aware Auto-Rules to transform content first and falls back to plain text otherwise.
    func resolveContextAutoRulePasteRequest(
        for item: ClipItem,
        asPlainText: Bool,
        applyDefaultPlainText: Bool = false
    ) -> (request: PasteRequest, ruleBadge: String?) {
        ContextPasteResolutionCore.resolvePasteRequest(
            for: item,
            asPlainText: asPlainText,
            applyDefaultPlainText: applyDefaultPlainText,
            defaultPlainTextPaste: defaultPlainTextPaste,
            contextAutoRulesEnabled: contextAutoRulesEnabled,
            activeForegroundBundleID: activeForegroundBundleID,
            rules: contextPasteRules,
            analyzer: analyzer
        )
    }

    private func prepareCopyDispatch(
        for item: ClipItem,
        asPlainText: Bool,
        applyDefaultPlainText: Bool
    ) -> (request: PasteRequest, ruleBadge: String?)? {
        let resolved = resolveContextAutoRulePasteRequest(
            for: item,
            asPlainText: asPlainText,
            applyDefaultPlainText: applyDefaultPlainText
        )
        if item.kind == .file && !resolved.request.asPlainText && resolved.request.overrideText == nil {
            let urls = FileVisualMetadataCache.shared.urls(for: item)
            if !urls.isEmpty && !urls.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                showTransientFeedback("Original file no longer exists on disk")
                return nil
            }
        }
        return resolved
    }

    private func completeCopyDispatch(
        for item: ClipItem,
        resolved: (request: PasteRequest, ruleBadge: String?),
        applyDefaultPlainText: Bool
    ) {
        recordUsage(for: item)
        triggerGentlemanShimmer(for: item.id)
        HapticDetentEngine.stampConfirm()
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        let autoReady = autoPasteEnabled && AccessibilityPermissionHelper.isAccessibilityGranted
        let effectivePlain = resolved.request.asPlainText
        let explicitRichOverride = (item.kind == .richText && !effectivePlain && defaultPlainTextPaste && !applyDefaultPlainText)
        if let badge = resolved.ruleBadge {
            let appLabel = activeForegroundAppName ?? "App"
            showTransientFeedback(autoReady ? "Pasted for \(appLabel) (\(badge))" : "Copied for \(appLabel) (\(badge))")
        } else if autoReady {
            if explicitRichOverride {
                showTransientFeedback("Pasted with Formatting")
            } else {
                showTransientFeedback(effectivePlain ? (item.kind == .file ? "Pasted File Path" : "Pasted as Plain Text") : "Pasted")
            }
        } else {
            if explicitRichOverride {
                showTransientFeedback("Copied with Formatting")
            } else {
                showTransientFeedback(effectivePlain ? (item.kind == .file ? "Copied File Path" : "Copied as Plain Text") : "Copied to Clipboard")
            }
        }
    }

    public func selectAndCopy(_ item: ClipItem, asPlainText: Bool = false, applyDefaultPlainText: Bool = false) {
        guard let resolved = prepareCopyDispatch(
            for: item,
            asPlainText: asPlainText,
            applyDefaultPlainText: applyDefaultPlainText
        ) else { return }
        if requiresAsyncBlobLoad(resolved.request) {
            pasteDispatchGeneration &+= 1
            Task { @MainActor [weak self] in
                await self?.selectAndCopyAsync(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
            }
            return
        }
        pasteDispatchGeneration &+= 1
        dispatcher.dispatch(resolved.request)
        completeCopyDispatch(for: item, resolved: resolved, applyDefaultPlainText: applyDefaultPlainText)
    }

    public func selectAndCopyAsync(_ item: ClipItem, asPlainText: Bool = false, applyDefaultPlainText: Bool = false) async {
        guard let resolved = prepareCopyDispatch(
            for: item,
            asPlainText: asPlainText,
            applyDefaultPlainText: applyDefaultPlainText
        ) else { return }
        await dispatcher.dispatchAsync(resolved.request)
        completeCopyDispatch(for: item, resolved: resolved, applyDefaultPlainText: applyDefaultPlainText)
    }

    @discardableResult
    public func quickCopyAtIndex(_ index: Int, asPlainText: Bool = false) -> Bool {
        let list = visualDisplayedItems
        guard index >= 0 && index < list.count else { return false }
        if isMultiSelectMode {
            clearMultiSelection()
        }
        selectClip(at: index)
        if asPlainText {
            return handleAlternateFormatSelect(list[index])
        }
        return handleSmartSelect(list[index], asPlainText: false)
    }

    public func createManualSnippet(
        title: String?,
        content: String,
        pinboardID: UUID? = nil,
        pin: Bool = true
    ) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = (resolvedTitle?.isEmpty == false) ? resolvedTitle : nil
        let kind: ClipContentKind = analyzer.detectColor(in: trimmed) != nil
            ? .color
            : PasteboardContentExtractor.classifyText(trimmed)
        let clip = ClipItem(
            contentHash: "manual-\(UUID().uuidString)",
            kind: kind,
            title: cleanTitle,
            plainTextPreview: trimmed,
            sourceBundleID: Bundle.main.bundleIdentifier,
            sourceAppName: "PasteArc Snippet",
            isPinned: pin,
            pinboardID: pinboardID ?? selectedPinboardID,
            payloadByteSize: trimmed.utf8.count
        )
        showNewSnippetSheet = false
        if showRecentlyDeleted {
            updateFilter(reload: .none) { $0.showRecentlyDeleted = false }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("create snippet") {
                try await self.store.save(clip)
            }
            await self.reloadItems()
            if ok {
                self.showTransientFeedback("Created Snippet")
            }
        }
    }

    public func updateClipContent(_ item: ClipItem, newTitle: String?, newText: String) {
        let trimmedBody = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else {
            showTransientFeedback("Clip content cannot be empty")
            return
        }
        let trimmedTitle = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        let reclassifiedKind: ClipContentKind = analyzer.detectColor(in: trimmedBody) != nil
            ? .color
            : PasteboardContentExtractor.classifyText(trimmedBody)
        editingClipID = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("save clip changes") {
                try await self.store.updateContent(id: item.id, title: resolvedTitle, plainTextPreview: newText, kind: reclassifiedKind)
            }
            await self.reloadItems()
            if let updated = self.items.first(where: { $0.id == item.id }) {
                if self.inspectedItem?.id == item.id {
                    self.inspectedItem = updated
                }
                self.pasteQueue.syncUpdatedClip(updated)
                self.onSequenceStateChanged?()
            }
            if ok {
                self.showTransientFeedback("Saved Clip Changes")
            }
        }
    }

    public func openURLIfValid(_ item: ClipItem) {
        let raw = item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains(" ") else {
            showTransientFeedback("Invalid URL")
            return
        }
        let normalized = (raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://")) ? raw : "https://\(raw)"
        guard let url = URL(string: normalized), let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"), let host = url.host, host.contains(".") else {
            showTransientFeedback("Invalid URL")
            return
        }
        NSWorkspace.shared.open(url)
        showTransientFeedback("Opened Link")
    }

    public func copyCleanedURL(_ item: ClipItem) {
        let cleaned = analyzer.apply(.stripURLTrackers, to: item.plainTextPreview)
        copyCustomText(cleaned, label: "Copied Clean URL")
    }

    public func cancelGhostType() {
        ghostTypeTask?.cancel()
        ghostTypeTask = nil
        isGhostTyping = false
    }

    public func ghostType(_ item: ClipItem) {
        cancelGhostType()
        isGhostTyping = true
        let targetApp = TargetAppTracker.shared.resolvedTargetApp()
        let blobStoreRef = blobStore

        // Temporary dual Escape cancellation scope active strictly during Ghost Typing (0% idle CPU)
        let escapeScope = EscapeCancellationScope.install { [weak self] in
            self?.cancelGhostType()
        }
        ghostTypeTask = Task { @MainActor [weak self] in
            defer {
                escapeScope.invalidate()
                self?.isGhostTyping = false
                self?.ghostTypeTask = nil
            }
            guard let self else { return }

            // 1. Resolve full text payload from blobStore if oversized (never truncate to preview!)
            var textToType = item.plainTextPreview
            if let blobRef = item.blobReference,
               let blobStoreRef,
               item.payloadUTI == NSPasteboard.PasteboardType.string.rawValue || item.kind == .plainText || item.kind == .code || item.kind == .url {
                let url = blobStoreRef.blobURL(for: blobRef)
                if let data = await Task.detached(priority: .userInitiated, operation: {
                    try? Data(contentsOf: url, options: .mappedIfSafe)
                }).value, let fullString = String(data: data, encoding: .utf8), !fullString.isEmpty {
                    textToType = fullString
                }
            }
            guard !Task.isCancelled else { return }

            // 2. Deterministically restore & await target application activation before typing char 1
            if let targetApp {
                TargetAppTracker.shared.restoreFocus(to: targetApp)
            }
            _ = await FocusHandoffEngine.prepareTargetForDispatch(
                targetApp: targetApp,
                minimumSettleMs: 45
            )
            guard !Task.isCancelled else { return }

            let outcome = await self.ghostTyper.typeText(textToType, delayPerCharacterMs: 10, initialDelayMs: 0)
            switch outcome {
            case .typed(let count):
                self.recordUsage(for: item)
                self.showTransientFeedback("Ghost-typed \(count) characters")
            case .cancelled(let typedCount):
                self.showTransientFeedback("Ghost Type stopped (\(typedCount) chars typed)")
            case .blockedBySecureInput(let reason):
                self.showTransientFeedback(reason)
            case .sandboxFallbackCopied(let reason):
                self.showTransientFeedback(reason)
            }
        }
    }

    @discardableResult
    public func copyLatestAsPlainText() -> Bool {
        guard let latest = (recentUnfilteredItems.first ?? items.first) else {
            showTransientFeedback("Clipboard history is empty")
            return false
        }
        dispatchDirectPaste(latest, asPlainText: true, applyDefaultPlainText: false)
        return true
    }

    public func copyTransformed(_ item: ClipItem, using transformation: TextTransformation) {
        if hasOffloadedTextBlob(item) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let fullText = await self.resolveFullMergeTextAsync(for: item)
                let transformed = self.analyzer.apply(transformation, to: fullText)
                self.dispatcher.dispatch(PasteRequest(item: item, asPlainText: true, overrideText: transformed))
                self.recordUsage(for: item)
                HapticDetentEngine.stampConfirm()
                FeedbackSoundPlayer.playCopyCue(enabled: self.soundFeedbackEnabled)
                self.showTransientFeedback("Copied (\(transformation.displayName))")
            }
            return
        }
        let transformed = analyzer.apply(transformation, to: item.plainTextPreview)
        dispatcher.dispatch(PasteRequest(item: item, asPlainText: true, overrideText: transformed))
        recordUsage(for: item)
        HapticDetentEngine.stampConfirm()
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback("Copied (\(transformation.displayName))")
    }

    public func copyCustomText(_ text: String, label: String = "Copied") {
        let dummy = ClipItem(contentHash: "custom", kind: .plainText, plainTextPreview: text)
        dispatcher.dispatch(PasteRequest(item: dummy, asPlainText: true, overrideText: text))
        HapticDetentEngine.stampConfirm()
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback(label)
    }

    // MARK: - Paste Sequence Dispatch (Forwarded to PasteSequenceOrchestrator)

    public func dispatchNextQueuedItem() {
        sequenceOrchestrator.dispatchNextQueuedItem()
    }

    public func cancelPasteAllSequence() {
        sequenceOrchestrator.cancelPasteAllSequence()
    }

    public func pasteAllInSequence(restoreTargetFocus: @escaping () -> Void) {
        sequenceOrchestrator.pasteAllInSequence(restoreTargetFocus: restoreTargetFocus)
    }

    public func pasteSequenceBundle(format: SequenceBundleFormat, restoreTargetFocus: @escaping () -> Void) {
        sequenceOrchestrator.pasteSequenceBundle(format: format, restoreTargetFocus: restoreTargetFocus)
    }

    public func runPinboardAsSequence(_ board: Pinboard) {
        guard pasteSequenceEnabled else {
            showTransientFeedback("Paste Sequence is disabled in Settings")
            return
        }
        sequenceOrchestrator.runPinboardAsSequence(board)
    }
}
