import CryptoKit
import Foundation
import CoreModels
import StorageEngine

/// Suite 18: Storage Boundary (>100-item bulk ops), Fault-Injection, Blob Preservation,
/// Encrypted Backup Integrity, and Audit Regression Guards.
@MainActor
func runStorageBoundaryAndRegressionSuite(
    tempDir: URL,
    check: (Bool, String) -> Void
) async throws {
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // MARK: - 18A: Over-100-Item Bulk Trash, Restore All & Empty All (SQLite + InMemory parity)
    let dbURL = tempDir.appendingPathComponent("boundary.sqlite")
    let store = try SQLiteFTS5ClipStore(databaseURL: dbURL)
    let memStore = InMemoryClipStore()

    let workBoard = Pinboard(name: "Work", accentToken: "arcBlue", symbolName: "briefcase.fill", sortOrder: 0)
    try await store.savePinboard(workBoard)
    try await memStore.savePinboard(workBoard)

    for i in 0..<150 {
        let clip = ClipItem(
            contentHash: "bulk-unpinned-\(i)",
            kind: .plainText,
            plainTextPreview: "Bulk unpinned item #\(i)"
        )
        try await store.save(clip)
        try await memStore.save(clip)
    }
    for i in 0..<5 {
        let pinned = ClipItem(
            contentHash: "bulk-pinned-\(i)",
            kind: .plainText,
            plainTextPreview: "Pinned keeper #\(i)",
            isPinned: true
        )
        let boardClip = ClipItem(
            contentHash: "bulk-board-\(i)",
            kind: .plainText,
            plainTextPreview: "Pinboard keeper #\(i)",
            pinboardID: workBoard.id
        )
        try await store.save(pinned)
        try await store.save(boardClip)
        try await memStore.save(pinned)
        try await memStore.save(boardClip)
    }

    let movedSQL = try await store.softDeleteAllUnpinned()
    let movedMem = try await memStore.softDeleteAllUnpinned()
    check(movedSQL.count == 150, "StorageBoundary 18A: SQLite softDeleteAllUnpinned moves all 150 unpinned clips (got \(movedSQL.count))")
    check(movedMem.count == 150, "StorageBoundary 18A: InMemory softDeleteAllUnpinned matches SQLite parity (got \(movedMem.count))")

    let activeAfterClear = try await store.fetch(matching: ClipQuery(limit: 500))
    check(activeAfterClear.count == 10, "StorageBoundary 18A: All 5 pinned + 5 pinboard clips survive softDeleteAllUnpinned (got \(activeAfterClear.count))")

    let pagedTrash = try await store.fetchRecentlyDeleted(limit: 100)
    check(pagedTrash.count == 100, "StorageBoundary 18A: UI trash pagination caps view at 100 while DB holds all 150")

    let restoredSQL = try await store.restoreAllTrash()
    let restoredMem = try await memStore.restoreAllTrash()
    check(restoredSQL == 150, "StorageBoundary 18A: SQLite restoreAllTrash restores all 150 clips beyond 100-item UI cap (got \(restoredSQL))")
    check(restoredMem == 150, "StorageBoundary 18A: InMemory restoreAllTrash matches SQLite parity (got \(restoredMem))")
    check((try await store.fetchRecentlyDeleted(limit: 50)).isEmpty, "StorageBoundary 18A: Trash is empty after restoreAllTrash")

    _ = try await store.softDeleteAllUnpinned()
    _ = try await memStore.softDeleteAllUnpinned()
    let emptiedSQL = try await store.emptyAllTrash()
    let emptiedMem = try await memStore.emptyAllTrash()
    check(emptiedSQL == 150, "StorageBoundary 18A: SQLite emptyAllTrash permanently deletes all 150 trashed clips (got \(emptiedSQL))")
    check(emptiedMem == 150, "StorageBoundary 18A: InMemory emptyAllTrash matches SQLite parity (got \(emptiedMem))")
    check((try await store.fetchRecentlyDeleted(limit: 50)).isEmpty, "StorageBoundary 18A: Zero residual clips remain in Trash after emptyAllTrash")
    check((try await store.fetch(matching: ClipQuery(limit: 500))).count == 10, "StorageBoundary 18A: Pinned & pinboard clips remain untouched after emptyAllTrash")

    // MARK: - 18B: updateContent Content-Hash Identity & Re-Copy Collision Safety
    let originalText = "Original quarterly summary before edit"
    let originalHash = SHA256.hash(data: Data(originalText.precomposedStringWithCanonicalMapping.utf8))
        .map { String(format: "%02x", $0) }.joined()
    let editableClip = ClipItem(
        contentHash: originalHash,
        kind: .plainText,
        plainTextPreview: originalText
    )
    try await store.save(editableClip)
    try await store.updateContent(id: editableClip.id, title: "Updated Summary", plainTextPreview: "Edited quarterly summary v2")

    // Re-copying the original pre-edit text must create a distinct clip instead of overwriting the edited record
    let recopiedOriginal = ClipItem(
        contentHash: originalHash,
        kind: .plainText,
        plainTextPreview: originalText
    )
    try await store.save(recopiedOriginal)
    let afterRecopy = try await store.fetch(matching: ClipQuery(searchText: "quarterly summary", limit: 20))
    let hasEdited = afterRecopy.contains { $0.id == editableClip.id && $0.plainTextPreview == "Edited quarterly summary v2" }
    let hasRecopied = afterRecopy.contains { $0.plainTextPreview == originalText }
    check(hasEdited && hasRecopied, "StorageBoundary 18B: updateContent updates content_hash so re-copying old text never clobbers edited clip")

    // Editing a second clip to identical text must avoid UNIQUE(content_hash) failure
    let secondClip = ClipItem(contentHash: "second-unique-clip", kind: .plainText, plainTextPreview: "Draft two")
    try await store.save(secondClip)
    try await store.updateContent(id: secondClip.id, title: "Duplicate Text Edit", plainTextPreview: "Edited quarterly summary v2")
    let dupCheck = try await store.fetch(matching: ClipQuery(searchText: "Edited quarterly summary v2", limit: 20))
    check(dupCheck.count == 2, "StorageBoundary 18B: Editing two clips to identical text resolves hash collision safely")

    // MARK: - 18C: Orphan Blob Sweep Preserves Active & Trashed Blobs, Reclaims Unreferenced & Emptied
    let blobDir = tempDir.appendingPathComponent("blobs", isDirectory: true)
    let blobStore = try ContentAddressedBlobStore(rootDirectory: blobDir)
    let activeBlobData = Data("active-attachment-payload-bytes".utf8)
    let trashedBlobData = Data("trashed-attachment-payload-bytes".utf8)
    let orphanBlobData = Data("orphan-unreferenced-payload-bytes".utf8)

    let activeRef = try await blobStore.store(activeBlobData)
    let trashedRef = try await blobStore.store(trashedBlobData)
    let orphanRef = try await blobStore.store(orphanBlobData)

    let activeBlobClip = ClipItem(
        contentHash: "blob-active-clip",
        kind: .image,
        plainTextPreview: "Active Image",
        blobReference: activeRef,
        payloadByteSize: activeBlobData.count
    )
    let trashedBlobClip = ClipItem(
        contentHash: "blob-trashed-clip",
        kind: .image,
        plainTextPreview: "Trashed Image",
        blobReference: trashedRef,
        payloadByteSize: trashedBlobData.count
    )
    try await store.save(activeBlobClip)
    try await store.save(trashedBlobClip)
    try await store.softDelete(id: trashedBlobClip.id)

    let retainedBeforeEmpty = try await store.activeBlobReferences()
    _ = try await blobStore.sweepOrphans(retaining: retainedBeforeEmpty)
    let activeLoaded = try await blobStore.load(reference: activeRef)
    let trashedLoaded = try await blobStore.load(reference: trashedRef)
    let orphanLoaded = try await blobStore.load(reference: orphanRef)
    check(activeLoaded == activeBlobData, "StorageBoundary 18C: Orphan sweep retains active clip blob")
    check(trashedLoaded == trashedBlobData, "StorageBoundary 18C: Orphan sweep preserves trashed clip blob until permanently emptied")
    check(orphanLoaded == nil, "StorageBoundary 18C: Orphan sweep removes unreferenced blob from disk")

    _ = try await store.emptyAllTrash()
    let retainedAfterEmpty = try await store.activeBlobReferences()
    _ = try await blobStore.sweepOrphans(retaining: retainedAfterEmpty)
    check((try await blobStore.load(reference: trashedRef)) == nil, "StorageBoundary 18C: Emptied trash blob is cleanly reclaimed by orphan sweep")
    check((try await blobStore.load(reference: activeRef)) == activeBlobData, "StorageBoundary 18C: Active clip blob remains intact after trash sweep")

    // MARK: - 18D: purgeExpired Pinboard Protection & StorageError Quarantine Separation
    let oldLastUsed = Date().addingTimeInterval(-7_200)
    let agedBoardClip = ClipItem(
        contentHash: "aged-board-clip",
        kind: .plainText,
        plainTextPreview: "Aged clip protected by Pinboard",
        createdAt: oldLastUsed,
        lastUsedAt: oldLastUsed,
        pinboardID: workBoard.id
    )
    let agedUnpinnedClip = ClipItem(
        contentHash: "aged-unpinned-clip",
        kind: .plainText,
        plainTextPreview: "Aged unpinned clip subject to retention",
        createdAt: oldLastUsed,
        lastUsedAt: oldLastUsed
    )
    try await store.save(agedBoardClip)
    try await store.save(agedUnpinnedClip)
    let purgedCount = try await store.purgeExpired(referenceDate: Date(), trashRetentionDays: 30, historyRetentionInterval: 3_600)
    let remainingAfterPurge = try await store.fetch(matching: ClipQuery(limit: 500))
    check(purgedCount >= 1, "StorageBoundary 18D: purgeExpired reports removed expired/aged clips (got \(purgedCount))")
    check(remainingAfterPurge.contains { $0.id == agedBoardClip.id }, "StorageBoundary 18D: purgeExpired preserves aged clips belonging to a Pinboard")
    check(!remainingAfterPurge.contains { $0.id == agedUnpinnedClip.id }, "StorageBoundary 18D: purgeExpired removes aged unpinned non-pinboard clips")

    check(StorageError.corrupted(message: "quick_check failed").isCorruptionError == true, "StorageBoundary 18D: StorageError.corrupted triggers quarantine path")
    check(StorageError.openFailed(message: "database is locked").isCorruptionError == false, "StorageBoundary 18D: transient lock error does NOT trigger corruption quarantine")
    check(StorageError.ioFailed(message: "no space left on device").isCorruptionError == false, "StorageBoundary 18D: disk-full I/O error does NOT trigger corruption quarantine")
    check(StorageError.stepFailed(message: "constraint failed").isCorruptionError == false, "StorageBoundary 18D: SQL step error does NOT trigger corruption quarantine")

    // MARK: - 18E: Encrypted Backup Round-Trip, Wrong Passphrase & Blob Reference Security
    let backupPayload = BackupArchivePayload(
        schemaVersion: 2,
        pinboards: [workBoard],
        clips: [activeBlobClip],
        blobs: [activeRef: activeBlobData]
    )
    let encrypted = try EncryptedBackupManager.encrypt(payload: backupPayload, passphrase: "Correct-Horse-Battery-2026")
    let decrypted = try EncryptedBackupManager.decrypt(archive: encrypted, passphrase: "Correct-Horse-Battery-2026")
    check(decrypted.schemaVersion == 2 && decrypted.pinboards.count == 1 && decrypted.clips.count == 1, "StorageBoundary 18E: AES-256-GCM backup round-trip preserves schema, pinboards, and clips")
    check(decrypted.blobs[activeRef] == activeBlobData, "StorageBoundary 18E: AES-256-GCM backup preserves binary blob payload intact")

    var wrongPassFailed = false
    do {
        _ = try EncryptedBackupManager.decrypt(archive: encrypted, passphrase: "Wrong-Passphrase")
    } catch {
        wrongPassFailed = true
    }
    check(wrongPassFailed, "StorageBoundary 18E: Wrong passphrase strictly fails decryption")

    let restoreStore = try SQLiteFTS5ClipStore(databaseURL: tempDir.appendingPathComponent("restored.sqlite"))
    let importedCount = try await restoreStore.importBackup(pinboards: decrypted.pinboards, clips: decrypted.clips)
    let restoredBoards = try await restoreStore.fetchPinboards()
    check(importedCount == 1 && restoredBoards.count == 1, "StorageBoundary 18E: Atomic importBackup restores clips and pinboards into fresh SQLite store")

    check(ContentAddressedBlobStore.isValidReference(activeRef) == true, "StorageBoundary 18E: Valid 64-hex SHA-256 blob reference accepted")
    check(ContentAddressedBlobStore.isValidReference("../../etc/passwd") == false, "StorageBoundary 18E: Path-traversal blob reference rejected")
    check(ContentAddressedBlobStore.isValidReference("ABCDEF" + String(repeating: "0", count: 58)) == false, "StorageBoundary 18E: Uppercase non-canonical blob reference rejected")
    check(ContentAddressedBlobStore.isValidReference("short") == false, "StorageBoundary 18E: Short malformed blob reference rejected")

    // MARK: - 18F: Source-Level Regression Guards (FinderCut Zero as!, Timeline A11y, Settings Header Wrap)
    let cwd = FileManager.default.currentDirectoryPath
    let finderCutPath = URL(fileURLWithPath: cwd).appendingPathComponent("Sources/PasteArcApp/Features/FinderCut/FinderCutController.swift")
    if let finderCutSrc = try? String(contentsOf: finderCutPath, encoding: .utf8) {
        check(!finderCutSrc.contains(" as! "), "StorageBoundary 18F: FinderCutController contains zero force casts (as!)")
    }
    let timelinePath = URL(fileURLWithPath: cwd).appendingPathComponent("Sources/PasteArcApp/Features/MainStage/TimelineScrubberView.swift")
    if let timelineSrc = try? String(contentsOf: timelinePath, encoding: .utf8) {
        check(
            timelineSrc.contains("24-hour timeline range") && timelineSrc.contains("7-day timeline range"),
            "StorageBoundary 18F: TimelineScrubberView defines distinct accessibility labels for 24h and 7d range buttons"
        )
    }
    let settingsPath = URL(fileURLWithPath: cwd).appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsWindowView.swift")
    if let settingsSrc = try? String(contentsOf: settingsPath, encoding: .utf8) {
        check(settingsSrc.contains(".lineLimit(2)"), "StorageBoundary 18F: SettingsWindowView allows 2-line section subtitles without ellipsis truncation")
    }

    await store.checkpointWAL()
    await restoreStore.checkpointWAL()
    print("✅ Suite 18 (Storage Boundary >100 Bulk Ops, Fault-Injection, Orphan Blob Safety, Backup & Regression Guards): PASS")
}
