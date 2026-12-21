import AppKit
import Foundation
import AppCore
import CoreModels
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
        }
        Task {
            await performMaintenance()
            await reloadItems()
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

    /// Gently trims decoded image, palette, Color DNA, projection, and hidden Retina panel backing buffers after 45s idle.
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
        Self.defaultStorageURLs().databaseURL.deletingLastPathComponent()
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
        guard let data = SettingsStore.data(for: .watchedScreenshotsBookmark) else { return }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return
        }
        if url.startAccessingSecurityScopedResource() {
            activeSecurityScopedURL = url
            watchedScreenshotsPath = url.path
            screenshotMonitor.startWatching(directory: url) { [weak self] screenshotItem in
                Task { @MainActor [weak self] in
                    await self?.handleCaptured(screenshotItem)
                }
            }
        }
    }

    public func resetShortcutsToDefaults() {
        shortcutConfig = ShortcutConfiguration()
    }

    static func defaultStorageURLs() -> (databaseURL: URL, blobsDirectory: URL) {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let base = appSupport.appendingPathComponent("PasteArc", isDirectory: true)
        return (
            databaseURL: base.appendingPathComponent("pastearc.sqlite", isDirectory: false),
            blobsDirectory: base.appendingPathComponent("blobs", isDirectory: true)
        )
    }
}
