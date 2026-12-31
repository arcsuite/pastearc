import AppKit
import CryptoKit
import Foundation
import UniformTypeIdentifiers
import AppCore
import CoreModels
import PasteDispatch
import StorageEngine
import PlatformServices

/// SRP Module: Smart Timed Pause/Resume, Pinboard Management, Trash, & Multi-Item Undo Delete Stack.
extension AppCoordinator {

    // MARK: - Smart Timed Pause & Resume

    public func toggleCapturePauseQuick() {
        if isCapturePaused {
            resumeCapture()
        } else {
            pauseCapture(for: nil)
        }
    }

    public func pauseCapture(for duration: TimeInterval?) {
        pauseAutoResumeTask?.cancel()
        pauseAutoResumeTask = nil
        if let obs = pauseAppSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            pauseAppSwitchObserver = nil
        }
        isCapturePaused = true

        if let duration, duration > 0 {
            let resumeDate = Date().addingTimeInterval(duration)
            pauseUntilDate = resumeDate
            let mins = max(1, Int(round(duration / 60.0)))
            let label: String
            if mins >= 60 {
                let hours = mins / 60
                let remMins = mins % 60
                if remMins == 0 {
                    label = hours == 1 ? "Capture Paused for 1 Hour" : "Capture Paused for \(hours) Hours"
                } else {
                    label = "Capture Paused for \(hours)h \(remMins)m"
                }
            } else {
                label = "Capture Paused for \(mins)m"
            }
            showTransientFeedback(label)

            pauseAutoResumeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                self?.resumeCapture(showToast: true)
            }
        } else {
            pauseUntilDate = nil
            showTransientFeedback("Capture Paused Until Resumed")
        }
    }

    /// Pauses clipboard capture until the user switches away from the currently active external app.
    public func pauseCaptureUntilAppSwitch() {
        pauseAutoResumeTask?.cancel()
        pauseAutoResumeTask = nil
        if let obs = pauseAppSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            pauseAppSwitchObserver = nil
        }
        isCapturePaused = true
        pauseUntilDate = nil

        let selfBundleID = Bundle.main.bundleIdentifier
        let pausedApp = TargetAppTracker.shared.resolvedTargetApp() ?? NSWorkspace.shared.frontmostApplication
        let pausedBundleID = (pausedApp?.bundleIdentifier != selfBundleID) ? pausedApp?.bundleIdentifier : nil
        let pausedAppName = (pausedApp?.bundleIdentifier != selfBundleID) ? pausedApp?.localizedName : nil

        if let name = pausedAppName, !name.isEmpty {
            showTransientFeedback("Capture Paused While in \(name)")
        } else {
            showTransientFeedback("Capture Paused Until App Switch")
        }

        pauseAppSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let activatedID = activated.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self, self.isCapturePaused else { return }
                guard activatedID != selfBundleID else { return }
                if let pausedBundleID, activatedID == pausedBundleID { return }
                self.resumeCapture(showToast: true)
            }
        }
    }

    public func resumeCapture(showToast: Bool = true) {
        pauseAutoResumeTask?.cancel()
        pauseAutoResumeTask = nil
        if let obs = pauseAppSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            pauseAppSwitchObserver = nil
        }
        pauseUntilDate = nil
        isCapturePaused = false
        if showToast {
            showTransientFeedback("Clipboard Capture Resumed")
        }
    }

    // MARK: - Pinboards, Reorder, JSON Share & Drag-to-Pinboard

    public func togglePin(_ item: ClipItem) {
        HapticDetentEngine.scrubTick()
        FeedbackSoundPlayer.playPinCue(enabled: soundFeedbackEnabled)
        triggerGentlemanShimmer(for: item.id)
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx].isPinned.toggle()
        }
        if let idx = recentUnfilteredItems.firstIndex(where: { $0.id == item.id }) {
            recentUnfilteredItems[idx].isPinned.toggle()
        }
        let clipStore = store
        let id = item.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performStorageMutation("toggle pin") {
                try await clipStore.togglePin(id: id)
            }
            await self.reloadItems()
        }
    }

    public func createPinboard(
        name: String,
        accentToken: String = "arcBlue",
        symbolName: String = "bookmark.fill"
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let board = Pinboard(
            name: trimmed,
            accentToken: accentToken,
            symbolName: symbolName,
            sortOrder: pinboards.count
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("create pinboard") {
                try await self.store.savePinboard(board)
            }
            await self.reloadItems()
            if ok {
                self.showTransientFeedback("Created Pinboard \"\(trimmed)\"")
            }
        }
    }

    public func updatePinboard(
        _ board: Pinboard,
        name: String,
        accentToken: String,
        symbolName: String
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let updated = Pinboard(
            id: board.id,
            name: trimmed,
            accentToken: accentToken,
            symbolName: symbolName,
            sortOrder: board.sortOrder,
            createdAt: board.createdAt
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("update pinboard") {
                try await self.store.savePinboard(updated)
            }
            await self.reloadItems()
            if ok {
                self.showTransientFeedback("Updated Pinboard \"\(trimmed)\"")
            }
        }
    }

    public func movePinboard(_ board: Pinboard, direction: Int) {
        guard let idx = pinboards.firstIndex(where: { $0.id == board.id }) else { return }
        let target = idx + direction
        guard target >= 0 && target < pinboards.count else { return }
        var reordered = pinboards
        let moved = reordered.remove(at: idx)
        reordered.insert(moved, at: target)
        persistPinboardOrder(reordered)
    }

    public func reorderPinboard(draggedID: UUID, before targetID: UUID) {
        guard draggedID != targetID,
              let fromIdx = pinboards.firstIndex(where: { $0.id == draggedID }),
              let toIdx = pinboards.firstIndex(where: { $0.id == targetID }) else { return }
        var reordered = pinboards
        let moved = reordered.remove(at: fromIdx)
        reordered.insert(moved, at: toIdx)
        persistPinboardOrder(reordered)
    }

    private func persistPinboardOrder(_ reordered: [Pinboard]) {
        let updatedBoards = reordered.enumerated().map { newOrder, pb in
            Pinboard(
                id: pb.id,
                name: pb.name,
                accentToken: pb.accentToken,
                symbolName: pb.symbolName,
                sortOrder: newOrder,
                createdAt: pb.createdAt
            )
        }
        self.pinboards = updatedBoards
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performStorageMutation("save pinboard order") {
                for pb in updatedBoards {
                    try await self.store.savePinboard(pb)
                }
            }
        }
    }

    public func exportPinboardJSON(_ board: Pinboard) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(board.name)-pinboard.json"
        guard ModalPresentationHelper.runSavePanel(panel) == .OK, let dest = panel.url else { return }
        Task {
            let clips = ((try? await store.fetch(matching: ClipQuery(pinboardID: board.id, limit: 2000))) ?? [])
                .filter { $0.sensitivity != .sensitiveSecret }
            var blobs: [String: Data] = [:]
            if let blobStore {
                let uniqueRefs = Set(clips.compactMap(\.blobReference))
                for ref in uniqueRefs {
                    if let data = try? await blobStore.load(reference: ref) {
                        blobs[ref] = data
                    }
                }
            }
            let payload = BackupArchivePayload(schemaVersion: 2, pinboards: [board], clips: clips, blobs: blobs)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                let data = try encoder.encode(payload)
                try data.write(to: dest, options: [.atomic])
                showTransientFeedback("Exported \"\(board.name)\" (\(clips.count) clips)")
            } catch {
                await LocalDiagnosticLogger.shared.log("Storage", "Failed to export pinboard JSON: \(error.localizedDescription)")
                showTransientFeedback("Failed to export \"\(board.name)\": \(error.localizedDescription)")
            }
        }
    }

    public func importPinboardJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard ModalPresentationHelper.runOpenPanel(panel) == .OK, let src = panel.url else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let data = try? Data(contentsOf: src),
                  let payload = try? JSONDecoder().decode(BackupArchivePayload.self, from: data) else {
                self.showTransientFeedback("Invalid Pinboard JSON file")
                return
            }
            guard payload.schemaVersion >= 1 && payload.schemaVersion <= 2 else {
                self.showTransientFeedback("Unsupported Pinboard JSON version (\(payload.schemaVersion))")
                return
            }
            // Validate all blob references and SHA-256 hashes before mutating storage
            for (ref, blobData) in payload.blobs {
                guard ContentAddressedBlobStore.isValidReference(ref) else {
                    self.showTransientFeedback("Rejected Pinboard JSON: invalid attachment reference")
                    return
                }
                let actualHash = SHA256.hash(data: blobData).map { String(format: "%02x", $0) }.joined()
                guard actualHash == ref else {
                    self.showTransientFeedback("Rejected Pinboard JSON: attachment failed integrity check")
                    return
                }
            }
            var validatedClips: [ClipItem] = []
            validatedClips.reserveCapacity(payload.clips.count)
            for clip in payload.clips where clip.sensitivity != .sensitiveSecret {
                if let ref = clip.blobReference, !ContentAddressedBlobStore.isValidReference(ref) {
                    self.showTransientFeedback("Rejected Pinboard JSON: invalid clip attachment reference")
                    return
                }
                validatedClips.append(clip)
            }
            var importedCount = 0
            let ok = await self.performStorageMutation("import pinboard JSON") {
                if let blobStore = self.blobStore, !payload.blobs.isEmpty {
                    for (ref, blobData) in payload.blobs {
                        let storedRef = try await blobStore.store(blobData)
                        guard storedRef == ref else {
                            throw BackupImportError.blobIntegrityMismatch(expected: ref, actual: storedRef)
                        }
                    }
                }
                importedCount = try await self.store.importBackup(pinboards: payload.pinboards, clips: validatedClips)
            }
            await self.reloadItems()
            if ok {
                self.showTransientFeedback("Imported \(importedCount) \(importedCount == 1 ? "clip" : "clips")")
            }
        }
    }

    /// Runs a modal confirmation alert safely while preserving the floating panel's pinned state.
    func confirmDestructiveAlert(title: String, message: String, confirmTitle: String) -> Bool {
        let wasPinned = isWindowPinned
        isWindowPinned = true
        defer { isWindowPinned = wasPinned }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        let confirmButton = alert.addButton(withTitle: confirmTitle)
        confirmButton.hasDestructiveAction = true
        let cancelButton = alert.addButton(withTitle: "Cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        return ModalPresentationHelper.runAlert(alert) == .alertFirstButtonReturn
    }

    /// Confirms permanent deletion when in Trash; soft-deletes immediately (with ⌘Z Undo) outside Trash.
    public func confirmAndDelete(_ item: ClipItem) {
        if showRecentlyDeleted && item.sensitivity != .sensitiveSecret {
            let preview = item.title?.isEmpty == false ? item.title! : String(item.plainTextPreview.prefix(60))
            let ok = confirmDestructiveAlert(
                title: "Delete Clip Permanently?",
                message: "\"\(preview)\" will be permanently removed from Trash and cannot be undone.",
                confirmTitle: "Delete Permanently"
            )
            guard ok else { return }
        }
        delete(item)
    }

    /// Confirms permanent batch deletion when in Trash; soft-deletes immediately (with ⌘Z Undo) outside Trash.
    public func confirmAndDeleteItems(_ clips: [ClipItem]) {
        guard !clips.isEmpty else { return }
        if clips.count == 1, let single = clips.first {
            confirmAndDelete(single)
            return
        }
        if showRecentlyDeleted {
            let ok = confirmDestructiveAlert(
                title: "Delete \(clips.count) Clips Permanently?",
                message: "These \(clips.count) clips will be permanently removed from Trash and cannot be undone.",
                confirmTitle: "Delete Permanently"
            )
            guard ok else { return }
        }
        deleteItems(clips)
    }

    /// Confirms Pinboard deletion (showing affected clip count) and preserves a 1-step Undo snapshot.
    public func confirmAndDeletePinboard(_ board: Pinboard) {
        let affectedCount = clipCount(for: board.id)
        let message = affectedCount > 0
            ? "Pinboard \"\(board.name)\" contains \(affectedCount) \(affectedCount == 1 ? "clip" : "clips"). Your clips will remain safe in All Clips, and you can press ⌘Z to undo."
            : "Delete empty Pinboard \"\(board.name)\"? You can press ⌘Z to undo."
        guard confirmDestructiveAlert(
            title: "Delete Pinboard \"\(board.name)\"?",
            message: message,
            confirmTitle: "Delete Pinboard"
        ) else { return }
        deletePinboard(board)
    }

    public func deletePinboard(_ board: Pinboard) {
        HapticDetentEngine.deleteSnap()
        RevolverSoundEngine.shared.playSnapDissolve()
        pinboards.removeAll { $0.id == board.id }
        if selectedPinboardID == board.id {
            updateFilter(reload: .none) { $0.selectedPinboardID = nil }
        }
        let clipStore = store
        let boardID = board.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            let assigned = (try? await clipStore.fetch(matching: ClipQuery(pinboardID: boardID, limit: 5000))) ?? []
            self.lastDeletedPinboard = LastDeletedPinboardSnapshot(
                board: board,
                assignedClipIDs: assigned.map(\.id)
            )
            self.showTransientFeedback("Deleted Pinboard \"\(board.name)\"", keepUndo: true)
            _ = await self.performStorageMutation("delete pinboard") {
                try await clipStore.deletePinboard(id: boardID)
            }
            await self.reloadItems()
        }
    }

    public func undoLastPinboardDelete() {
        guard let snapshot = lastDeletedPinboard else { return }
        lastDeletedPinboard = nil
        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()
        let clipStore = store
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("restore pinboard") {
                try await clipStore.savePinboard(snapshot.board)
                for clipID in snapshot.assignedClipIDs {
                    try await clipStore.assignPinboard(clipID: clipID, pinboardID: snapshot.board.id)
                }
            }
            await self.reloadItems()
            if ok {
                self.showTransientFeedback("Restored Pinboard \"\(snapshot.board.name)\"")
            }
        }
    }

    /// Unified ⌘Z handler: restores whichever deletion (Pinboard or clips) happened most recently.
    public func undoLastAction() {
        switch UndoArbitratorCore.chooseTarget(
            lastPinboardDeletedAt: lastDeletedPinboard?.deletedAt,
            lastClipBatchDeletedAt: deletedClipUndoStack.last?.createdAt
        ) {
        case .pinboard:
            undoLastPinboardDelete()
        case .clips:
            undoLastDelete()
        case .none:
            break
        }
    }

    /// Manually converts a normal clip into a RAM-only Ephemeral Secret (removed from SQLite & disk blobs, auto-expires).
    public func markClipAsSecret(_ item: ClipItem) {
        guard item.sensitivity != .sensitiveSecret else {
            showTransientFeedback("Clip is already a RAM-only Secret")
            return
        }
        HapticDetentEngine.stampConfirm()
        let ttlSeconds = secretAutoExpireSeconds > 0 ? max(15, Int(secretAutoExpireSeconds.rounded())) : 0
        let expiry: Date? = ttlSeconds > 0 ? Date().addingTimeInterval(TimeInterval(ttlSeconds)) : nil
        let secretCopy = ClipItem(
            id: UUID(),
            contentHash: item.contentHash,
            kind: item.kind,
            title: item.title,
            plainTextPreview: item.plainTextPreview,
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            createdAt: item.createdAt,
            lastUsedAt: Date(),
            isPinned: false,
            pinboardID: nil,
            sensitivity: .sensitiveSecret,
            expiresAt: expiry,
            blobReference: nil,
            payloadUTI: item.payloadUTI,
            payloadByteSize: item.plainTextPreview.utf8.count
        )
        ephemeralSecrets.insert(secretCopy, at: 0)
        items.removeAll { $0.id == item.id }
        recentUnfilteredItems.removeAll { $0.id == item.id }
        pasteQueue.removeClip(id: item.id, purgeHistory: true, purgePresets: true)
        clearDeletedReferences(for: [item.id])
        if ttlSeconds > 0 {
            showTransientFeedback("Moved to RAM-Only Secret Vault (auto-expires in \(ttlSeconds)s)")
        } else {
            showTransientFeedback("Moved to RAM-Only Secret Vault (clears on sleep or quit)")
        }

        let clipStore = store
        let oldID = item.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performStorageMutation("move clip to secret vault") {
                try await clipStore.delete(id: oldID)
            }
            await self.sweepOrphanBlobs()
            await self.reloadItems()
        }
    }

    /// Moves `.file` clips whose referenced paths no longer exist on disk into Trash (undoable via ⌘Z).
    @discardableResult
    public func pruneMissingFileLinksAndWait() async -> Int {
        let allFiles = (try? await store.fetch(matching: ClipQuery(kindFilter: .file, limit: 5000))) ?? []
        let fm = FileManager.default
        let missingClips = allFiles.filter { clip in
            let urls = clip.fileURLStrings.compactMap { URL(string: $0) }
            guard !urls.isEmpty else { return false }
            return urls.allSatisfy { !fm.fileExists(atPath: $0.path) }
        }
        guard !missingClips.isEmpty else {
            showTransientFeedback("All file clips point to valid files on disk")
            return 0
        }
        let missingIDs = Set(missingClips.map(\.id))
        let clipStore = store
        let ok = await performStorageMutation("prune missing file links") {
            for clip in missingClips {
                try await clipStore.softDelete(id: clip.id)
            }
        }
        guard ok else { return 0 }
        items.removeAll { missingIDs.contains($0.id) }
        recentUnfilteredItems.removeAll { missingIDs.contains($0.id) }
        pushUndoDeleteBatch(missingClips)
        clearDeletedReferences(for: missingIDs)
        await reloadItems()
        showTransientFeedback("Moved \(missingClips.count) broken file \(missingClips.count == 1 ? "link" : "links") to Trash", keepUndo: true)
        return missingClips.count
    }

    public func clipCount(for pinboardID: UUID) -> Int {
        pinboardClipCounts[pinboardID] ?? 0
    }

    public func assign(_ item: ClipItem, to pinboardID: UUID?) {
        let clipStore = store
        let clipID = item.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performStorageMutation("assign pinboard") {
                try await clipStore.assignPinboard(clipID: clipID, pinboardID: pinboardID)
            }
            await self.reloadItems()
        }
    }

    /// Handles dropping a clip onto a Pinboard tab:
    /// - From `All` (`pinboardID == nil`): assigns the clip to `board` (keeps it in `All` too).
    /// - From Pinboard A → Pinboard B: moves it cleanly to `board` by default, or duplicates it if `⌥ Option` is held.
    /// - From `Trash`: restores the clip and assigns it to `board`.
    public func dropItemOntoPinboard(
        _ item: ClipItem,
        board: Pinboard,
        duplicateIfAlreadyAssigned: Bool = false
    ) {
        HapticDetentEngine.stampConfirm()
        FeedbackSoundPlayer.playPinCue(enabled: soundFeedbackEnabled)
        let wasInTrash = showRecentlyDeleted
        if !wasInTrash && item.pinboardID == board.id {
            triggerGentlemanShimmer(for: item.id)
            showTransientFeedback("Already in \"\(board.name)\"")
            return
        }
        let clipStore = store
        let itemID = item.id
        let boardID = board.id
        let boardName = board.name
        Task { @MainActor [weak self] in
            guard let self else { return }
            if wasInTrash {
                let ok = await self.performStorageMutation("restore and assign clip to pinboard") {
                    try await clipStore.restore(id: itemID)
                    try await clipStore.assignPinboard(clipID: itemID, pinboardID: boardID)
                }
                self.triggerGentlemanShimmer(for: itemID)
                await self.reloadItems()
                if ok { self.showTransientFeedback("Restored to \"\(boardName)\"") }
                return
            }
            if item.pinboardID == nil {
                let ok = await self.performStorageMutation("assign clip to pinboard") {
                    try await clipStore.assignPinboard(clipID: itemID, pinboardID: boardID)
                }
                self.triggerGentlemanShimmer(for: itemID)
                await self.reloadItems()
                if ok { self.showTransientFeedback("Added to \"\(boardName)\"") }
            } else if !duplicateIfAlreadyAssigned {
                let ok = await self.performStorageMutation("move clip to pinboard") {
                    try await clipStore.assignPinboard(clipID: itemID, pinboardID: boardID)
                }
                self.triggerGentlemanShimmer(for: itemID)
                await self.reloadItems()
                if ok { self.showTransientFeedback("Moved to \"\(boardName)\"") }
            } else {
                let copied = ClipItem(
                    contentHash: "\(item.contentHash)-pb-\(boardID.uuidString.prefix(8))-\(UUID().uuidString.prefix(4))",
                    kind: item.kind,
                    title: item.title,
                    plainTextPreview: item.plainTextPreview,
                    sourceBundleID: item.sourceBundleID,
                    sourceAppName: item.sourceAppName,
                    isPinned: item.isPinned,
                    pinboardID: boardID,
                    sensitivity: item.sensitivity,
                    blobReference: item.blobReference,
                    payloadUTI: item.payloadUTI,
                    payloadByteSize: item.payloadByteSize,
                    fileURLStrings: item.fileURLStrings,
                    ocrText: item.ocrText
                )
                let ok = await self.performStorageMutation("duplicate clip to pinboard") {
                    try await clipStore.save(copied)
                }
                self.triggerGentlemanShimmer(for: copied.id)
                await self.reloadItems()
                if ok { self.showTransientFeedback("Copied to \"\(boardName)\"") }
            }
        }
    }

    public func dropItemOntoAllTab(_ item: ClipItem) {
        HapticDetentEngine.stampConfirm()
        FeedbackSoundPlayer.playPinCue(enabled: soundFeedbackEnabled)
        if showRecentlyDeleted {
            restore(item)
            showTransientFeedback("Restored Clip to All")
            return
        }
        guard item.pinboardID != nil else {
            triggerGentlemanShimmer(for: item.id)
            showTransientFeedback("Already in All Clips")
            return
        }
        let clipStore = store
        let itemID = item.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("remove clip from pinboard") {
                try await clipStore.assignPinboard(clipID: itemID, pinboardID: nil)
            }
            self.triggerGentlemanShimmer(for: itemID)
            await self.reloadItems()
            if ok { self.showTransientFeedback("Removed from Pinboard (kept in All)") }
        }
    }

    /// Batch drop onto a Pinboard tab (supports 1 or many multi-selected clips).
    public func dropItemsOntoPinboard(
        _ clips: [ClipItem],
        board: Pinboard,
        duplicateIfAlreadyAssigned: Bool = false
    ) {
        guard !clips.isEmpty else { return }
        if clips.count == 1, let single = clips.first {
            dropItemOntoPinboard(single, board: board, duplicateIfAlreadyAssigned: duplicateIfAlreadyAssigned)
            return
        }
        let eligible = clips.filter { $0.sensitivity != .sensitiveSecret }
        guard !eligible.isEmpty else {
            showTransientFeedback("Secrets stay in RAM and can't be saved to Pinboards")
            return
        }
        HapticDetentEngine.stampConfirm()
        FeedbackSoundPlayer.playPinCue(enabled: soundFeedbackEnabled)
        let wasInTrash = showRecentlyDeleted
        clearMultiSelection()
        let clipStore = store
        let boardID = board.id
        var movedCount = 0
        var copiedCount = 0
        var restoreAndAssignIDs: [UUID] = []
        var assignOnlyIDs: [UUID] = []
        var copiesToSave: [ClipItem] = []
        for item in eligible {
            if wasInTrash {
                restoreAndAssignIDs.append(item.id)
                movedCount += 1
            } else if item.pinboardID == boardID {
                continue
            } else if item.pinboardID == nil || !duplicateIfAlreadyAssigned {
                assignOnlyIDs.append(item.id)
                movedCount += 1
            } else {
                let copied = ClipItem(
                    contentHash: "\(item.contentHash)-pb-\(boardID.uuidString.prefix(8))-\(UUID().uuidString.prefix(4))",
                    kind: item.kind,
                    title: item.title,
                    plainTextPreview: item.plainTextPreview,
                    sourceBundleID: item.sourceBundleID,
                    sourceAppName: item.sourceAppName,
                    isPinned: item.isPinned,
                    pinboardID: boardID,
                    sensitivity: item.sensitivity,
                    blobReference: item.blobReference,
                    payloadUTI: item.payloadUTI,
                    payloadByteSize: item.payloadByteSize,
                    fileURLStrings: item.fileURLStrings,
                    ocrText: item.ocrText
                )
                copiesToSave.append(copied)
                copiedCount += 1
            }
        }
        let restoreBatch = restoreAndAssignIDs
        let assignBatch = assignOnlyIDs
        let copyBatch = copiesToSave
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("batch assign clips to pinboard") {
                for id in restoreBatch {
                    try await clipStore.restore(id: id)
                    try await clipStore.assignPinboard(clipID: id, pinboardID: boardID)
                }
                for id in assignBatch {
                    try await clipStore.assignPinboard(clipID: id, pinboardID: boardID)
                }
                for copied in copyBatch {
                    try await clipStore.save(copied)
                }
            }
            await self.reloadItems()
            guard ok else { return }
            if wasInTrash {
                showTransientFeedback("Restored \(movedCount) clips to \"\(board.name)\"")
            } else if copiedCount > 0 && movedCount == 0 {
                showTransientFeedback("Copied \(copiedCount) clips to \"\(board.name)\"")
            } else if movedCount + copiedCount == 0 {
                showTransientFeedback("Already in \"\(board.name)\"")
            } else {
                showTransientFeedback("Added \(movedCount + copiedCount) clips to \"\(board.name)\"")
            }
        }
    }

    /// Batch drop onto the `All` tab (restores from Trash or removes Pinboard assignment).
    public func dropItemsOntoAllTab(_ clips: [ClipItem]) {
        guard !clips.isEmpty else { return }
        if clips.count == 1, let single = clips.first {
            dropItemOntoAllTab(single)
            return
        }
        HapticDetentEngine.stampConfirm()
        FeedbackSoundPlayer.playPinCue(enabled: soundFeedbackEnabled)
        let wasInTrash = showRecentlyDeleted
        clearMultiSelection()
        let clipStore = store
        let restoreIDs = wasInTrash ? clips.map(\.id) : []
        let unassignIDs = wasInTrash ? [] : clips.filter { $0.pinboardID != nil }.map(\.id)
        let affected = restoreIDs.count + unassignIDs.count
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("batch move clips to All") {
                for id in restoreIDs { try await clipStore.restore(id: id) }
                for id in unassignIDs { try await clipStore.assignPinboard(clipID: id, pinboardID: nil) }
            }
            await self.reloadItems()
            guard ok else { return }
            if wasInTrash {
                showTransientFeedback("Restored \(affected) clips to All")
            } else if affected == 0 {
                showTransientFeedback("Already in All Clips")
            } else {
                showTransientFeedback("Removed \(affected) clips from Pinboard")
            }
        }
    }

    /// Batch drop onto the `Pinned` tab — restores from Trash first if dragged out of Trash.
    public func pinDraggedItems(_ clips: [ClipItem]) {
        guard !clips.isEmpty else { return }
        let eligible = clips.filter { $0.sensitivity != .sensitiveSecret }
        guard !eligible.isEmpty else {
            showTransientFeedback("Secrets stay in RAM and can't be pinned")
            return
        }
        HapticDetentEngine.stampConfirm()
        FeedbackSoundPlayer.playPinCue(enabled: soundFeedbackEnabled)
        let wasInTrash = showRecentlyDeleted
        if eligible.count > 1 { clearMultiSelection() }
        let clipStore = store
        let restoreIDs = wasInTrash ? eligible.map(\.id) : []
        let togglePinIDs = eligible.filter { !$0.isPinned }.map(\.id)
        let pinnedCount = togglePinIDs.count + (wasInTrash ? eligible.filter(\.isPinned).count : 0)
        let firstID = eligible.first?.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("batch pin clips") {
                for id in restoreIDs { try await clipStore.restore(id: id) }
                for id in togglePinIDs { try await clipStore.togglePin(id: id) }
            }
            if let firstID { self.triggerGentlemanShimmer(for: firstID) }
            await self.reloadItems()
            guard ok else { return }
            if wasInTrash {
                showTransientFeedback(eligible.count == 1 ? "Restored & Pinned Clip" : "Restored & Pinned \(eligible.count) clips")
            } else if pinnedCount == 0 {
                showTransientFeedback("Already Pinned")
            } else {
                showTransientFeedback(pinnedCount == 1 ? "Pinned Clip" : "Pinned \(pinnedCount) clips")
            }
        }
    }

    /// Batch soft/permanent delete (Mutation-First: Frame-0 state commit + serialized SQLite persistence).
    public func deleteItems(_ clips: [ClipItem]) {
        guard !clips.isEmpty else { return }
        if clips.count == 1, let single = clips.first {
            delete(single)
            return
        }
        let wasTrash = showRecentlyDeleted
        let ordered = clips.map(\.id)
        let ids = Set(ordered)
        let secretIDs = Set(clips.filter { $0.sensitivity == .sensitiveSecret }.map(\.id))
        let persistentClips = clips.filter { !secretIDs.contains($0.id) }
        let persistentIDs = persistentClips.map(\.id)

        clearMultiSelection()
        HapticDetentEngine.deleteSnap()
        RevolverSoundEngine.shared.playSnapDissolve()
        let shouldAnimateDissolve = isMainPanelVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if shouldAnimateDissolve {
            feedbackStore.markDissolving(ids: ids)
        }

        // Commit non-visible surfaces & undo/trash immediately
        if !secretIDs.isEmpty {
            ephemeralSecrets.removeAll { secretIDs.contains($0.id) }
        }
        if wasTrash {
            if !shouldAnimateDissolve {
                trashItems.removeAll { ids.contains($0.id) }
            }
            scrubFromUndoStack(ids: ids)
            showTransientFeedback("Permanently deleted \(ordered.count) clips")
        } else {
            if !shouldAnimateDissolve {
                items.removeAll { ids.contains($0.id) }
            }
            recentUnfilteredItems.removeAll { ids.contains($0.id) }
            if !persistentClips.isEmpty {
                let existingTrashIDs = Set(trashItems.map(\.id))
                let toPrepend = persistentClips.filter { !existingTrashIDs.contains($0.id) }
                trashItems.insert(contentsOf: toPrepend, at: 0)
                pushUndoDeleteBatch(persistentClips)
                showTransientFeedback("Moved \(persistentClips.count) clips to Trash", keepUndo: true)
            } else {
                showTransientFeedback("Vaporized \(secretIDs.count) Secret(s) from RAM")
            }
        }
        for id in ids {
            let isSecret = secretIDs.contains(id)
            pasteQueue.removeClip(id: id, purgeHistory: wasTrash || isSecret, purgePresets: isSecret)
        }
        clearDeletedReferences(for: ids)
        if !shouldAnimateDissolve {
            reconcileSelectionAfterListChange(preferringID: selectedClipID)
        }
        onSequenceStateChanged?()

        let clipStore = store
        Task { @MainActor [weak self] in
            guard let self else { return }
            let storageTask = Task {
                _ = await self.performStorageMutation(wasTrash ? "permanently delete clips" : "soft delete clips") {
                    if wasTrash {
                        for id in persistentIDs { try await clipStore.delete(id: id) }
                    } else {
                        for id in persistentIDs { try await clipStore.softDelete(id: id) }
                    }
                }
                if wasTrash {
                    await self.sweepOrphanBlobs()
                }
            }
            if shouldAnimateDissolve {
                try? await Task.sleep(for: .milliseconds(360))
                let stillDissolving = ids.intersection(self.feedbackStore.dissolvingClipIDs)
                if !stillDissolving.isEmpty {
                    if wasTrash {
                        self.trashItems.removeAll { stillDissolving.contains($0.id) }
                    } else {
                        self.items.removeAll { stillDissolving.contains($0.id) }
                    }
                    self.feedbackStore.clearDissolving(ids: stillDissolving)
                    self.reconcileSelectionAfterListChange(preferringID: self.selectedClipID)
                }
            }
            await storageTask.value
            await self.reloadItems()
        }
    }

    public func createQuickPinboardAndAssign(_ item: ClipItem) {
        if let existing = pinboards.first(where: { $0.name.localizedCaseInsensitiveCompare("Favorites") == .orderedSame }) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ok = await self.performStorageMutation("assign clip to Favorites") {
                    try await self.store.assignPinboard(clipID: item.id, pinboardID: existing.id)
                }
                await self.reloadItems()
                if ok {
                    self.showTransientFeedback("Assigned Clip to \"\(existing.name)\"")
                }
            }
            return
        }
        let board = Pinboard(
            name: "Favorites",
            accentToken: "arcBlue",
            symbolName: "star.fill",
            sortOrder: pinboards.count
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("create Favorites pinboard and assign clip") {
                try await self.store.savePinboard(board)
                try await self.store.assignPinboard(clipID: item.id, pinboardID: board.id)
            }
            await self.reloadItems()
            if ok {
                self.showTransientFeedback("Created \"Favorites\" & Assigned Clip")
            }
        }
    }

    // MARK: - Trash, Delete & Multi-Item Undo Stack (Mutation-First)

    /// Exact count of persistent active clips eligible for Clear Unpinned History
    /// (unpinned AND not assigned to any Pinboard — matches `softDeleteAllUnpinned()` 1:1).
    public var clearableUnpinnedCount: Int {
        storageSummary.clearableUnpinnedClips
    }

    /// Total items that Clear Unpinned History will clear (clearable SQLite clips + RAM-only secrets).
    public var totalClearableHistoryCount: Int {
        storageSummary.clearableUnpinnedClips + ephemeralSecrets.count
    }

    public func clearUnpinnedHistory() {
        Task { @MainActor [weak self] in
            await self?.clearUnpinnedHistoryAndWait()
        }
    }

    public func clearUnpinnedHistoryAndWait() async {
        let clipStore = self.store
        var moved: [ClipItem] = []
        let ok = await self.performStorageMutation("clear unpinned history") {
            moved = try await clipStore.softDeleteAllUnpinned()
        }
        guard ok else {
            await self.reloadItems()
            return
        }

        let secretIDs = Set(self.ephemeralSecrets.map(\.id))
        let secretCount = secretIDs.count
        if secretCount > 0 {
            self.ephemeralSecrets.removeAll()
            self.items.removeAll { secretIDs.contains($0.id) }
            self.recentUnfilteredItems.removeAll { secretIDs.contains($0.id) }
            for id in secretIDs { self.pasteQueue.removeClip(id: id) }
            self.clearDeletedReferences(for: secretIDs)
        }

        guard !moved.isEmpty || secretCount > 0 else {
            self.showTransientFeedback("No unpinned history clips to clear")
            return
        }

        HapticDetentEngine.deleteSnap()
        RevolverSoundEngine.shared.playSnapDissolve()
        if !moved.isEmpty {
            let ordered = moved.map(\.id)
            let ids = Set(ordered)

            self.items.removeAll { ids.contains($0.id) }
            self.recentUnfilteredItems.removeAll { ids.contains($0.id) }
            let existingTrashIDs = Set(self.trashItems.map(\.id))
            self.trashItems.insert(contentsOf: moved.filter { !existingTrashIDs.contains($0.id) }, at: 0)
            self.pushUndoDeleteBatch(moved)
            for id in ordered { self.pasteQueue.removeClip(id: id) }
            self.clearDeletedReferences(for: ids)
        }
        self.reconcileSelectionAfterListChange(preferringID: self.selectedClipID)
        self.onSequenceStateChanged?()
        await self.reloadItems()
        if !moved.isEmpty && secretCount > 0 {
            self.showTransientFeedback("Moved \(moved.count) to Trash & cleared \(secretCount) secret\(secretCount == 1 ? "" : "s")", keepUndo: true)
        } else if !moved.isEmpty {
            self.showTransientFeedback("Moved \(moved.count) unpinned clip\(moved.count == 1 ? "" : "s") to Trash", keepUndo: true)
        } else {
            self.showTransientFeedback("Cleared \(secretCount) ephemeral secret\(secretCount == 1 ? "" : "s") from RAM")
        }
    }

    func pushUndoDeleteBatch(_ clips: [ClipItem]) {
        guard !clips.isEmpty else { return }
        let tx = UndoDeleteTransaction(clipIDs: clips.map(\.id), snapshots: clips)
        deletedClipUndoStack.append(tx)
        if deletedClipUndoStack.count > 30 {
            deletedClipUndoStack.removeFirst(deletedClipUndoStack.count - 30)
        }
    }

    func scrubFromUndoStack(ids: Set<UUID>) {
        deletedClipUndoStack = deletedClipUndoStack.compactMap { tx in
            let remainingSnaps = tx.snapshots.filter { !ids.contains($0.id) }
            guard !remainingSnaps.isEmpty else { return nil }
            return UndoDeleteTransaction(clipIDs: remainingSnaps.map(\.id), snapshots: remainingSnaps, createdAt: tx.createdAt)
        }
    }

    public func delete(_ item: ClipItem) {
        let wasTrash = showRecentlyDeleted
        HapticDetentEngine.deleteSnap()
        RevolverSoundEngine.shared.playSnapDissolve()
        let shouldAnimateDissolve = isMainPanelVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let id = item.id

        if shouldAnimateDissolve {
            feedbackStore.markDissolving(ids: [id])
        }

        // Commit non-visible surfaces & undo/trash immediately
        if item.sensitivity == .sensitiveSecret {
            ephemeralSecrets.removeAll { $0.id == id }
            if !shouldAnimateDissolve { items.removeAll { $0.id == id } }
            recentUnfilteredItems.removeAll { $0.id == id }
            showTransientFeedback("Vaporized Secret from RAM")
        } else if wasTrash {
            if !shouldAnimateDissolve { trashItems.removeAll { $0.id == id } }
            scrubFromUndoStack(ids: [id])
        } else {
            if !shouldAnimateDissolve { items.removeAll { $0.id == id } }
            recentUnfilteredItems.removeAll { $0.id == id }
            if !trashItems.contains(where: { $0.id == id }) {
                trashItems.insert(item, at: 0)
            }
            pushUndoDeleteBatch([item])
            showTransientFeedback("Moved to Trash", keepUndo: true)
        }
        let isSecret = (item.sensitivity == .sensitiveSecret)
        pasteQueue.removeClip(id: id, purgeHistory: wasTrash || isSecret, purgePresets: isSecret)
        clearDeletedReferences(for: [id])
        if !shouldAnimateDissolve {
            reconcileSelectionAfterListChange(preferringID: selectedClipID)
        }
        onSequenceStateChanged?()

        let clipStore = store
        Task { @MainActor [weak self] in
            guard let self else { return }
            let storageTask = Task {
                guard !isSecret else { return }
                _ = await self.performStorageMutation(wasTrash ? "permanently delete clip" : "soft delete clip") {
                    if wasTrash {
                        try await clipStore.delete(id: id)
                    } else {
                        try await clipStore.softDelete(id: id)
                    }
                }
                if wasTrash {
                    await self.sweepOrphanBlobs()
                }
            }
            if shouldAnimateDissolve {
                try? await Task.sleep(for: .milliseconds(360))
                if self.feedbackStore.dissolvingClipIDs.contains(id) {
                    if wasTrash {
                        self.trashItems.removeAll { $0.id == id }
                    } else {
                        self.items.removeAll { $0.id == id }
                    }
                    self.feedbackStore.clearDissolving(ids: [id])
                    self.reconcileSelectionAfterListChange(preferringID: self.selectedClipID)
                }
            }
            await storageTask.value
            await self.reloadItems()
        }
    }

    func clearDeletedReferences(for ids: Set<UUID>) {
        if let inspected = inspectedItem, ids.contains(inspected.id) {
            inspectedItem = nil
            isEditingInsideInspector = false
        }
        if let editing = editingClipID, ids.contains(editing) { editingClipID = nil }
        if let lightbox = lightboxImageItem, ids.contains(lightbox.id) { lightboxImageItem = nil }
        if let template = templateItemToFill, ids.contains(template.id) { templateItemToFill = nil }
        if let speakingID = speechController.speakingClipID, ids.contains(speakingID) {
            speechController.stop()
        }
        NativeQuickLookController.shared.closeIfPreviewing(anyOf: ids)
        for id in ids {
            onDismissAirClipForClipID?(id)
        }
        selectedClipIDs.subtract(ids)
        selectedClipOrder.removeAll { ids.contains($0) }
        if selectedClipIDs.isEmpty { isMultiSelectMode = false }
    }

    public func commitDeleteFromRevolver(_ item: ClipItem) {
        // Frame-0 atomic commit so Main Stage and Sequence reflect Revolver delete immediately
        if item.sensitivity == .sensitiveSecret {
            ephemeralSecrets.removeAll { $0.id == item.id }
        } else {
            if !trashItems.contains(where: { $0.id == item.id }) {
                trashItems.insert(item, at: 0)
            }
            pushUndoDeleteBatch([item])
        }
        items.removeAll { $0.id == item.id }
        recentUnfilteredItems.removeAll { $0.id == item.id }
        pasteQueue.removeClip(id: item.id)
        clearDeletedReferences(for: [item.id])
        reconcileSelectionAfterListChange(preferringID: selectedClipID)
        onSequenceStateChanged?()

        let clipStore = store
        let id = item.id
        let isSecret = (item.sensitivity == .sensitiveSecret)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if !isSecret {
                _ = await self.performStorageMutation("soft delete clip from Revolver") {
                    try await clipStore.softDelete(id: id)
                }
            }
            await self.reloadItems()
        }
    }

    public func commitRestoreFromRevolver(_ item: ClipItem) {
        // Frame-0 atomic restore
        if item.sensitivity != .sensitiveSecret {
            trashItems.removeAll { $0.id == item.id }
            if !recentUnfilteredItems.contains(where: { $0.id == item.id }) {
                recentUnfilteredItems = ([item] + recentUnfilteredItems).sorted { $0.lastUsedAt > $1.lastUsedAt }
            }
            if !showRecentlyDeleted && !items.contains(where: { $0.id == item.id }) {
                items = ([item] + items).sorted { $0.lastUsedAt > $1.lastUsedAt }
            }
            scrubFromUndoStack(ids: [item.id])
        }
        let clipStore = store
        let id = item.id
        let isSecret = (item.sensitivity == .sensitiveSecret)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if !isSecret {
                _ = await self.performStorageMutation("restore clip from Revolver") {
                    try await clipStore.restore(id: id)
                }
            }
            await self.reloadItems()
        }
    }

    public func undoLastDelete() {
        guard let tx = deletedClipUndoStack.popLast(), !tx.clipIDs.isEmpty else { return }
        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()
        let batchSet = Set(tx.clipIDs)

        // Frame-0 atomic restore from transaction snapshots (zero 665ms race window)
        trashItems.removeAll { batchSet.contains($0.id) }
        let existingRecent = Set(recentUnfilteredItems.map(\.id))
        let missingRecent = tx.snapshots.filter { !existingRecent.contains($0.id) }
        if !missingRecent.isEmpty {
            recentUnfilteredItems = (missingRecent + recentUnfilteredItems).sorted { $0.lastUsedAt > $1.lastUsedAt }
        }
        if !showRecentlyDeleted {
            let existingActive = Set(items.map(\.id))
            let missingActive = tx.snapshots.filter { !existingActive.contains($0.id) }
            if !missingActive.isEmpty {
                items = (missingActive + items).sorted { $0.lastUsedAt > $1.lastUsedAt }
            }
        }
        feedbackStore.clearDissolving(ids: batchSet)
        feedbackStore.markReassembling(ids: tx.clipIDs)
        showTransientFeedback(tx.clipIDs.count == 1 ? "Restored Clip" : "Restored \(tx.clipIDs.count) Clips")

        let clipStore = store
        let idsToRestore = tx.clipIDs
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performStorageMutation("undo delete") {
                for id in idsToRestore { try await clipStore.restore(id: id) }
            }
            await self.reloadItems()
        }
    }

    public func restore(_ item: ClipItem) {
        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()
        trashItems.removeAll { $0.id == item.id }
        scrubFromUndoStack(ids: [item.id])
        if !recentUnfilteredItems.contains(where: { $0.id == item.id }) {
            recentUnfilteredItems = ([item] + recentUnfilteredItems).sorted { $0.lastUsedAt > $1.lastUsedAt }
        }
        feedbackStore.clearDissolving(ids: [item.id])
        feedbackStore.markReassembling(ids: [item.id])
        let clipStore = store
        let id = item.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performStorageMutation("restore clip") {
                try await clipStore.restore(id: id)
            }
            await self.reloadItems()
        }
    }

    public func restoreAllTrash() {
        let visibleTrash = trashItems
        let clipStore = store
        Task { @MainActor [weak self] in
            guard let self else { return }
            var restoredCount = 0
            let ok = await self.performStorageMutation("restore all trash") {
                restoredCount = try await clipStore.restoreAllTrash()
            }
            guard ok else {
                await self.reloadItems()
                return
            }
            guard restoredCount > 0 else {
                self.trashItems.removeAll()
                await self.reloadItems()
                return
            }
            HapticDetentEngine.stampConfirm()
            RevolverSoundEngine.shared.playUndoShimmer()
            let visibleIDs = Set(visibleTrash.map(\.id))
            self.trashItems.removeAll()
            self.deletedClipUndoStack.removeAll()
            self.feedbackStore.markReassembling(ids: visibleIDs)
            await self.reloadItems()
            self.showTransientFeedback("Restored \(restoredCount) \(restoredCount == 1 ? "clip" : "clips") from Trash")
        }
    }

    public func emptyTrash() {
        Task { @MainActor [weak self] in
            await self?.emptyTrashAndWait()
        }
    }

    public func emptyTrashAndWait() async {
        let visibleTrashIDs = Set(trashItems.map(\.id))
        let clipStore = store
        var removedIDs: [UUID] = []
        let ok = await self.performStorageMutation("empty trash") {
            removedIDs = try await clipStore.emptyAllTrashReturningIDs()
        }
        guard ok else {
            await self.reloadItems()
            return
        }
        let removedCount = removedIDs.count
        guard removedCount > 0 else {
            self.trashItems.removeAll()
            await self.reloadItems()
            return
        }
        HapticDetentEngine.deleteSnap()
        RevolverSoundEngine.shared.playSnapDissolve()
        let allRemovedIDs = visibleTrashIDs.union(removedIDs)
        self.trashItems.removeAll()
        self.deletedClipUndoStack.removeAll()
        for id in allRemovedIDs {
            self.pasteQueue.removeClip(id: id, purgeHistory: true)
        }
        self.clearDeletedReferences(for: allRemovedIDs)
        self.onSequenceStateChanged?()
        await self.sweepOrphanBlobs()
        await self.reloadItems()
        self.showTransientFeedback("Permanently emptied Trash (\(removedCount) \(removedCount == 1 ? "clip" : "clips"))")
    }
}
