import AppKit
import Foundation
import ServiceManagement
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import PrivacyShield
import StorageEngine
import PlatformServices

/// SRP Module: Coordinator Lifecycle (start/stop, sleep/wake), Idle & Memory-Pressure Cache Trimming,
/// Watched Screenshots Folder, Storage Paths & Serialized Storage Mutation Wrapper.
extension AppCoordinator {

    public func usageCount(for item: ClipItem) -> Int {
        usageCounts[item.id.uuidString] ?? 0
    }

    func recordUsage(for item: ClipItem) {
        usageCounts = UsageCounterCore.increment(clipID: item.id, in: usageCounts)
        usageRevision &+= 1
        SettingsStore.set(usageCounts, for: .usageCounts)
        let clipStore = store
        let id = item.id
        Task { @MainActor [weak self] in
            await self?.performStorageMutation("update clip usage", showErrorBanner: false) {
                try await clipStore.touchLastUsed(id: id)
            }
        }
    }

    /// Executes a serialized storage mutation directly on `store` (which enforces internal FIFO serialization),
    /// recording any failure to `LocalDiagnosticLogger` instead of silently swallowing errors.
    @discardableResult
    func performStorageMutation(
        _ context: String,
        showErrorBanner: Bool = true,
        _ work: () async throws -> Void
    ) async -> Bool {
        do {
            try await work()
            return true
        } catch {
            if showErrorBanner {
                showTransientFeedback("Storage error: could not \(context)")
            }
            await LocalDiagnosticLogger.shared.log("Storage", "Failed to \(context): \(error.localizedDescription)")
            return false
        }
    }

    public func start() {
        PasteArcIntentBridge.coordinator = self
        let activeRoot = storageDirectoryURL
        Task { await LocalDiagnosticLogger.shared.setBaseDirectory(activeRoot) }
        accessibilityGrantObserver.stop()
        accessibilityGrantObserver.start { [weak self] in
            self?.refreshAccessibilityStatus()
        }
        monitor.start { [weak self] capturedItem in
            Task { @MainActor [weak self] in
                await self?.handleCaptured(capturedItem)
            }
        }
        restoreWatchedScreenshotsFolderIfBookmarked()
        if isUsingInMemoryFallback {
            let reason = storageStartupError ?? "Database unavailable"
            showTransientFeedback("Storage error — running in temporary memory mode. History won't persist.", keepUndo: true)
            Task { await LocalDiagnosticLogger.shared.log("Storage", "SQLite open failed, fell back to InMemoryClipStore: \(reason)") }
        } else if let sqliteStore = store as? SQLiteFTS5ClipStore, sqliteStore.didRecoverFromCorruption {
            showTransientFeedback("Recovered database — corrupted file backed up safely", keepUndo: true)
            let backupPath = sqliteStore.quarantinedCorruptPath ?? "Application Support"
            Task { await LocalDiagnosticLogger.shared.log("Storage", "SQLite self-healed via quarantine: \(backupPath)") }
        } else if isCustomStorageUnavailable {
            showTransientFeedback("Custom storage folder unavailable — temporarily using default location", keepUndo: true)
            let missing = configuredCustomStorageDisplayPath ?? "custom path"
            Task { await LocalDiagnosticLogger.shared.log("Storage", "Custom storage path unavailable at launch: \(missing)") }
        }
        Task {
            await performMaintenance()
            await reloadItems()
            onInitialCatalogLoaded?()
        }
    }

    /// Updates main panel visibility, cancelling or scheduling an idle cache & backing-buffer trim after 45s hidden.
    public func setMainPanelVisible(_ visible: Bool) {
        guard isMainPanelVisible != visible else { return }
        isMainPanelVisible = visible
        idleCacheTrimTask?.cancel()
        idleCacheTrimTask = nil
        if !visible {
            idleCacheTrimTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(45))
                guard !Task.isCancelled, let self, !self.isMainPanelVisible else { return }
                self.trimCachesForIdle()
            }
        }
    }

    /// Gently trims decoded image, palette, Color DNA, projection, idle clip arrays, and hidden Retina panel backing buffers after 45s idle.
    public func trimCachesForIdle() {
        thumbnailCache.evictAll()
        thumbnailCells.removeAll()
        paletteCache.removeAll()
        paletteCells.removeAll()
        colorDNACache.removeAll()
        colorDNACells.removeAll()
        cachedSmartPinboardCounts = nil
        FileVisualMetadataCache.shared.trim(keepingRecent: 15)
        projectionCache.invalidate()
        trashItems.removeAll()
        if items.count > 60 {
            items = Array(items.prefix(60))
            pageLimit = 500
            canLoadMore = true
        }
        if !showTimeMachine {
            timelineActivityDates.removeAll()
        }
        onIdleMemoryTrim?()
    }

    /// Evicts in-memory thumbnail, palette, Color DNA, and file visual caches under macOS memory pressure.
    public func evictCachesForMemoryPressure() {
        thumbnailCache.evictAll()
        thumbnailCells.removeAll()
        paletteCache.removeAll()
        paletteCells.removeAll()
        colorDNACache.removeAll()
        colorDNACells.removeAll()
        cachedSmartPinboardCounts = nil
        FileVisualMetadataCache.shared.evictAll()
        AppIconCache.shared.evictAll()
        projectionCache.invalidate()
        if !showTimeMachine {
            timelineActivityDates.removeAll()
        }
    }

    /// Pauses clipboard monitoring while the Mac sleeps or locks; optionally vaporizes RAM-only secrets on screen lock.
    public func handleSystemSleepOrLock(vaporizeSecrets: Bool) {
        monitor.isPaused = true
        if vaporizeSecrets && !ephemeralSecrets.isEmpty {
            let expiredIDs = ephemeralSecrets.map(\.id)
            ephemeralSecrets.removeAll()
            for id in expiredIDs {
                onDismissAirClipForClipID?(id)
            }
            Task { await reloadVisibleClips() }
        }
    }

    /// Cleanly re-arms clipboard monitoring on Mac wake / session unlock (respecting user's manual pause state).
    public func handleSystemWakeOrUnlock() {
        monitor.isPaused = isCapturePaused
        refreshActiveContext()
    }

    public func stop() {
        if radialConfigSaveTask != nil {
            radialConfigSaveTask?.cancel()
            radialConfigSaveTask = nil
            radialWheelConfig.save()
        }
        idleCacheTrimTask?.cancel()
        idleCacheTrimTask = nil
        NativeQuickLookController.shared.close()
        speechController.stop()
        cancelGhostType()
        cancelPasteAllSequence()
        searchDebounceTask?.cancel()
        timelineDebounceTask?.cancel()
        capturePulseResetTask?.cancel()
        feedbackDismissTask?.cancel()
        secretExpiryTask?.cancel()
        pauseAutoResumeTask?.cancel()
        if let obs = pauseAppSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            pauseAppSwitchObserver = nil
        }
        accessibilityGrantObserver.stop()
        cachedSmartPinboardCounts = nil
        ephemeralSecrets.removeAll()
        monitor.stop()
        screenshotMonitor.stop()
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeSecurityScopedURL = nil
        StorageLocationResolver.releaseSecurityScopedAccess()
        shortcutManager.unregisterAll()
        if let sqliteStore = store as? SQLiteFTS5ClipStore {
            Task { await sqliteStore.checkpointWAL() }
        }
    }

    public func watchScreenshotsFolder(_ directory: URL) {
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeSecurityScopedURL = nil
        if let bookmark = try? directory.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            SettingsStore.set(bookmark, for: .watchedScreenshotsBookmark)
        }
        watchedScreenshotsPath = directory.path
        screenshotMonitor.startWatching(directory: directory) { [weak self] screenshotItem in
            Task { @MainActor [weak self] in
                await self?.handleCaptured(screenshotItem)
            }
        }
    }

    public func stopWatchingScreenshots() {
        screenshotMonitor.stop()
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeSecurityScopedURL = nil
        SettingsStore.set(nil as Data?, for: .watchedScreenshotsBookmark)
        watchedScreenshotsPath = nil
    }

    public var storageDirectoryURL: URL {
        StorageLocationResolver.activePaths().rootDirectory
    }

    public var isUsingCustomStorageLocation: Bool {
        StorageLocationResolver.isUsingCustomLocation
    }

    public var isCustomStorageUnavailable: Bool {
        StorageLocationResolver.isCustomLocationUnavailable
    }

    public var configuredCustomStorageDisplayPath: String? {
        StorageLocationResolver.configuredCustomDisplayPath
    }

    public var storageDisplayPath: String {
        StorageLocationResolver.abbreviatedDisplayPath(for: storageDirectoryURL)
    }

    /// Safely migrates PasteArc's SQLite database, SHA-256 blobs, and Paste Sequence files
    /// to a user-selected folder using two-phase commit:
    /// 1) Copy & verify (`PRAGMA quick_check`) while keeping source intact
    /// 2) Close SQLite handle & durably persist the new pointer in `UserDefaults`
    /// 3) Remove old PasteArc-owned artifacts ONLY after the pointer is committed
    public func migrateStorageLocation(
        to selectedFolder: URL,
        existingDestinationPolicy: ExistingDestinationPolicy = .attachExisting
    ) async throws -> StorageMigrationResult {
        let currentRoot = storageDirectoryURL
        let targetRoot = try StorageLocationEngine.validateDestination(from: currentRoot, selectedFolder: selectedFolder)

        // Pause live capture and flush SQLite WAL before copying
        monitor.isPaused = true
        screenshotMonitor.stop()
        if let sqliteStore = store as? SQLiteFTS5ClipStore {
            await sqliteStore.drainWrites()
            await sqliteStore.checkpointWAL()
        }

        do {
            // Phase 1: Copy + verify destination WITHOUT deleting source yet (power-loss safe)
            let result = try await Task.detached(priority: .userInitiated) {
                try StorageLocationEngine.migrateData(
                    from: currentRoot,
                    to: targetRoot,
                    existingDestinationPolicy: existingDestinationPolicy,
                    removeSourceArtifactsAfterVerify: false
                )
            }.value

            // Phase 2: Close live SQLite handle and durably commit the new storage pointer
            if let sqliteStore = store as? SQLiteFTS5ClipStore {
                await sqliteStore.close()
            }
            StorageLocationResolver.saveCustomRootDirectory(result.targetRoot)
            UserDefaults.standard.synchronize()

            // Phase 3: Remove old PasteArc-owned artifacts ONLY after pointer is persisted
            if result.mode == .migrated {
                await Task.detached(priority: .userInitiated) {
                    _ = try? StorageLocationEngine.eraseAllPasteArcData(at: currentRoot)
                }.value
            }

            // Re-point diagnostic logger to the new storage folder BEFORE logging so we never recreate the old folder
            await LocalDiagnosticLogger.shared.setBaseDirectory(result.targetRoot)
            await LocalDiagnosticLogger.shared.log(
                "Storage",
                "Storage location updated (\(result.mode.rawValue)) to \(StorageLocationResolver.abbreviatedDisplayPath(for: result.targetRoot))"
            )
            return result
        } catch {
            // Restore capture state if migration aborted before completion
            monitor.isPaused = isCapturePaused
            restoreWatchedScreenshotsFolderIfBookmarked()
            throw error
        }
    }

    /// Migrates PasteArc data back to the default `~/Library/Application Support/PasteArc` folder.
    /// Safely archives any stale fallback database in Application Support instead of silently abandoning custom data.
    public func resetStorageLocationToDefault() async throws -> StorageMigrationResult {
        let defaultRoot = StoragePaths.defaultRootDirectory()
        try FileManager.default.createDirectory(at: defaultRoot, withIntermediateDirectories: true)
        return try await migrateStorageLocation(
            to: defaultRoot,
            existingDestinationPolicy: .archiveExistingAndMigrate
        )
    }

    /// Resets all PasteArc user preferences (appearance, shortcuts, Revolver, Shake Wheel, Air Clips,
    /// Finder Cut, Burn Copy, Privacy toggles, Ignored Apps, and Paste Sequence settings) back to factory defaults
    /// while preserving clipboard history, Pinned items, Pinboards, media blobs, saved Sequences, and storage folder.
    public func resetPreferencesOnly() {
        SettingsStore.resetPreferencesKeepingDataAndStorage()
        stopWatchingScreenshots()

        // Core Behavior & Feature Toggles
        autoPasteEnabled = AccessibilityPermissionHelper.isDirectBuild
        revolverEnabled = true
        revolverShowItemIcons = true
        pasteSequenceEnabled = true
        finderCutEnabled = AccessibilityPermissionHelper.isDirectBuild
        finderCutShowHUD = true
        finderCutStickyMiniPill = true
        finderCutHUDPosition = .bottomCenter
        finderCutHUDSize = .standard
        finderCutHapticFeedback = true
        finderCutCancelOnEscape = true
        finderCutSkipHistory = true
        autoOCREnabled = true
        showSmartPinboards = true
        inlineTextHookMode = .smart
        inlineHookMutedBundleIDs = []
        airClipConfig = AirClipConfiguration()
        defaultPlainTextPaste = false
        singleClickToCopy = false
        dismissAccessibilityBanner = false

        // Privacy Shield
        excludedBundleIDs = Array(DefaultPrivacyShield.defaultExcludedBundleIDs).sorted()
        secretAutoExpireSeconds = 45.0
        autoDetectSecretsEnabled = true
        safeModeForCreativeApps = true
        ignoreUniversalClipboard = false
        requireTouchIDForSecrets = false
        burnCopyEnabled = true
        burnCopyTimeoutSeconds = BurnCopyPolicy.defaultTimeoutSeconds
        hideInScreenSharing = false

        // Appearance, Accessibility & Sensory Feedback
        viewMode = .horizontalGrid
        surfaceAppearance = .liquidGlass
        colorThemeMode = .system
        isWindowPinned = false
        isCompactDensity = false
        showScrollbars = false
        showShortcutHints = false
        userFontScale = 1.0
        soundVolumePercent = 100
        hapticFeedbackStrength = .full

        // System Integration, Storage Limits & Shortcuts
        showInDock = true
        showInMenuBar = true
        spotlightIndexingEnabled = false
        contextAutoRulesEnabled = true
        contextPasteRules = ContextPasteRulesEngine.defaultRules
        retentionPolicy = .thirtyDays
        storageQuota = StorageQuota()
        shortcutConfig = ShortcutConfiguration()

        // Shake Wheel & Paste Sequence preferences (keeping active steps & presets intact)
        radialConfigSaveTask?.cancel()
        radialConfigSaveTask = nil
        radialWheelConfig = RadialWheelConfiguration()
        radialWheelConfig.save()
        pasteQueue.resetPreferencesToDefaults()

        // Reset Main Stage frame back to Center-Stage default
        onResetWindowPosition?()
        showTransientFeedback("All preferences reset to defaults (history preserved)")
        Task { await LocalDiagnosticLogger.shared.log("Settings", "Reset preferences to factory defaults (kept clipboard data & storage location)") }
    }

    /// Permanently erases all local PasteArc data (SQLite database, media blobs, Paste Sequences,
    /// RAM secrets, system clipboard, Spotlight index, backup passphrase, temp drag files, diagnostic logs,
    /// and preferences).
    /// Supports either quitting cleanly for uninstall (also unregistering Launch at Login) or relaunching fresh.
    public func eraseAllLocalDataAndReset(quitAfterReset: Bool) async throws {
        let currentRoot = storageDirectoryURL
        let defaultRoot = StoragePaths.defaultRootDirectory()

        // 1. Stop live pipelines and clear volatile memory + system integrations
        stop()
        ephemeralSecrets.removeAll()
        items.removeAll()
        recentUnfilteredItems.removeAll()
        trashItems.removeAll()
        pinboards.removeAll()
        deletedClipUndoStack.removeAll()
        onCloseAllAirClipsRequested?()
        await pasteQueue.clearAndDrainForReset()
        PasteboardCoordinator.shared.clear()
        await SpotlightIndexManager.clearAllAndWait()
        BackupKeychainStore.deletePassphrase()
        Self.cleanupMultiDragTempFiles(olderThanSeconds: 0)
        NativeQuickLookController.pruneStaleTempFiles(olderThanSeconds: 0)
        RadialMorphOrchestrator.pruneStaleTempFilesSync(olderThanSeconds: 0)

        // 2. Drain SQLite writes & close handle completely so shutdown never recreates -wal/-shm
        if let sqliteStore = store as? SQLiteFTS5ClipStore {
            await sqliteStore.close()
        }

        // 3. Clear diagnostic logs and remove PasteArc-owned files from active & default storage directories
        await LocalDiagnosticLogger.shared.clear()
        try StorageLocationEngine.eraseAllPasteArcData(at: currentRoot)
        if !StorageLocationEngine.refersToSameDirectory(currentRoot, defaultRoot) {
            _ = try? StorageLocationEngine.eraseAllPasteArcData(at: defaultRoot)
        }

        // 4. Reset PasteArc preferences and unregister Launch at Login when preparing for uninstall
        if quitAfterReset {
            try? await SMAppService.mainApp.unregister()
        }
        SettingsStore.resetAllPreferences()
        UserDefaults.standard.synchronize()

        // 5. Quit cleanly for uninstall or relaunch into a brand-new empty workspace
        if quitAfterReset {
            NSApp.terminate(nil)
        } else {
            relaunchApplication()
        }
    }

    /// Cleanly relaunches PasteArc using `NSWorkspace` (Hardened Runtime safe) and terminates the current instance.
    public func relaunchApplication() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }

    public func computeActualStorageDirectoryBytes() async -> Int64 {
        let dir = storageDirectoryURL
        return await Task.detached(priority: .utility) {
            Self.directoryByteSize(at: dir)
        }.value
    }

    private nonisolated static func directoryByteSize(at dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    private func restoreWatchedScreenshotsFolderIfBookmarked() {
        guard let data = SettingsStore.data(for: .watchedScreenshotsBookmark) else {
            if watchedScreenshotsPath != nil {
                watchedScreenshotsPath = nil
            }
            return
        }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            SettingsStore.set(nil as Data?, for: .watchedScreenshotsBookmark)
            watchedScreenshotsPath = nil
            return
        }
        guard url.startAccessingSecurityScopedResource() else {
            SettingsStore.set(nil as Data?, for: .watchedScreenshotsBookmark)
            watchedScreenshotsPath = nil
            return
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            url.stopAccessingSecurityScopedResource()
            SettingsStore.set(nil as Data?, for: .watchedScreenshotsBookmark)
            watchedScreenshotsPath = nil
            return
        }
        if isStale,
           let refreshed = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            SettingsStore.set(refreshed, for: .watchedScreenshotsBookmark)
        }
        activeSecurityScopedURL = url
        watchedScreenshotsPath = url.path
        screenshotMonitor.startWatching(directory: url) { [weak self] screenshotItem in
            Task { @MainActor [weak self] in
                await self?.handleCaptured(screenshotItem)
            }
        }
    }

    public func resetShortcutsToDefaults() {
        shortcutConfig = ShortcutConfiguration()
    }

    static func defaultStorageURLs() -> (databaseURL: URL, blobsDirectory: URL) {
        let paths = StorageLocationResolver.activePaths()
        return (databaseURL: paths.databaseURL, blobsDirectory: paths.blobsDirectory)
    }
}
