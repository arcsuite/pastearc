import AppKit
import Foundation
import AppCore
import CoreModels
import ContentIntelligence
import StorageEngine
import PlatformServices

/// SRP Module: Capture Pipeline, Maintenance, FTS5/Fuzzy Querying, Reload Scheduling, Ephemeral Secrets & Feedback.
extension AppCoordinator {

    func sweepOrphanBlobs() async {
        guard let blobStore else { return }
        if let activeRefs = try? await store.activeBlobReferences() {
            let retained = activeRefs.union(pasteQueue.referencedBlobReferences())
            await performStorageMutation("sweep orphan blobs", showErrorBanner: false) {
                _ = try await blobStore.sweepOrphans(retaining: retained)
            }
        }
    }

    public func performMaintenance() async {
        let now = Date()
        ephemeralSecrets = EphemeralSecretVaultCore.pruneExpired(ephemeralSecrets, now: now)
        if let existing = try? await store.fetch(matching: ClipQuery(limit: 5000)) {
            let legacyIDs = existing.filter { $0.sensitivity == .sensitiveSecret }.map(\.id)
            if !legacyIDs.isEmpty {
                await performStorageMutation("delete legacy secrets", showErrorBanner: false) {
                    for id in legacyIDs {
                        try await store.delete(id: id)
                    }
                }
            }
        }
        var purgedIDs: [UUID] = []
        await performStorageMutation("purge expired clips", showErrorBanner: false) {
            purgedIDs = try await store.purgeExpiredReturningIDs(
                referenceDate: now,
                trashRetentionDays: 30,
                historyRetentionInterval: retentionPolicy.timeInterval
            )
        }
        if !purgedIDs.isEmpty {
            let idSet = Set(purgedIDs)
            for id in idSet { pasteQueue.removeClip(id: id, purgeHistory: true) }
            clearDeletedReferences(for: idSet)
            onSequenceStateChanged?()
        }
        var evictedIDs: [UUID] = []
        let protectedBlobs = pasteQueue.referencedBlobReferences()
        await performStorageMutation("enforce storage quota", showErrorBanner: false) {
            evictedIDs = try await store.enforceQuotaReturningIDs(
                storageQuota,
                blobStore: blobStore,
                protectedBlobReferences: protectedBlobs
            )
        }
        if !evictedIDs.isEmpty {
            clearDeletedReferences(for: Set(evictedIDs))
        }
        await sweepOrphanBlobs()
    }

    func handleCaptured(_ item: ClipItem) async {
        // Kind Read-Only mode: once the 14-day trial expires without activation, pause new captures
        // while keeping existing history, search, pinning, and export 100% accessible.
        guard LicenseManager.shared.isCaptureAllowed else { return }

        let panelVisible = isMainPanelVisible
        let wasAtFront = (selectedIndex == 0 && timeMachineMinutesBack == 0 && searchText.isEmpty && !showRecentlyDeleted)
        if item.sensitivity == .sensitiveSecret {
            ephemeralSecrets = EphemeralSecretVaultCore.insertSecret(item, into: ephemeralSecrets)
            if panelVisible {
                triggerCaptureAmbientPulse(for: item)
                await reloadItems(resetToStart: wasAtFront, animateScroll: true)
            } else {
                await refreshLightweightForBackgroundCapture(inserting: item)
            }
            return
        }

        do {
            try await store.save(item)
        } catch {
            showTransientFeedback("Could not save clip to database")
            await LocalDiagnosticLogger.shared.log("Storage", "Failed to save clip: \(error.localizedDescription)")
            return
        }
        var evictedIDs: [UUID] = []
        let protectedBlobs = pasteQueue.referencedBlobReferences()
        await performStorageMutation("enforce storage quota after capture", showErrorBanner: false) {
            evictedIDs = try await store.enforceQuotaReturningIDs(
                storageQuota,
                blobStore: blobStore,
                protectedBlobReferences: protectedBlobs
            )
        }
        if !evictedIDs.isEmpty {
            clearDeletedReferences(for: Set(evictedIDs))
        }
        if pasteSequenceEnabled {
            pasteQueue.observeNewlyCapturedClip(item)
            onSequenceStateChanged?()
        }
        if panelVisible {
            triggerCaptureAmbientPulse(for: item)
            await reloadItems(resetToStart: wasAtFront, animateScroll: true)
        } else {
            await refreshLightweightForBackgroundCapture(inserting: item, forceReload: !evictedIDs.isEmpty)
        }

        if autoOCREnabled, item.kind == .image, let blobRef = item.blobReference, let blobStore {
            let imageURL = blobStore.blobURL(for: blobRef)
            let clipID = item.id
            let engine = ocrEngine
            let clipStore = store
            ocrInProgressIDs.insert(clipID)
            Task.detached(priority: .utility) { [weak self] in
                let recognized = try? await engine.recognizeText(at: imageURL)
                let cleaned = recognized?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !cleaned.isEmpty {
                    do {
                        try await clipStore.updateOCRText(id: clipID, ocrText: cleaned)
                    } catch {
                        await LocalDiagnosticLogger.shared.log("Storage", "Failed to persist auto-OCR text: \(error.localizedDescription)")
                    }
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    _ = self.ocrInProgressIDs.remove(clipID)
                    Task { @MainActor in
                        if self.isMainPanelVisible {
                            await self.reloadItems()
                        } else {
                            await self.refreshLightweightForBackgroundCapture(forceReload: true)
                        }
                    }
                }
            }
        }
    }

    /// Lightweight O(1) in-memory refresh used on background `⌘C` captures while the Main Panel is hidden.
    /// Keeps Revolver, Inline Hook, Shortcuts, Spotlight, and secret auto-expiry 100% live without
    /// re-fetching 120 rows from SQLite on every copy (falls back to SQLite only on initial load, eviction, or OCR update).
    private func refreshLightweightForBackgroundCapture(inserting item: ClipItem? = nil, forceReload: Bool = false) async {
        let now = Date()
        let liveSecrets = activeUnfilteredEphemeralSecrets(now: now)
        if !forceReload, let inserted = item, !recentUnfilteredItems.isEmpty {
            let existingRegular = recentUnfilteredItems.filter {
                $0.sensitivity != .sensitiveSecret
                    && $0.id != inserted.id
                    && (inserted.sensitivity == .sensitiveSecret || $0.contentHash != inserted.contentHash)
            }
            let updatedRegular: [ClipItem] = inserted.sensitivity == .sensitiveSecret
                ? Array(existingRegular.prefix(120))
                : Array(([inserted] + existingRegular).prefix(120))
            let merged = liveSecrets + updatedRegular
            self.recentUnfilteredItems = merged
            scheduleNextSecretExpiry(from: merged)
            if spotlightIndexingEnabled {
                SpotlightIndexManager.syncIndex(items: merged, enabled: true)
            }
            return
        }
        if let recent = try? await store.fetch(matching: ClipQuery(limit: 120)) {
            let merged = liveSecrets + recent
            self.recentUnfilteredItems = merged
            scheduleNextSecretExpiry(from: merged)
            if spotlightIndexingEnabled {
                SpotlightIndexManager.syncIndex(items: merged, enabled: true)
            }
        } else {
            scheduleNextSecretExpiry(from: liveSecrets)
        }
    }

    func scheduleDebouncedReload(resetToStart: Bool = false, animateScroll: Bool = false) {
        searchDebounceTask?.cancel()
        searchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            await self?.reloadVisibleClips(resetToStart: resetToStart, animateScroll: animateScroll)
        }
    }

    func scheduleDebouncedTimelineReload(animateScroll: Bool = false) {
        timelineDebounceTask?.cancel()
        timelineDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else { return }
            await self?.reloadVisibleClips(refreshHistogram: false, resetToStart: true, animateScroll: animateScroll)
        }
    }

    /// Fast, zero-overhead clip list reload for search keystrokes, filter changes, tab switches, and Timeline scrubbing.
    /// Uses SQLite's pre-normalized bilingual FTS5 index directly without running auxiliary stats or expiration purges.
    public func reloadVisibleClips(refreshHistogram: Bool = true, resetToStart: Bool = false, animateScroll: Bool = true) async {
        visibleReloadGeneration &+= 1
        let gen = visibleReloadGeneration
        let now = Date()
        let cutoffBefore: Date? = timeMachineMinutesBack > 0
            ? now.addingTimeInterval(-timeMachineMinutesBack * 60.0)
            : nil
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        let previousSelectedID = resetToStart ? nil : selectedClipID
        if showRecentlyDeleted {
            if let trashed = try? await store.fetchRecentlyDeleted(limit: 100) {
                guard gen == visibleReloadGeneration else { return }
                self.trashItems = trashed
            }
            guard gen == visibleReloadGeneration else { return }
            if resetToStart {
                selectedIndex = 0
                selectedClipID = nil
                selectionAnchorIndex = nil
            }
            reconcileSelectionAfterListChange(preferringID: previousSelectedID)
            if resetToStart {
                selectionStore.requestScrollToStart(animated: animateScroll)
            }
            return
        }

        let query = ClipQuery(
            searchText: trimmedSearch,
            kindFilter: selectedKind,
            pinboardID: selectedPinboardID,
            pinnedOnly: showPinnedOnly,
            sourceAppName: sourceAppFilter,
            hasOCROnly: hasOCROnly,
            createdAfter: nil,
            createdBefore: cutoffBefore,
            limit: pageLimit
        )

        if var fetched = try? await store.fetch(matching: query) {
            // Run off-main-thread multilingual fuzzy + semantic augmentation when FTS5 returns fewer than 5 exact hits
            let allowAugmentation = fetched.count < 5 && (
                trimmedSearch.count >= 3 ||
                (trimmedSearch.count >= 1 && SearchTextNormalizer.containsUnsegmentedScript(trimmedSearch))
            )
            if allowAugmentation {
                let broad = ClipQuery(
                    searchText: "",
                    kindFilter: selectedKind,
                    pinboardID: selectedPinboardID,
                    pinnedOnly: showPinnedOnly,
                    sourceAppName: sourceAppFilter,
                    hasOCROnly: hasOCROnly,
                    createdAfter: nil,
                    createdBefore: cutoffBefore,
                    limit: min(max(pageLimit, 600), 1500)
                )
                if let candidates = try? await store.fetch(matching: broad), gen == visibleReloadGeneration {
                    let exactIDs = Set(fetched.map(\.id))
                    let searchCopy = trimmedSearch
                    let exactCount = fetched.count
                    let augmented: [ClipItem] = await Task.detached(priority: .userInitiated) {
                        var extras = FuzzySearchEngine.rankMatches(
                            query: searchCopy,
                            in: candidates,
                            excluding: exactIDs,
                            maxResults: 30
                        )
                        guard !Task.isCancelled else { return [] }
                        if exactCount + extras.count < 5 {
                            let combinedIDs = exactIDs.union(extras.map(\.id))
                            let semantic = SemanticSearchEngine.semanticMatches(
                                query: searchCopy,
                                in: candidates,
                                excluding: combinedIDs,
                                maxResults: 20
                            )
                            extras.append(contentsOf: semantic)
                        }
                        return extras
                    }.value
                    guard gen == visibleReloadGeneration else { return }
                    fetched.append(contentsOf: augmented)
                }
            }
            guard gen == visibleReloadGeneration else { return }
            let activeSecrets = filteredActiveEphemeralSecrets(now: now, search: trimmedSearch, cutoffBefore: cutoffBefore)
            let merged = activeSecrets + fetched
            self.items = merged
            self.canLoadMore = fetched.count >= pageLimit
            if resetToStart {
                selectedIndex = 0
                selectedClipID = nil
                selectionAnchorIndex = nil
            }
            reconcileSelectionAfterListChange(preferringID: previousSelectedID)
            if resetToStart {
                selectionStore.requestScrollToStart(animated: animateScroll)
            }
            scheduleNextSecretExpiry(from: merged)
        }

        if showTimeMachine && refreshHistogram {
            await refreshTimelineHistogram(now: now)
        }
    }

    /// Searches all active clips in the offline store (used by Apple Shortcuts / App Intents).
    public func searchAllActiveClips(query: String, limit: Int = 7) async -> [ClipItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(recentUnfilteredItems.prefix(limit)) }
        let now = Date()
        let liveSecrets = activeUnfilteredEphemeralSecrets(now: now).filter {
            SearchTextNormalizer.matches(query: trimmed, in: $0)
        }
        var fetched = (try? await store.fetch(matching: ClipQuery(searchText: trimmed, limit: max(limit, 24)))) ?? []
        if fetched.count < 3 && (trimmed.count >= 3 || (trimmed.count >= 1 && SearchTextNormalizer.containsUnsegmentedScript(trimmed))) {
            if let candidates = try? await store.fetch(matching: ClipQuery(searchText: "", limit: 600)) {
                let existingIDs = Set(fetched.map(\.id))
                let fuzzy = FuzzySearchEngine.rankMatches(query: trimmed, in: candidates, excluding: existingIDs, maxResults: max(limit, 12))
                fetched.append(contentsOf: fuzzy)
            }
        }
        var seen = Set<UUID>()
        var combined: [ClipItem] = []
        for clip in (liveSecrets + fetched) {
            if seen.insert(clip.id).inserted {
                combined.append(clip)
                if combined.count >= limit { break }
            }
        }
        return combined
    }

    /// Refreshes auxiliary workspace metadata (storage summary, distinct source apps, trash, pinboards, and timeline stats)
    /// only on data mutations or window reopen — never on search keystrokes.
    public func refreshAuxiliaryMetadata(purgeExpired: Bool = false) async {
        let now = Date()
        if purgeExpired {
            var purgedIDs: [UUID] = []
            await performStorageMutation("purge expired clips during refresh", showErrorBanner: false) {
                purgedIDs = try await store.purgeExpiredReturningIDs(
                    referenceDate: now,
                    trashRetentionDays: 30,
                    historyRetentionInterval: retentionPolicy.timeInterval
                )
            }
            if !purgedIDs.isEmpty {
                let idSet = Set(purgedIDs)
                for id in idSet { pasteQueue.removeClip(id: id, purgeHistory: true) }
                clearDeletedReferences(for: idSet)
                onSequenceStateChanged?()
            }
        }
        if let stats = try? await store.fetchWorkspaceStats(since: now.addingTimeInterval(-7 * 86_400)) {
            self.pinboardClipCounts = stats.pinboardCounts
            if showTimeMachine {
                if selectedKind != nil || selectedPinboardID != nil || selectedSmartPinboard != nil || showPinnedOnly || hasOCROnly || sourceAppFilter != nil {
                    await refreshTimelineHistogram(now: now)
                } else {
                    self.timelineActivityDates = stats.timelineDates
                }
            }
        }
        if let apps = try? await store.fetchDistinctSourceApps() { self.availableSourceApps = apps }
        if let summary = try? await store.fetchStorageSummary() { self.storageSummary = summary }
        if let recent = try? await store.fetch(matching: ClipQuery(limit: 120)) {
            let liveSecrets = activeUnfilteredEphemeralSecrets(now: now)
            self.recentUnfilteredItems = liveSecrets + recent
        }
        if let trashed = try? await store.fetchRecentlyDeleted(limit: 100) { self.trashItems = trashed }
        if let activeApp = sourceAppFilter, !activeApp.isEmpty {
            let existsInActive = availableSourceApps.contains { $0.localizedCaseInsensitiveCompare(activeApp) == .orderedSame }
            let existsInTrash = showRecentlyDeleted && trashItems.contains { ($0.sourceAppName ?? "").localizedCaseInsensitiveCompare(activeApp) == .orderedSame }
            if !existsInActive && !existsInTrash {
                updateFilter(reload: .none) { $0.sourceAppFilter = nil }
            }
        }
        if let boards = try? await store.fetchPinboards() { self.pinboards = boards }
    }

    func refreshTimelineHistogram(now: Date) async {
        let histQuery = ClipQuery(
            searchText: "",
            kindFilter: selectedKind,
            pinboardID: selectedPinboardID,
            pinnedOnly: showPinnedOnly,
            hasOCROnly: hasOCROnly,
            createdAfter: now.addingTimeInterval(-7 * 86_400),
            createdBefore: nil,
            limit: 2000
        )
        if var histClips = try? await store.fetch(matching: histQuery) {
            if let smartBoard = selectedSmartPinboard {
                histClips = histClips.filter { smartBoard.matches($0, now: now) }
            }
            if let appFilter = sourceAppFilter, !appFilter.isEmpty {
                histClips = histClips.filter { ($0.sourceAppName ?? "").localizedCaseInsensitiveCompare(appFilter) == .orderedSame }
            }
            self.timelineActivityDates = histClips.map(\.createdAt)
        }
    }

    /// Full reload used on data mutations (capture, delete, restore, pinboard edit, reopen).
    public func reloadItems(resetToStart: Bool = false, animateScroll: Bool = true) async {
        await refreshAuxiliaryMetadata(purgeExpired: true)
        await reloadVisibleClips(resetToStart: resetToStart, animateScroll: animateScroll)
        if spotlightIndexingEnabled {
            SpotlightIndexManager.syncIndex(items: self.recentUnfilteredItems, enabled: true)
        }
    }

    private func activeUnfilteredEphemeralSecrets(now: Date) -> [ClipItem] {
        ephemeralSecrets = EphemeralSecretVaultCore.pruneExpired(ephemeralSecrets, now: now)
        return ephemeralSecrets
    }

    private func filteredActiveEphemeralSecrets(now: Date, search: String, cutoffBefore: Date? = nil) -> [ClipItem] {
        ephemeralSecrets = EphemeralSecretVaultCore.pruneExpired(ephemeralSecrets, now: now)
        return EphemeralSecretVaultCore.filterActiveSecrets(
            ephemeralSecrets,
            now: now,
            filter: filterState,
            trimmedSearch: search,
            cutoffBefore: cutoffBefore
        )
    }

    private func scheduleNextSecretExpiry(from clips: [ClipItem]) {
        secretExpiryTask?.cancel()
        secretExpiryTask = nil
        guard let next = EphemeralSecretVaultCore.nextExpiringSecret(in: clips, now: Date()) else { return }
        let expiringID = next.clipID
        secretExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(next.preSnapDelaySeconds))
            guard !Task.isCancelled, let self else { return }
            self.feedbackStore.markDissolving(id: expiringID)
            try? await Task.sleep(for: .milliseconds(480))
            guard !Task.isCancelled else { return }
            self.feedbackStore.clearDissolving(id: expiringID)
            self.ephemeralSecrets.removeAll { $0.id == expiringID }
            self.onDismissAirClipForClipID?(expiringID)
            self.pasteQueue.removeClip(id: expiringID)
            self.clearDeletedReferences(for: [expiringID])
            self.onSequenceStateChanged?()
            await self.reloadItems()
        }
    }

    public func notifyTransientFeedback(_ message: String) {
        showTransientFeedback(message)
    }

    func showTransientFeedback(_ message: String, keepUndo: Bool = false) {
        feedbackDismissTask?.cancel()
        lastFeedbackBanner = message
        if NSWorkspace.shared.isVoiceOverEnabled {
            let target: Any = NSApp.mainWindow ?? (NSApp as Any)
            NSAccessibility.post(
                element: target,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: message,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue
                ]
            )
        }
        let delay: Double = keepUndo ? 4.5 : 1.8
        feedbackDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            if self?.lastFeedbackBanner == message {
                self?.lastFeedbackBanner = nil
            }
        }
    }
}
