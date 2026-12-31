import AppCore
import CoreModels
import ContentIntelligence
import Foundation
import PlatformServices
import StorageEngine

/// Suite 20: Action Commit, Typed Vision Errors, Durable Blob Persistence & PasteArcApp Wiring Contracts.
/// Directly guards the architectural gaps identified in the real-world UX audit:
/// 1) Generated assets must be durably stored in `blobStore` + `store` (never trapped in `/tmp` or dropped by `com.pastearc.internal`).
/// 2) Vision failures must surface typed `VisionImageError` values instead of silent `nil`.
/// 3) Large offloaded text clips must transform full blob bytes (zero preview truncation).
/// 4) `PasteArcApp` wiring invariants prevent silent `catch`/`else { return }` regressions and duplicate pipelines.
@MainActor
func runActionCommitAndContractSuite(
    tempDir: URL,
    check: @escaping (Bool, String) -> Void
) async throws {
    // MARK: - 20A: Typed Vision Image Error Contracts
    let missingURL = tempDir.appendingPathComponent("does-not-exist.blob")
    let emptyURL = tempDir.appendingPathComponent("empty.blob")
    try Data().write(to: emptyURL)

    let missingBG = VisionImageIntelligence.removeBackgroundResult(from: missingURL)
    check(missingBG == .failure(.imageDataUnavailable), "ActionContract 20A: removeBackgroundResult returns .imageDataUnavailable for missing file")

    let emptyBG = VisionImageIntelligence.removeBackgroundResult(from: emptyURL)
    check(emptyBG == .failure(.imageDataUnavailable), "ActionContract 20A: removeBackgroundResult returns .imageDataUnavailable for empty file")

    let missingQR = VisionImageIntelligence.detectBarcodesResult(in: missingURL)
    check(missingQR == .failure(.imageDataUnavailable), "ActionContract 20A: detectBarcodesResult returns .imageDataUnavailable for missing file")

    let corruptURL = tempDir.appendingPathComponent("corrupt.blob")
    try Data("NOT_A_REAL_IMAGE_BYTES".utf8).write(to: corruptURL)
    let corruptBG = VisionImageIntelligence.removeBackgroundResult(from: corruptURL)
    if case .failure(let err) = corruptBG {
        check(!(err.errorDescription?.isEmpty ?? true), "ActionContract 20A: VisionImageError provides non-empty localized description")
    } else {
        check(false, "ActionContract 20A: corrupt bytes must fail with typed VisionImageError")
    }

    let allErrors: [VisionImageError] = [
        .imageDataUnavailable,
        .noForegroundSubject,
        .noBarcodeDetected,
        .renderFailed,
        .encodeFailed,
        .visionFailure("ANE unavailable")
    ]
    let uniqueDescriptions = Set(allErrors.compactMap(\.errorDescription))
    check(uniqueDescriptions.count == allErrors.count, "ActionContract 20A: all VisionImageError cases have distinct user-facing descriptions")

    // MARK: - 20B: Durable Generated-Image Persistence Contract (blobStore + SQLite)
    let dbURL = tempDir.appendingPathComponent("action-commit.sqlite")
    let blobsDir = tempDir.appendingPathComponent("blobs", isDirectory: true)
    let store = try SQLiteFTS5ClipStore(databaseURL: dbURL)
    let blobStore = try ContentAddressedBlobStore(rootDirectory: blobsDir)

    let fakePNGBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xDE, 0xAD, 0xBE, 0xEF])
    let storedRef = try await blobStore.store(fakePNGBytes)
    let generatedClip = ClipItem(
        contentHash: "gen-\(UUID().uuidString)",
        kind: .image,
        title: "sample-nobg.png",
        plainTextPreview: "sample-nobg.png",
        sourceBundleID: "com.pastearc.macos",
        sourceAppName: "Preview",
        blobReference: storedRef,
        payloadUTI: "public.png",
        payloadByteSize: fakePNGBytes.count,
        fileURLStrings: []
    )
    try await store.save(generatedClip)

    let activeClips = try await store.fetch(matching: ClipQuery(limit: 20))
    check(activeClips.first?.id == generatedClip.id, "ActionContract 20B: generated clip appears at top of history list")
    check(activeClips.first?.blobReference == storedRef, "ActionContract 20B: generated clip stores durable blobReference (not expiring /tmp)")
    check(activeClips.first?.fileURLStrings.isEmpty == true, "ActionContract 20B: durable generated image does not rely on expiring temp fileURL")

    let activeRefs = try await store.activeBlobReferences()
    check(activeRefs.contains(storedRef), "ActionContract 20B: activeBlobReferences protects generated image from orphan sweep")

    let reloadedBytes = try await blobStore.load(reference: storedRef)
    check(reloadedBytes == fakePNGBytes, "ActionContract 20B: durable blobStore preserves generated PNG bytes verbatim")

    // MARK: - 20C: Full Offloaded Text Transform Contract (Zero Truncation)
    let fullText = String(repeating: "pastearc full payload check ", count: 400) // ~11,200 chars
    let fullData = Data(fullText.utf8)
    let textBlobRef = try await blobStore.store(fullData)
    let truncatedPreview = String(fullText.prefix(200))
    let offloadedClip = ClipItem(
        contentHash: "offloaded-\(UUID().uuidString)",
        kind: .plainText,
        plainTextPreview: truncatedPreview,
        blobReference: textBlobRef,
        payloadUTI: "public.utf8-plain-text",
        payloadByteSize: fullData.count
    )
    try await store.save(offloadedClip)

    let loadedFullData = try await blobStore.load(reference: textBlobRef)
    let loadedFullText = loadedFullData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    let analyzer = DefaultContentAnalyzer()
    let transformedFull = analyzer.apply(.uppercase, to: loadedFullText)
    check(transformedFull.count == fullText.count, "ActionContract 20C: offloaded text transform preserves full length (no preview truncation)")
    check(transformedFull.count > offloadedClip.plainTextPreview.count * 20, "ActionContract 20C: full text transform significantly exceeds short preview")

    // MARK: - 20D: PasteArcApp Source Wiring Contract Guard
    let sourceRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Sources", isDirectory: true)
    let readSrc: (String) -> String? = { relPath in
        try? String(contentsOf: sourceRoot.appendingPathComponent(relPath), encoding: .utf8)
    }

    if let visionSrc = readSrc("ContentIntelligence/MediaAndVisual/VisionImageIntelligence.swift") {
        check(visionSrc.contains("VNImageRequestHandler(data:"), "WiringGuard 20D: VisionImageIntelligence uses Data handler (not raw .blob URL)")
        check(!visionSrc.contains("VNImageRequestHandler(url:"), "WiringGuard 20D: VisionImageIntelligence has no raw URL handler calls")
    } else {
        check(false, "WiringGuard 20D: VisionImageIntelligence.swift must be readable")
    }

    if let commitSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+ActionCommit.swift") {
        check(commitSrc.contains("func commitGeneratedImage("), "WiringGuard 20D: ActionCommit gateway defines commitGeneratedImage")
        check(commitSrc.contains("blobStore.store(data)"), "WiringGuard 20D: ActionCommit stores generated images durably in blobStore")
        check(commitSrc.contains("self.store.save(savedClip)"), "WiringGuard 20D: ActionCommit persists generated clip into SQLite store")
    } else {
        check(false, "WiringGuard 20D: AppCoordinator+ActionCommit.swift must exist")
    }

    if let radialImgSrc = readSrc("PasteArcApp/Features/ShakeWheel/RadialMorphOrchestrator+ImageTransforms.swift") {
        check(radialImgSrc.contains("VisionImageIntelligence.removeBackgroundResult("), "WiringGuard 20D: Remove Background uses typed removeBackgroundResult")
        check(radialImgSrc.contains("VisionImageIntelligence.detectBarcodesResult("), "WiringGuard 20D: Scan QR uses typed detectBarcodesResult")
        check(radialImgSrc.contains("coordinator.commitGeneratedImage("), "WiringGuard 20D: Image transforms route through unified commitGeneratedImage")
    } else {
        check(false, "WiringGuard 20D: RadialMorphOrchestrator+ImageTransforms.swift must be readable")
    }

    if let mediaSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+MediaAndOCR.swift") {
        check(mediaSrc.contains("executeImageSaveAs(for: item)"), "WiringGuard 20D: saveImageAs delegates to unified 6-format executeImageSaveAs")
        check(!mediaSrc.contains("panel.runModal()"), "WiringGuard 20D: MediaAndOCR has no duplicate modal NSSavePanel")
        check(mediaSrc.contains("transformAndCopyImageAsync("), "WiringGuard 20D: copySquishedImage delegates to unified transformAndCopyImageAsync")
        check(!mediaSrc.contains("try? await engine.recognizeText"), "WiringGuard 20D: runOCRNow never silently swallows Vision OCR errors")
    } else {
        check(false, "WiringGuard 20D: AppCoordinator+MediaAndOCR.swift must be readable")
    }

    if let selSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+SelectionAndSequence.swift") {
        check(selSrc.contains("if hasOffloadedTextBlob(item)"), "WiringGuard 20D: copyTransformed loads full blob text when offloaded")
    } else {
        check(false, "WiringGuard 20D: AppCoordinator+SelectionAndSequence.swift must be readable")
    }

    if let rootSrc = readSrc("PasteArcApp/Features/MainStage/PasteArcRootView.swift") {
        check(rootSrc.contains("isTransformInProgress: coordinator.transformInProgressIDs.contains(active.id)"), "WiringGuard 20D: RootView wires transform busy spinner into SpotlightLivePreviewPane")
    } else {
        check(false, "WiringGuard 20D: PasteArcRootView.swift must be readable")
    }

    // MARK: - 20E: Clear System Clipboard & Clear Unpinned History Contracts
    if let cmdSrc = readSrc("PasteArcApp/Features/Spotlight/SpotlightCommandBarView.swift") {
        check(cmdSrc.contains("confirmButton.hasDestructiveAction = true"), "ClearContract 20E: Clear Unpinned confirmation marks destructive action styling")
        check(cmdSrc.contains("isEnabled: totalClearable > 0") || cmdSrc.contains(".disabled(totalClearable == 0)"), "ClearContract 20E: Clear Unpinned menu item disables when no unpinned items or secrets exist")
        check(cmdSrc.contains("Clear Unpinned History (\\(totalClearable))…"), "ClearContract 20E: Clear Unpinned menu shows exact clearable count")
    } else {
        check(false, "ClearContract 20E: SpotlightCommandBarView.swift must be readable")
    }

    if let trashSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+PinboardsAndTrash.swift") {
        check(trashSrc.contains("let secretIDs = Set(self.ephemeralSecrets.map(\\.id))"), "ClearContract 20E: clearUnpinnedHistory clears RAM-only ephemeralSecrets")
        check(trashSrc.contains("self.pushUndoDeleteBatch(moved)"), "ClearContract 20E: clearUnpinnedHistory keeps Undo batch transaction")
    } else {
        check(false, "ClearContract 20E: AppCoordinator+PinboardsAndTrash.swift must be readable")
    }

    // MARK: - 20F: Storage Location Engine, Atomic Migration, Cloud Guard & Clean Erase
    let fm = FileManager.default
    let migBase = tempDir.appendingPathComponent("storage-location-suite", isDirectory: true)
    let srcRoot = migBase.appendingPathComponent("SourcePasteArc", isDirectory: true)
    let nonEmptyParent = migBase.appendingPathComponent("UserDocuments", isDirectory: true)
    let emptyTarget = migBase.appendingPathComponent("CustomEmptyFolder", isDirectory: true)
    try fm.createDirectory(at: srcRoot, withIntermediateDirectories: true)
    try fm.createDirectory(at: nonEmptyParent, withIntermediateDirectories: true)
    try fm.createDirectory(at: emptyTarget, withIntermediateDirectories: true)

    // Unrelated user file inside both source and non-empty parent (must NEVER be deleted)
    let unrelatedInSrc = srcRoot.appendingPathComponent("MyThesis.pdf")
    try Data("USER_PRIVATE_DOC".utf8).write(to: unrelatedInSrc)
    let unrelatedInDocs = nonEmptyParent.appendingPathComponent("Notes.txt")
    try Data("KEEP_ME".utf8).write(to: unrelatedInDocs)

    // Cloud-synced path detection
    check(StorageLocationEngine.isCloudSyncedPath(URL(fileURLWithPath: "/Users/test/Library/Mobile Documents/com~apple~CloudDocs/PasteArc")), "StorageLocation 20F: detects iCloud Drive path")
    check(StorageLocationEngine.isCloudSyncedPath(URL(fileURLWithPath: "/Users/test/Dropbox/PasteArc")), "StorageLocation 20F: detects Dropbox path")
    check(StorageLocationEngine.isCloudSyncedPath(URL(fileURLWithPath: "/Users/test/Library/CloudStorage/GoogleDrive-user/My Drive")), "StorageLocation 20F: detects Google Drive CloudStorage path")
    check(!StorageLocationEngine.isCloudSyncedPath(URL(fileURLWithPath: "/Volumes/ExternalSSD/PasteArc")), "StorageLocation 20F: local SSD path is not flagged as cloud-synced")

    // Target resolution isolation
    let resolvedNonEmpty = StorageLocationEngine.resolveTargetRootDirectory(selectedFolder: nonEmptyParent)
    check(resolvedNonEmpty.lastPathComponent == "PasteArc", "StorageLocation 20F: non-empty folder isolates PasteArc data in PasteArc subfolder")
    let resolvedEmpty = StorageLocationEngine.resolveTargetRootDirectory(selectedFolder: emptyTarget)
    check(resolvedEmpty.standardizedFileURL.path == emptyTarget.standardizedFileURL.path, "StorageLocation 20F: empty folder is used directly")

    // Destination validation guards
    do {
        _ = try StorageLocationEngine.validateDestination(from: srcRoot, selectedFolder: srcRoot)
        check(false, "StorageLocation 20F: selecting same folder must throw .sameLocation")
    } catch let err as StorageLocationValidationError {
        check(err == .sameLocation, "StorageLocation 20F: same folder rejected with .sameLocation")
    }
    let nestedDir = srcRoot.appendingPathComponent("NestedChild", isDirectory: true)
    try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
    do {
        _ = try StorageLocationEngine.validateDestination(from: srcRoot, selectedFolder: nestedDir)
        check(false, "StorageLocation 20F: selecting nested child folder must throw .nestedInsideCurrentLocation")
    } catch let err as StorageLocationValidationError {
        check(err == .nestedInsideCurrentLocation, "StorageLocation 20F: nested child rejected with .nestedInsideCurrentLocation")
    }

    // Seed real SQLite DB + blob + sequence JSON in source
    let srcPaths = StoragePaths(rootDirectory: srcRoot)
    let migStore = try SQLiteFTS5ClipStore(databaseURL: srcPaths.databaseURL)
    let migBlobs = try ContentAddressedBlobStore(rootDirectory: srcPaths.blobsDirectory)
    let payloadBytes = Data("PASTE_ARC_MIGRATION_BLOB_PAYLOAD".utf8)
    let blobRef = try await migBlobs.store(payloadBytes)
    let migClip = ClipItem(
        contentHash: "mig-clip-\(UUID().uuidString)",
        kind: .plainText,
        title: "Migration Clip",
        plainTextPreview: "Migration Clip",
        blobReference: blobRef,
        payloadByteSize: payloadBytes.count
    )
    try await migStore.save(migClip)
    await migStore.checkpointWAL()
    try Data("{\"presets\":[],\"recentRuns\":[]}".utf8).write(to: srcPaths.sequencePresetsURL)

    // Migrate to emptyTarget
    let migResult = try StorageLocationEngine.migrateData(from: srcRoot, to: emptyTarget, removeSourceArtifactsAfterVerify: true)
    check(migResult.mode == .migrated, "StorageLocation 20F: migration returns .migrated mode")
    check(migResult.copiedBlobCount == 1, "StorageLocation 20F: migration copies SHA-256 blobs")

    // Verify destination DB & blob integrity + source cleanup without touching unrelated user file
    let dstPaths = StoragePaths(rootDirectory: emptyTarget)
    let dstStore = try SQLiteFTS5ClipStore(databaseURL: dstPaths.databaseURL)
    let dstClips = try await dstStore.fetch(matching: ClipQuery(limit: 10))
    check(dstClips.contains(where: { $0.id == migClip.id }), "StorageLocation 20F: migrated SQLite DB preserves all clips")
    let dstBlobStore = try ContentAddressedBlobStore(rootDirectory: dstPaths.blobsDirectory)
    let dstBlobBytes = try await dstBlobStore.load(reference: blobRef)
    check(dstBlobBytes == payloadBytes, "StorageLocation 20F: migrated blob bytes match verbatim")
    check(fm.fileExists(atPath: dstPaths.sequencePresetsURL.path), "StorageLocation 20F: migrated sequence_presets.json exists")
    check(!fm.fileExists(atPath: srcPaths.databaseURL.path), "StorageLocation 20F: old SQLite DB removed after verified migration")
    check(fm.fileExists(atPath: unrelatedInSrc.path), "StorageLocation 20F: unrelated user file in source folder is NEVER deleted")

    // Re-attach existing database mode (must not overwrite)
    let reattachResult = try StorageLocationEngine.migrateData(from: nonEmptyParent, to: emptyTarget, removeSourceArtifactsAfterVerify: false)
    check(reattachResult.mode == .attachedExisting, "StorageLocation 20F: attaching folder with existing DB uses .attachedExisting without overwriting")

    // Clean Erase All Data test + post-close WAL zero-recreation guarantee (preserves unrelated files)
    await dstStore.close()
    let unrelatedInDst = emptyTarget.appendingPathComponent("KeepUserFile.txt")
    try Data("SAFE".utf8).write(to: unrelatedInDst)
    let erasedCount = try StorageLocationEngine.eraseAllPasteArcData(at: emptyTarget)
    await dstStore.checkpointWAL()
    check(erasedCount >= 3, "StorageLocation 20F: eraseAllPasteArcData removes SQLite, blobs, and sequence files")
    check(!fm.fileExists(atPath: dstPaths.databaseURL.path), "StorageLocation 20F: SQLite database permanently removed on erase")
    check(!fm.fileExists(atPath: dstPaths.databaseURL.path + "-wal"), "StorageLocation 20F: post-close checkpointWAL never recreates -wal after erase")
    check(!fm.fileExists(atPath: dstPaths.databaseURL.path + "-shm"), "StorageLocation 20F: post-close checkpointWAL never recreates -shm after erase")
    check(!fm.fileExists(atPath: dstPaths.blobsDirectory.path), "StorageLocation 20F: blobs directory permanently removed on erase")
    check(fm.fileExists(atPath: unrelatedInDst.path), "StorageLocation 20F: eraseAllPasteArcData never deletes unrelated user files")

    // Fault-injection: corrupt DB migration must fail verification, roll back copied blobs/, and leave source untouched
    let badSrc = migBase.appendingPathComponent("CorruptSource", isDirectory: true)
    let badDst = migBase.appendingPathComponent("CorruptTarget", isDirectory: true)
    try fm.createDirectory(at: badSrc, withIntermediateDirectories: true)
    try fm.createDirectory(at: badDst, withIntermediateDirectories: true)
    let badSrcPaths = StoragePaths(rootDirectory: badSrc)
    try Data("CORRUPT_SQLITE_BYTES_NOT_VALID".utf8).write(to: badSrcPaths.databaseURL)
    let badBlobs = try ContentAddressedBlobStore(rootDirectory: badSrcPaths.blobsDirectory)
    _ = try await badBlobs.store(Data("rollback-blob".utf8))
    var caughtVerificationRollback = false
    do {
        _ = try StorageLocationEngine.migrateData(from: badSrc, to: badDst, removeSourceArtifactsAfterVerify: true)
    } catch StorageLocationValidationError.verificationFailed {
        caughtVerificationRollback = true
    }
    check(caughtVerificationRollback, "StorageLocation 20F: corrupt DB migration throws .verificationFailed")
    check(fm.fileExists(atPath: badSrcPaths.databaseURL.path), "StorageLocation 20F: corrupt migration rollback leaves source 100% intact")
    check(!fm.fileExists(atPath: StoragePaths(rootDirectory: badDst).blobsDirectory.path), "StorageLocation 20F: corrupt migration rollback removes copied blobs/ from target")

    // Non-directory destination rejected cleanly
    let fakeFile = migBase.appendingPathComponent("plainfile.txt")
    try Data("x".utf8).write(to: fakeFile)
    do {
        _ = try StorageLocationEngine.validateDestination(from: srcRoot, selectedFolder: fakeFile)
        check(false, "StorageLocation 20F: non-directory destination must throw .notADirectory")
    } catch let err as StorageLocationValidationError {
        check(err == .notADirectory, "StorageLocation 20F: non-directory destination rejected with .notADirectory")
    }

    // MARK: - 20G: Deep Edge-Case Guards (Pinboard Count Accuracy, Symlinks, Archive-on-Reset, Two-Phase Commit & Clean Uninstall)
    let countDB = tempDir.appendingPathComponent("clearable-count.sqlite")
    let countStore = try SQLiteFTS5ClipStore(databaseURL: countDB)
    let pb = Pinboard(name: "Protected Board", accentToken: "arcBlue", symbolName: "star.fill", sortOrder: 0)
    try await countStore.savePinboard(pb)
    try await countStore.save(ClipItem(contentHash: "cc-pinned", kind: .plainText, plainTextPreview: "Pinned", isPinned: true))
    try await countStore.save(ClipItem(contentHash: "cc-board", kind: .plainText, plainTextPreview: "In Pinboard", isPinned: false, pinboardID: pb.id))
    try await countStore.save(ClipItem(contentHash: "cc-free", kind: .plainText, plainTextPreview: "Clearable Unpinned", isPinned: false, pinboardID: nil))
    let countSummary = try await countStore.fetchStorageSummary()
    check(countSummary.totalClips == 3, "EdgeCase 20G: totalClips counts all 3 active clips")
    check(countSummary.pinnedClips == 1, "EdgeCase 20G: pinnedClips counts 1 pinned clip")
    check(countSummary.clearableUnpinnedClips == 1, "EdgeCase 20G: clearableUnpinnedClips excludes Pinboard-assigned unpinned clip")
    let movedUnpinned = try await countStore.softDeleteAllUnpinned()
    check(movedUnpinned.count == countSummary.clearableUnpinnedClips, "EdgeCase 20G: softDeleteAllUnpinned matches clearableUnpinnedClips 1:1")
    await countStore.close()

    // Symlink alias to source root must be rejected as .sameLocation
    let symSrc = migBase.appendingPathComponent("RealSourceDir", isDirectory: true)
    try fm.createDirectory(at: symSrc, withIntermediateDirectories: true)
    let symLink = migBase.appendingPathComponent("SymlinkToRealSource", isDirectory: false)
    try fm.createSymbolicLink(at: symLink, withDestinationURL: symSrc)
    do {
        _ = try StorageLocationEngine.validateDestination(from: symSrc, selectedFolder: symLink)
        check(false, "EdgeCase 20G: symlink pointing to current storage root must throw .sameLocation")
    } catch let err as StorageLocationValidationError {
        check(err == .sameLocation, "EdgeCase 20G: symlink alias rejected with .sameLocation")
    }

    // Non-empty folder already named "PasteArc" with unrelated user files isolates into "PasteArcData"
    let nonEmptyNamedPasteArc = migBase.appendingPathComponent("PasteArc", isDirectory: true)
    try fm.createDirectory(at: nonEmptyNamedPasteArc, withIntermediateDirectories: true)
    try Data("USER_NOTES".utf8).write(to: nonEmptyNamedPasteArc.appendingPathComponent("MyNotes.md"))
    let isolatedPasteArcTarget = StorageLocationEngine.resolveTargetRootDirectory(selectedFolder: nonEmptyNamedPasteArc)
    check(isolatedPasteArcTarget.lastPathComponent == "PasteArcData", "EdgeCase 20G: non-empty PasteArc-named folder isolates into PasteArcData")

    // Reset-to-default .archiveExistingAndMigrate preserves custom DB and archives stale fallback DB
    let customActiveRoot = migBase.appendingPathComponent("ActiveCustomRoot", isDirectory: true)
    let staleDefaultRoot = migBase.appendingPathComponent("StaleDefaultRoot", isDirectory: true)
    try fm.createDirectory(at: customActiveRoot, withIntermediateDirectories: true)
    try fm.createDirectory(at: staleDefaultRoot, withIntermediateDirectories: true)
    let activeCustomStore = try SQLiteFTS5ClipStore(databaseURL: StoragePaths(rootDirectory: customActiveRoot).databaseURL)
    let activeCustomClip = ClipItem(contentHash: "custom-fresh-1", kind: .plainText, plainTextPreview: "Fresh Custom SSD Clip")
    try await activeCustomStore.save(activeCustomClip)
    await activeCustomStore.close()
    let staleFallbackStore = try SQLiteFTS5ClipStore(databaseURL: StoragePaths(rootDirectory: staleDefaultRoot).databaseURL)
    try await staleFallbackStore.save(ClipItem(contentHash: "stale-fallback-1", kind: .plainText, plainTextPreview: "Old Fallback Clip"))
    await staleFallbackStore.close()

    let resetMig = try StorageLocationEngine.migrateData(
        from: customActiveRoot,
        to: staleDefaultRoot,
        existingDestinationPolicy: .archiveExistingAndMigrate,
        removeSourceArtifactsAfterVerify: true
    )
    check(resetMig.mode == .migrated, "EdgeCase 20G: .archiveExistingAndMigrate migrates active custom DB instead of silently attaching stale fallback")
    check(resetMig.archivedDestinationBackupURL != nil, "EdgeCase 20G: stale fallback DB is archived safely as pastearc.pre-reset.*.sqlite")
    if let archivedURL = resetMig.archivedDestinationBackupURL {
        check(fm.fileExists(atPath: archivedURL.path), "EdgeCase 20G: archived pre-reset backup exists on disk")
    }
    let reopenedDefault = try SQLiteFTS5ClipStore(databaseURL: StoragePaths(rootDirectory: staleDefaultRoot).databaseURL)
    let reopenedClips = try await reopenedDefault.fetch(matching: ClipQuery(limit: 10))
    check(reopenedClips.contains(where: { $0.id == activeCustomClip.id }), "EdgeCase 20G: active custom clip is live in default folder after reset")
    await reopenedDefault.close()

    // LocalDiagnosticLogger follows active storage directory when re-pointed
    let logDirA = migBase.appendingPathComponent("LogDirA", isDirectory: true)
    let logDirB = migBase.appendingPathComponent("LogDirB", isDirectory: true)
    try fm.createDirectory(at: logDirA, withIntermediateDirectories: true)
    try fm.createDirectory(at: logDirB, withIntermediateDirectories: true)
    let testLogger = LocalDiagnosticLogger(logURL: logDirA.appendingPathComponent("diagnostics.log"))
    await testLogger.setBaseDirectory(logDirB)
    await testLogger.log("Storage", "Moved to B")
    check(!fm.fileExists(atPath: logDirA.appendingPathComponent("diagnostics.log").path), "EdgeCase 20G: re-pointed LocalDiagnosticLogger does not write to old directory")
    check(fm.fileExists(atPath: logDirB.appendingPathComponent("diagnostics.log").path), "EdgeCase 20G: re-pointed LocalDiagnosticLogger writes to new directory")

    // Single-source-of-truth & shutdown-race wiring contracts across PasteArcApp
    if let intentsSrc = readSrc("PasteArcApp/App/PasteArcAppIntents.swift") {
        check(intentsSrc.contains("StorageLocationResolver.activePaths()"), "StorageLocation 20F: PasteArcAppIntents uses StorageLocationResolver")
        check(!intentsSrc.contains(".applicationSupportDirectory"), "StorageLocation 20F: PasteArcAppIntents has zero hardcoded Application Support paths")
    }
    if let resolverSrc = readSrc("PasteArcApp/App/StorageLocationResolver.swift") {
        check(resolverSrc.contains("func releaseSecurityScopedAccess()"), "EdgeCase 20G: StorageLocationResolver balances security-scoped bookmark access")
        check(resolverSrc.contains("ScopedAccessBox"), "EdgeCase 20G: StorageLocationResolver caches active security-scoped URL behind lock")
    }
    if let seqSrc = readSrc("PasteArcApp/Features/Sequence/PasteQueueController.swift") {
        check(seqSrc.contains("StorageLocationResolver.activePaths()"), "StorageLocation 20F: PasteQueueController uses StorageLocationResolver")
        check(seqSrc.contains("func clearAndDrainForReset()"), "StorageLocation 20F: PasteQueueController exposes race-free clearAndDrainForReset")
    }
    if let lifeSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+LifecycleAndStorage.swift") {
        check(lifeSrc.contains("await pasteQueue.clearAndDrainForReset()"), "StorageLocation 20F: eraseAllLocalDataAndReset drains PasteQueue disk writes before erase")
        check(lifeSrc.contains("await sqliteStore.close()"), "StorageLocation 20F: eraseAllLocalDataAndReset closes SQLite handle before deleting files")
        check(lifeSrc.contains("await LocalDiagnosticLogger.shared.clear()"), "StorageLocation 20F: eraseAllLocalDataAndReset clears diagnostic logs")
        check(lifeSrc.contains("isCustomStorageUnavailable"), "StorageLocation 20F: startup surfaces disconnected custom-volume warning")
        check(lifeSrc.contains("removeSourceArtifactsAfterVerify: false"), "EdgeCase 20G: migrateStorageLocation uses two-phase commit before deleting source")
        check(lifeSrc.contains(".archiveExistingAndMigrate"), "EdgeCase 20G: resetStorageLocationToDefault archives stale fallback DB instead of abandoning custom data")
        check(lifeSrc.contains("await SpotlightIndexManager.clearAllAndWait()"), "EdgeCase 20G: eraseAllLocalDataAndReset awaits Spotlight deletion before terminate")
        check(lifeSrc.contains("BackupKeychainStore.deletePassphrase()"), "EdgeCase 20G: eraseAllLocalDataAndReset deletes saved backup passphrase from Keychain")
        check(lifeSrc.contains("SMAppService.mainApp.unregister()"), "EdgeCase 20G: eraseAllLocalDataAndReset unregisters Launch at Login when quitting for uninstall")
        check(lifeSrc.contains("StorageLocationResolver.releaseSecurityScopedAccess()"), "EdgeCase 20G: stop() releases security-scoped bookmark access")
    }
    if let settingsStorageSrc = readSrc("PasteArcApp/Features/Settings/SettingsStorageSection.swift") {
        check(settingsStorageSrc.contains("coordinator.totalClearableHistoryCount"), "EdgeCase 20G: SettingsStorageSection uses exact totalClearableHistoryCount")
        check(settingsStorageSrc.contains("await coordinator.emptyTrashAndWait()"), "EdgeCase 20G: SettingsStorageSection awaits emptyTrashAndWait before refreshing disk stats")
        check(settingsStorageSrc.contains("await coordinator.clearUnpinnedHistoryAndWait()"), "EdgeCase 20G: SettingsStorageSection awaits clearUnpinnedHistoryAndWait before refreshing disk stats")
    }
    if let settingsStateSrc = readSrc("PasteArcApp/Features/Settings/SettingsViewState.swift") {
        check(settingsStateSrc.contains("quitBtn.hasDestructiveAction = true"), "StorageLocation 20F: Erase All Data confirmation marks destructive action")
        check(settingsStateSrc.contains("StorageLocationEngine.isCloudSyncedPath("), "StorageLocation 20F: Move Folder warns on cloud-synced destinations")
    }

    // MARK: - 20H: 20-Dimension Forensic Audit Hardening Suite (Archive Security, XLSX Safety, Concurrency, Mach Port, Intents, Quick Look)
    // 1. SafeArchiveExtractor: Tar-Slip / Zip-Slip path traversal validator
    do {
        try SafeArchiveExtractor.validateArchiveEntryPaths(["folder/report.pdf", "notes.txt"])
        check(true, "Audit20H: SafeArchiveExtractor accepts clean relative archive paths")
    } catch {
        check(false, "Audit20H: SafeArchiveExtractor unexpectedly rejected valid paths: \(error)")
    }
    for badEntry in ["../evil.txt", "sub/../../escape.sh", "/etc/passwd", "a\\..\\b"] {
        var blocked = false
        do {
            try SafeArchiveExtractor.validateArchiveEntryPaths([badEntry])
        } catch SafeArchiveError.unsafePathTraversal {
            blocked = true
        }
        check(blocked, "Audit20H: SafeArchiveExtractor blocks traversal entry '\(badEntry)'")
    }

    // 2. SafeArchiveExtractor: Real valid ZIP & TAR extraction + Symlink escape detection
    let archiveSuiteDir = tempDir.appendingPathComponent("safe-archive-suite", isDirectory: true)
    let payloadSrcDir = archiveSuiteDir.appendingPathComponent("Payload", isDirectory: true)
    let zipArchiveURL = archiveSuiteDir.appendingPathComponent("clean.zip")
    let zipOutDir = archiveSuiteDir.appendingPathComponent("out-clean", isDirectory: true)
    try fm.createDirectory(at: payloadSrcDir, withIntermediateDirectories: true)
    try Data("SAFE_ARCHIVE_CONTENT".utf8).write(to: payloadSrcDir.appendingPathComponent("hello.txt"))
    let mkZip = Process()
    mkZip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    mkZip.arguments = ["-c", "-k", "--keepParent", payloadSrcDir.path, zipArchiveURL.path]
    mkZip.standardOutput = FileHandle.nullDevice
    mkZip.standardError = FileHandle.nullDevice
    try mkZip.run()
    mkZip.waitUntilExit()
    let extractedZip = try SafeArchiveExtractor.extract(archiveURL: zipArchiveURL, into: zipOutDir)
    check(extractedZip.itemCount == 1, "Audit20H: SafeArchiveExtractor extracts valid ZIP cleanly")
    check(fm.fileExists(atPath: extractedZip.targetURL.appendingPathComponent("hello.txt").path), "Audit20H: extracted ZIP preserves inner file")

    // Valid TAR extraction test
    let tarArchiveURL = archiveSuiteDir.appendingPathComponent("clean.tar")
    let tarOutDir = archiveSuiteDir.appendingPathComponent("out-tar", isDirectory: true)
    let mkTar = Process()
    mkTar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    mkTar.arguments = ["-cf", tarArchiveURL.path, "-C", archiveSuiteDir.path, "Payload"]
    mkTar.standardOutput = FileHandle.nullDevice
    mkTar.standardError = FileHandle.nullDevice
    try mkTar.run()
    mkTar.waitUntilExit()
    let extractedTar = try SafeArchiveExtractor.extract(archiveURL: tarArchiveURL, into: tarOutDir)
    check(extractedTar.itemCount == 1, "Audit20H: SafeArchiveExtractor extracts valid TAR cleanly")
    check(fm.fileExists(atPath: extractedTar.targetURL.appendingPathComponent("hello.txt").path), "Audit20H: extracted TAR preserves inner file")

    // Symlink escape containment check
    let escapeTestRoot = archiveSuiteDir.appendingPathComponent("escape-check", isDirectory: true)
    try fm.createDirectory(at: escapeTestRoot, withIntermediateDirectories: true)
    let outsideTarget = archiveSuiteDir.appendingPathComponent("secret-outside.txt")
    try Data("OUTSIDE".utf8).write(to: outsideTarget)
    let badSymlink = escapeTestRoot.appendingPathComponent("link-out.txt")
    try fm.createSymbolicLink(at: badSymlink, withDestinationURL: outsideTarget)
    var caughtSymlinkEscape = false
    do {
        try SafeArchiveExtractor.verifyExtractedContainment(in: escapeTestRoot)
    } catch SafeArchiveError.unsafeSymlinkEscape {
        caughtSymlinkEscape = true
    }
    check(caughtSymlinkEscape, "Audit20H: SafeArchiveExtractor detects & blocks symlink escaping destination root")
    check(!fm.fileExists(atPath: escapeTestRoot.path), "Audit20H: SafeArchiveExtractor removes compromised extraction tree on symlink escape")

    // 3. XLSXTableExtractor: Corrupt archive must return nil cleanly without stderr deadlock
    let corruptXLSX = archiveSuiteDir.appendingPathComponent("corrupt.xlsx")
    try Data(repeating: 0xAB, count: 4096).write(to: corruptXLSX)
    check(XLSXTableExtractor.extractRows(from: corruptXLSX) == nil, "Audit20H: XLSXTableExtractor returns nil cleanly on corrupt archive without deadlocking")

    // 4. NativeQuickLookController: Full offloaded text blob resolution + stale temp file pruning
    let qlFullText = String(repeating: "QuickLook full offloaded text block ", count: 800)
    let qlBlobRef = try await blobStore.store(Data(qlFullText.utf8))
    let qlClip = ClipItem(
        contentHash: "ql-offloaded-\(UUID().uuidString)",
        kind: .plainText,
        plainTextPreview: String(qlFullText.prefix(120)),
        blobReference: qlBlobRef,
        payloadUTI: "public.utf8-plain-text",
        payloadByteSize: qlFullText.utf8.count
    )
    let resolvedQLText = NativeQuickLookController.resolvePreviewText(for: qlClip, blobStore: blobStore)
    check(resolvedQLText.count == qlFullText.count, "Audit20H: NativeQuickLookController resolves full offloaded UTF-8 text blob without truncation")

    let orphanQLFile = fm.temporaryDirectory.appendingPathComponent("PasteArc-QuickLook-ORPHAN99.txt")
    try Data("stale".utf8).write(to: orphanQLFile)
    NativeQuickLookController.pruneStaleTempFiles(olderThanSeconds: 0)
    check(!fm.fileExists(atPath: orphanQLFile.path), "Audit20H: NativeQuickLookController.pruneStaleTempFiles removes orphaned temp files")

    // 5. Source wiring guards for all remaining hardened modules
    if let fileTransformSrc = readSrc("PasteArcApp/Features/ShakeWheel/RadialMorphOrchestrator+FileTransforms.swift") {
        check(fileTransformSrc.contains("SafeArchiveExtractor.extract("), "Audit20H: unzipArchiveAsync routes through SafeArchiveExtractor")
        check(fileTransformSrc.contains("FileHandle.nullDevice"), "Audit20H: subprocesses redirect stdout/stderr to nullDevice")
    }
    if let xlsxSrc = readSrc("ContentIntelligence/TextAndData/XLSXTableExtractor.swift") {
        check(xlsxSrc.contains("process.standardError = FileHandle.nullDevice"), "Audit20H: XLSXTableExtractor uses nullDevice for stderr (no pipe deadlock)")
        check(xlsxSrc.contains("maxUncompressedEntryBytes"), "Audit20H: XLSXTableExtractor enforces uncompressed zip-bomb byte cap")
    }
    if let licSrc = readSrc("PlatformServices/LicenseKeychainStore.swift") {
        check(licSrc.contains("private static func loadOrCreateStateLocked("), "Audit20H: LicenseKeychainStore holds lock continuously across read-modify-write")
    }
    if let finderSrc = readSrc("PasteArcApp/Features/FinderCut/FinderCutController.swift") {
        check(finderSrc.contains("CFMachPortInvalidate(tap)"), "Audit20H: FinderCutController invalidates Mach port in teardownEventTap")
    }
    if let intentSrc = readSrc("PasteArcApp/App/PasteArcAppIntents.swift") {
        check(intentSrc.contains("await store.close()"), "Audit20H: PasteArcAppIntents closes SQLite store after headless query")
    }
    if let lifeSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+LifecycleAndStorage.swift") {
        check(lifeSrc.contains("NativeQuickLookController.shared.close()"), "Audit20H: AppCoordinator.stop closes Quick Look and cleans temp file")
    }

    // MARK: - 20I: 20-Persona Daily-Use UX & Safety Upgrades (Unit + Contract + Exclusion Guards)
    // 1. ColorValue WCAG 2.1 Contrast & Conformance Grading
    let blackColor = ColorValue(red: 0, green: 0, blue: 0)
    let whiteColor = ColorValue(red: 1, green: 1, blue: 1)
    let brandBlue = ColorValue.parse(hex: "#2563EB")!
    let lightGray = ColorValue.parse(hex: "#CCCCCC")!
    check(abs(blackColor.contrastAgainstWhite - 21.0) < 0.01, "UX20I: Black on White contrast ratio is 21.0:1")
    check(blackColor.wcagGrade(against: whiteColor) == "AAA", "UX20I: Black on White achieves WCAG AAA")
    check(blackColor.wcagGrade(against: blackColor) == "Fail", "UX20I: Identical colors fail WCAG contrast")
    check(abs(whiteColor.contrastAgainstBlack - 21.0) < 0.01 && whiteColor.wcagGrade(against: blackColor) == "AAA", "UX20I: White on Black achieves WCAG AAA")
    check(brandBlue.contrastAgainstWhite >= 4.5 && (brandBlue.wcagGrade(against: whiteColor) == "AA" || brandBlue.wcagGrade(against: whiteColor) == "AAA"), "UX20I: #2563EB on White passes WCAG AA+")
    check(lightGray.wcagGrade(against: whiteColor) == "Fail", "UX20I: #CCCCCC on White fails WCAG normal/large text")

    // 2. RevolverKeyRouter: ⌘P Pin Toggle & ⇧Tab Pinned-Only Filter
    check(
        RevolverKeyRouter.route(keyCode: 35, modifiers: .command, hasUndoHistory: false) == .togglePin,
        "UX20I: RevolverKeyRouter maps ⌘P (keyCode 35) to .togglePin"
    )
    check(
        RevolverKeyRouter.route(keyCode: 48, modifiers: .shift, hasUndoHistory: false) == .togglePinnedFilter,
        "UX20I: RevolverKeyRouter maps ⇧Tab (keyCode 48 + Shift) to .togglePinnedFilter"
    )
    check(
        RevolverKeyRouter.route(keyCode: 48, modifiers: [], hasUndoHistory: false) == .cycleForward,
        "UX20I: Plain Tab without Shift keeps .cycleForward (does not trigger .togglePinnedFilter)"
    )

    // 3. OverlayStateStore: Shortcuts Cheat Sheet Toggle
    let overlayStore = OverlayStateStore()
    check(overlayStore.showShortcutsSheet == false, "UX20I: OverlayStateStore.showShortcutsSheet defaults to false")
    overlayStore.showShortcutsSheet = true
    check(overlayStore.showShortcutsSheet == true, "UX20I: OverlayStateStore.showShortcutsSheet toggles cleanly")

    // 4. Positive Architectural Wiring Contracts across PasteArcApp
    if let trashSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+PinboardsAndTrash.swift") {
        check(trashSrc.contains("func confirmDestructiveAlert("), "UX20I: Shared confirmDestructiveAlert helper exists")
        check(trashSrc.contains("public func confirmAndDelete("), "UX20I: Trash single-clip permanent delete requires confirmation")
        check(trashSrc.contains("public func confirmAndDeleteItems("), "UX20I: Trash batch permanent delete requires confirmation")
        check(trashSrc.contains("public func confirmAndDeletePinboard("), "UX20I: Pinboard deletion requires confirmation")
        check(trashSrc.contains("public func undoLastPinboardDelete("), "UX20I: Deleted Pinboard supports 1-step Undo")
        check(trashSrc.contains("public func undoLastAction("), "UX20I: Unified undoLastAction restores Pinboard or clips")
        check(trashSrc.contains("public func markClipAsSecret("), "UX20I: Manual Move to Secret Vault (RAM-Only) exists")
        check(trashSrc.contains("public func pruneMissingFileLinksAndWait("), "UX20I: Prune missing file links action exists")
    }
    if let coordSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator.swift") {
        check(coordSrc.contains("struct LastDeletedPinboardSnapshot"), "UX20I: LastDeletedPinboardSnapshot tracks deleted Pinboard + assigned clip IDs")
        check(coordSrc.contains("public func togglePresentationMode()"), "UX20I: One-click Presentation Mode toggle exists on AppCoordinator")
    }
    if let shortcutsOverlaySrc = readSrc("PasteArcApp/Features/MainStage/ShortcutsCheatSheetOverlay.swift") {
        check(shortcutsOverlaySrc.contains("struct ShortcutsCheatSheetOverlay"), "UX20I: ShortcutsCheatSheetOverlay view exists")
    } else {
        check(false, "UX20I: ShortcutsCheatSheetOverlay.swift must exist")
    }
    if let keyRouterSrc = readSrc("PasteArcApp/Features/MainStage/MainStageKeyRouter.swift") {
        check(keyRouterSrc.contains("event.keyCode == 44"), "UX20I: MainStageKeyRouter handles ⌘/ (keyCode 44) for Shortcuts Cheat Sheet")
        check(keyRouterSrc.contains("coordinator.showShortcutsSheet"), "UX20I: MainStageKeyRouter isolates & Escape-dismisses Shortcuts Cheat Sheet")
        check(keyRouterSrc.contains("coordinator.confirmAndDelete"), "UX20I: MainStageKeyRouter routes ⌘⌫ through confirmAndDelete")
        check(keyRouterSrc.contains("coordinator.undoLastAction()"), "UX20I: MainStageKeyRouter routes ⌘Z through unified undoLastAction")
    }
    if let multiBarSrc = readSrc("PasteArcApp/Features/MainStage/MultiSelectActionBar.swift") {
        check(multiBarSrc.contains("onToggleSelectAll"), "UX20I: MultiSelectActionBar provides Select All/None toggle")
        check(multiBarSrc.contains("onPinSelected"), "UX20I: MultiSelectActionBar provides Pin Selected action")
        check(multiBarSrc.contains("onAssignSelectedPinboard"), "UX20I: MultiSelectActionBar provides Assign to Pinboard menu")
    }
    if let settingsWinSrc = readSrc("PasteArcApp/Features/Settings/SettingsWindowView.swift"),
       let settingsSecSrc = readSrc("PasteArcApp/Features/Settings/SettingsSection.swift") {
        check(settingsWinSrc.contains("searchQuery"), "UX20I: SettingsWindowView provides live sidebar search")
        check(settingsSecSrc.contains("func matches(query: String) -> Bool"), "UX20I: SettingsSection matches keywords and titles")
    }
    if let settingsStateSrc = readSrc("PasteArcApp/Features/Settings/SettingsViewState.swift") {
        check(settingsStateSrc.contains("Import Encrypted Backup?"), "UX20I: Backup import requires confirmation alert")
    }
    if let settingsStorageSrc = readSrc("PasteArcApp/Features/Settings/SettingsStorageSection.swift") {
        check(settingsStorageSrc.contains("pruneMissingFileLinksAndWait"), "UX20I: SettingsStorageSection exposes Prune Missing Files button")
    }
    if let seqCtrlSrc = readSrc("PasteArcApp/Features/Sequence/PasteQueueController.swift"),
       let seqDrawerSrc = readSrc("PasteArcApp/Features/Sequence/PasteSequenceDrawerView.swift"),
       let seqOptSrc = readSrc("PasteArcApp/Features/Sequence/PasteSequenceOptionsAndEditor.swift") {
        check(seqCtrlSrc.contains("func undoLastClear()"), "UX20I: PasteQueueController supports undoLastClear")
        check(seqCtrlSrc.contains("func undoLastPresetDelete()"), "UX20I: PasteQueueController supports undoLastPresetDelete")
        check(seqDrawerSrc.contains("undoLastClear"), "UX20I: PasteSequenceDrawerView shows Undo Clear button")
        check(seqOptSrc.contains("undoLastPresetDelete"), "UX20I: PasteSequenceOptionsAndEditor supports Undo Delete Preset + alert")
    }
    if let stagesSrc = readSrc("PasteArcApp/Features/Spotlight/SpotlightLivePreviewPane+Stages.swift") {
        check(stagesSrc.contains("contrastAgainstWhite") && stagesSrc.contains("contrastAgainstBlack"), "UX20I: Color Swatch displays WCAG 2.1 contrast badges on White & Black")
        check(stagesSrc.contains("words") && stagesSrc.contains("chars"), "UX20I: Quick Edit displays live word & character count")
    }
    if let menuBarSrc = readSrc("PasteArcApp/Features/MenuBar/MenuBarPopoverView.swift") {
        check(menuBarSrc.contains("togglePresentationMode"), "UX20I: Menu Bar includes one-click Presentation Mode toggle")
        check(menuBarSrc.contains("Cleared"), "UX20I: Menu Bar shows inline Clear confirmation badge")
        check(menuBarSrc.contains(".nativeContextMenu") || menuBarSrc.contains(".contextMenu"), "UX20I: Menu Bar rows expose quick context menu")
    }
    if let airSrc = readSrc("PasteArcApp/Features/AirClips/AirClipPanelController.swift") {
        check(airSrc.contains("Reveal in Main Stage"), "UX20I: Air Clip context menu includes Reveal in Main Stage")
        check(airSrc.contains("savedAirClipsURL"), "UX20I: Air Clip controller persists active non-secret clips via StoragePaths.savedAirClipsURL")
        check(airSrc.contains("dismissAll(persistClear: false)"), "UX20I: Air Clip stop() preserves saved_air_clips.json across restarts")
        check(airSrc.contains("func restorePersistedAirClip("), "UX20I: Air Clip controller supports restoring persisted geometry & state")
        check(airSrc.contains("onDidMove"), "UX20I: Air Clip controller persists updated position after drag")
    }
    if let appSrc = readSrc("PasteArcApp/App/PasteArcApp.swift") {
        check(appSrc.contains("coord.onInitialCatalogLoaded") && appSrc.contains("restorePersistedAirClip("), "UX20I: PasteArcApp restores persisted Air Clips after initial catalog load")
    }
    if let revCtrlSrc = readSrc("PasteArcApp/Features/Revolver/InlineGhostPanelController.swift"),
       let revViewSrc = readSrc("PasteArcApp/Features/Revolver/InlineGhostPasteView.swift") {
        check(revCtrlSrc.contains("public var isPinnedFilterActive: Bool = false"), "UX20I: Revolver exposes observable isPinnedFilterActive on InlineGhostSessionState")
        check(revCtrlSrc.contains("togglePinHandler = nil"), "UX20I: Revolver hide() clears togglePinHandler to prevent stale closures")
        check(revViewSrc.contains("Pinned Only"), "UX20I: Revolver view shows visual Pinned Only badge when filter is active")
    }
    if let navSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator+PrivacyAndNavigation.swift") {
        check(navSrc.contains("if showShortcutsSheet { showShortcutsSheet = false }"), "UX20I: resetTransientOverlays dismisses Shortcuts Cheat Sheet")
    }
    if let coordSrc = readSrc("PasteArcApp/Coordinator/AppCoordinator.swift") {
        check(coordSrc.contains("effectiveHideInScreenSharing"), "UX20I: Presentation Mode composes non-destructively via effectiveHideInScreenSharing")
    }
    if let settingsWinSrc = readSrc("PasteArcApp/Features/Settings/SettingsWindowView.swift") {
        check(settingsWinSrc.contains(".onChange(of: searchQuery)"), "UX20I: Settings search auto-selects first matching section")
    }
    if let sparkleSrc = readSrc("PasteArcApp/App/SparkleUpdaterController.swift") {
        check(sparkleSrc.contains("SparkleFeedValidationCore.validate("), "UX20I: SparkleUpdaterController validates HTTPS feed + 32-byte EdDSA key")
        check(sparkleSrc.contains("unconfiguredUserMessage"), "UX20I: SparkleUpdaterController provides user-friendly status copy")
    }

    // 5. Runtime Behavioral Unit Tests: UndoArbitratorCore, SparkleFeedValidationCore & Air Clips Storage Migration
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let t1 = t0.addingTimeInterval(5)
    check(UndoArbitratorCore.chooseTarget(lastPinboardDeletedAt: nil, lastClipBatchDeletedAt: nil) == .none, "UX20I: UndoArbitrator returns .none when both empty")
    check(UndoArbitratorCore.chooseTarget(lastPinboardDeletedAt: t0, lastClipBatchDeletedAt: nil) == .pinboard, "UX20I: UndoArbitrator returns .pinboard when only pinboard deleted")
    check(UndoArbitratorCore.chooseTarget(lastPinboardDeletedAt: nil, lastClipBatchDeletedAt: t0) == .clips, "UX20I: UndoArbitrator returns .clips when only clips deleted")
    check(UndoArbitratorCore.chooseTarget(lastPinboardDeletedAt: t0, lastClipBatchDeletedAt: t1) == .clips, "UX20I: UndoArbitrator prioritizes newer clip deletion over older pinboard deletion")
    check(UndoArbitratorCore.chooseTarget(lastPinboardDeletedAt: t1, lastClipBatchDeletedAt: t0) == .pinboard, "UX20I: UndoArbitrator prioritizes newer pinboard deletion over older clip deletion")

    let validEdKey = Data(repeating: 0x42, count: 32).base64EncodedString()
    let shortEdKey = Data(repeating: 0x42, count: 16).base64EncodedString()
    let sampleHTTPSFeed = "https" + "://example.com/appcast.xml"
    let sampleHTTPFeed = "http" + "://example.com/appcast.xml"
    check(SparkleFeedValidationCore.validate(feedURLString: "", publicEDKey: "") == .unconfigured, "UX20I: Sparkle validation treats empty feed+key as .unconfigured")
    check(SparkleFeedValidationCore.validate(feedURLString: sampleHTTPFeed, publicEDKey: validEdKey) == .insecureFeedScheme("http"), "UX20I: Sparkle validation rejects insecure http:// feed")
    check(SparkleFeedValidationCore.validate(feedURLString: sampleHTTPSFeed, publicEDKey: "") == .missingOrInvalidPublicEDKey, "UX20I: Sparkle validation rejects missing SUPublicEDKey")
    check(SparkleFeedValidationCore.validate(feedURLString: sampleHTTPSFeed, publicEDKey: shortEdKey) == .missingOrInvalidPublicEDKey, "UX20I: Sparkle validation rejects non-32-byte EdDSA key")
    let validSparkle = SparkleFeedValidationCore.validate(feedURLString: sampleHTTPSFeed, publicEDKey: validEdKey)
    check(validSparkle.isReady, "UX20I: Sparkle validation accepts HTTPS feed + valid 32-byte Base64 EdDSA key")

    // Verify saved_air_clips.json is included in StorageLocationEngine migration and clean erase
    let airMigSrc = migBase.appendingPathComponent("AirMigSrc", isDirectory: true)
    let airMigDst = migBase.appendingPathComponent("AirMigDst", isDirectory: true)
    try fm.createDirectory(at: airMigSrc, withIntermediateDirectories: true)
    try fm.createDirectory(at: airMigDst, withIntermediateDirectories: true)
    let airSrcPaths = StoragePaths(rootDirectory: airMigSrc)
    let airDstPaths = StoragePaths(rootDirectory: airMigDst)
    try Data("[{\"clipID\":\"00000000-0000-0000-0000-000000000001\"}]".utf8).write(to: airSrcPaths.savedAirClipsURL)
    _ = try StorageLocationEngine.migrateData(from: airMigSrc, to: airMigDst, removeSourceArtifactsAfterVerify: true)
    check(fm.fileExists(atPath: airDstPaths.savedAirClipsURL.path), "UX20I: StorageLocationEngine migrates saved_air_clips.json cleanly")
    check(!fm.fileExists(atPath: airSrcPaths.savedAirClipsURL.path), "UX20I: StorageLocationEngine removes old saved_air_clips.json after migration")
    _ = try StorageLocationEngine.eraseAllPasteArcData(at: airMigDst)
    check(!fm.fileExists(atPath: airDstPaths.savedAirClipsURL.path), "UX20I: StorageLocationEngine erases saved_air_clips.json on reset/uninstall")

    // 5. Negative Contract Guards: Verify Strict User Exclusions Were NEVER Added
    if let stagesSrc = readSrc("PasteArcApp/Features/Spotlight/SpotlightLivePreviewPane+Stages.swift") {
        check(!stagesSrc.contains("NSColorSampler"), "ExclusionGuard 20I: Color Eyedropper NOT added")
        check(!stagesSrc.contains("Replace All"), "ExclusionGuard 20I: Find & Replace NOT added to Quick Edit")
    }
    if let ctxMenuSrc = readSrc("PasteArcApp/Features/MainStage/ClipCardContextMenu.swift") {
        check(!ctxMenuSrc.contains("Split Clip"), "ExclusionGuard 20I: Split Clip NOT added")
        check(!ctxMenuSrc.contains("Diff 2 Clips"), "ExclusionGuard 20I: Diff 2 Clips NOT added")
        check(!ctxMenuSrc.contains("Duplicate Clip"), "ExclusionGuard 20I: Duplicate Clip NOT added")
        check(!ctxMenuSrc.contains("Export as .md"), "ExclusionGuard 20I: Export single clip to .md NOT added")
        check(!ctxMenuSrc.contains("Copy Citation"), "ExclusionGuard 20I: Academic Citation menu item NOT added")
    }
    if let tplSrc = readSrc("PasteArcApp/Features/Sequence/TemplateFillView.swift") {
        check(!tplSrc.contains("{{option:"), "ExclusionGuard 20I: Template {{option:...}} syntax NOT added")
        check(!tplSrc.contains("{{date+"), "ExclusionGuard 20I: Template {{date+...}} syntax NOT added")
    }

    print("✅ Suite 20 (Action Commit, Typed Vision Errors, Durable Blob Persistence & PasteArcApp Wiring Contracts + 20I UX/Safety): PASS")
}
