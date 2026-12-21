import Foundation
import Testing
@testable import CoreModels
@testable import StorageEngine

@Suite("SQLite FTS5 & Content-Addressed BlobStore Tests")
struct StorageEngineTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pastearc-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Deduplicates clips by SHA-256 hash while preserving pin state")
    func deduplicatesAndPreservesPin() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("test.sqlite"))
        let first = ClipItem(
            contentHash: "hash-dup-001",
            kind: .plainText,
            title: "My Important Note",
            plainTextPreview: "PasteArc offline engine",
            isPinned: true
        )
        try await store.save(first)

        let duplicate = ClipItem(
            contentHash: "hash-dup-001",
            kind: .plainText,
            plainTextPreview: "PasteArc offline engine",
            isPinned: false
        )
        try await store.save(duplicate)

        let fetched = try await store.fetch(matching: ClipQuery())
        #expect(fetched.count == 1)
        #expect(fetched.first?.isPinned == true)
        #expect(fetched.first?.title == "My Important Note")
    }

    @Test("FTS5 searches across preview, title, source app, and OCR text")
    func fts5FullTextSearch() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("fts.sqlite"))
        try await store.save(ClipItem(
            contentHash: "h1",
            kind: .image,
            plainTextPreview: "Image 1920x1080",
            sourceAppName: "Preview",
            ocrText: "Quarterly Anesthesia Curriculum Schedule"
        ))
        try await store.save(ClipItem(
            contentHash: "h2",
            kind: .code,
            plainTextPreview: "struct PasteArcEngine: Sendable {}",
            sourceAppName: "Xcode"
        ))

        let ocrHits = try await store.fetch(matching: ClipQuery(searchText: "Anesthesia"))
        #expect(ocrHits.count == 1)
        #expect(ocrHits.first?.contentHash == "h1")

        let codeHits = try await store.fetch(matching: ClipQuery(searchText: "PasteArcEngine"))
        #expect(codeHits.count == 1)
        #expect(codeHits.first?.contentHash == "h2")
    }

    @Test("Supports 30-day Recently Deleted trash and restore")
    func trashAndRestore() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("trash.sqlite"))
        let item = ClipItem(contentHash: "h-trash", kind: .plainText, plainTextPreview: "Temporary draft")
        try await store.save(item)

        try await store.softDelete(id: item.id)
        #expect(try await store.fetch(matching: ClipQuery()).isEmpty)
        #expect(try await store.fetchRecentlyDeleted(limit: 10).count == 1)

        try await store.restore(id: item.id)
        #expect(try await store.fetch(matching: ClipQuery()).count == 1)
    }

    @Test("BlobStore deduplicates binary payloads and Orphan GC removes unreferenced files")
    func blobDeduplicationAndOrphanGC() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let blobStore = try ContentAddressedBlobStore(rootDirectory: dir.appendingPathComponent("blobs"))
        let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("quota.sqlite"))

        let payloadA = Data(repeating: 0xAA, count: 4096)
        let payloadB = Data(repeating: 0xBB, count: 8192)

        let refA1 = try await blobStore.store(payloadA)
        let refA2 = try await blobStore.store(payloadA)
        let refB = try await blobStore.store(payloadB)

        #expect(refA1 == refA2)
        #expect(await blobStore.totalBytesOnDisk() == Int64(4096 + 8192))

        // Save older clip with refA and newer clip with refB; enforce maxUnpinnedItems = 1
        try await store.save(ClipItem(
            contentHash: refA1,
            kind: .image,
            plainTextPreview: "Older image",
            lastUsedAt: Date().addingTimeInterval(-100),
            blobReference: refA1,
            payloadByteSize: payloadA.count
        ))
        try await store.save(ClipItem(
            contentHash: refB,
            kind: .image,
            plainTextPreview: "Newer image",
            lastUsedAt: Date(),
            blobReference: refB,
            payloadByteSize: payloadB.count
        ))

        let evicted = try await store.enforceQuota(StorageQuota(maxUnpinnedItems: 1), blobStore: blobStore)
        #expect(evicted == 1)
        #expect(await blobStore.totalBytesOnDisk() == Int64(8192))
        #expect(try await blobStore.load(reference: refA1) == nil)
        #expect(try await blobStore.load(reference: refB) == payloadB)
    }

    @Test("FTS5 search remains ultra-fast (< 16ms ProMotion frame budget) across 10,000 stored items")
    func fts5StressPerformance() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("stress.sqlite"))
        for i in 0..<10_000 {
            let text = i == 7_331
                ? "UniquePasteArcNeedleToken for 120Hz millisecond FTS5 verification"
                : "Routine clipboard entry number \(i) from daily macOS workflow"
            try await store.save(ClipItem(
                contentHash: "stress-hash-\(i)",
                kind: .plainText,
                plainTextPreview: text,
                lastUsedAt: Date().addingTimeInterval(Double(i))
            ))
        }

        let start = ContinuousClock.now
        let matches = try await store.fetch(matching: ClipQuery(searchText: "UniquePasteArcNeedleToken"))
        let elapsed = ContinuousClock.now - start

        #expect(matches.count == 1)
        #expect(elapsed < .milliseconds(16))
    }

    @Test("EncryptedBackupManager encrypts with PBKDF2-HMAC-SHA256 + AES-256-GCM, preserves binary blobs, and rejects wrong passphrases")
    func encryptedBackupRoundTrip() throws {
        let board = Pinboard(name: "Work Snippets")
        let fakeImageBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let clip = ClipItem(
            contentHash: "bak-1",
            kind: .image,
            plainTextPreview: "Image 100×100",
            isPinned: true,
            pinboardID: board.id,
            blobReference: "sha256-img-1"
        )
        let payload = BackupArchivePayload(
            pinboards: [board],
            clips: [clip],
            blobs: ["sha256-img-1": fakeImageBytes]
        )

        let archive = try EncryptedBackupManager.encrypt(payload: payload, passphrase: "strong-offline-passphrase")
        #expect(archive.prefix(5) == Data("PARC2".utf8))
        let restored = try EncryptedBackupManager.decrypt(archive: archive, passphrase: "strong-offline-passphrase")

        #expect(restored.schemaVersion == 2)
        #expect(restored.pinboards.count == 1)
        #expect(restored.clips.first?.blobReference == "sha256-img-1")
        #expect(restored.blobs["sha256-img-1"] == fakeImageBytes)

        #expect(throws: EncryptedBackupError.authenticationFailed) {
            _ = try EncryptedBackupManager.decrypt(archive: archive, passphrase: "wrong-passphrase")
        }
    }

    @Test("Native bilingual FTS5 search matches Persian/Arabic variants, ZWNJ, and digits directly in SQLite")
    func bilingualFTS5SearchInSQLite() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("bilingual.sqlite"))
        try await store.save(ClipItem(
            contentHash: "fa-1",
            kind: .plainText,
            plainTextPreview: "من می‌خواهم کتاب ۱۲۳ را بخوانم",
            sourceAppName: "Notes"
        ))
        try await store.save(ClipItem(
            contentHash: "fa-2",
            kind: .plainText,
            plainTextPreview: "Hello world unrelated English clip",
            sourceAppName: "Safari"
        ))

        // Compact ZWNJ-less query ("میخواهم") matches "می‌خواهم"
        let zwnjHits = try await store.fetch(matching: ClipQuery(searchText: "میخواهم"))
        #expect(zwnjHits.count == 1)
        #expect(zwnjHits.first?.contentHash == "fa-1")

        // Arabic variants ("كتاب" with ك) + ASCII digits ("123") match Persian "کتاب ۱۲۳"
        let arabicDigitHits = try await store.fetch(matching: ClipQuery(searchText: "كتاب 123"))
        #expect(arabicDigitHits.count == 1)
        #expect(arabicDigitHits.first?.contentHash == "fa-1")
    }

    @Test("LocalDiagnosticLogger enforces rolling entry cap offline")
    func diagnosticLoggerRollingCap() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("diag.log")
        let logger = LocalDiagnosticLogger(logURL: logURL, maxEntries: 15)
        for i in 1...25 {
            await logger.log("Test", "Event \(i)")
        }
        let recent = await logger.recentEntries()
        #expect(recent.count == 15)
        #expect(recent.first?.contains("Event 11") == true)
        #expect(recent.last?.contains("Event 25") == true)
    }

    @Test("Pinboard drag-and-drop move, unassign to All, and restore-from-Trash update workspace counts accurately")
    func pinboardMoveUnassignAndCounts() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("pinboard-dnd.sqlite"))
        let boardA = Pinboard(name: "Prompts", accentToken: "arcBlue", symbolName: "bolt.fill", sortOrder: 0)
        let boardB = Pinboard(name: "SQL", accentToken: "arcPurple", symbolName: "bookmark.fill", sortOrder: 1)
        try await store.savePinboard(boardA)
        try await store.savePinboard(boardB)

        let clip = ClipItem(contentHash: "pb-dnd-1", kind: .code, plainTextPreview: "SELECT * FROM clips")
        try await store.save(clip)

        try await store.assignPinboard(clipID: clip.id, pinboardID: boardA.id)
        var stats = try await store.fetchWorkspaceStats(since: Date().addingTimeInterval(-3600))
        #expect(stats.pinboardCounts[boardA.id] == 1)
        #expect(stats.pinboardCounts[boardB.id] == nil)

        try await store.assignPinboard(clipID: clip.id, pinboardID: boardB.id)
        stats = try await store.fetchWorkspaceStats(since: Date().addingTimeInterval(-3600))
        #expect(stats.pinboardCounts[boardA.id] == nil)
        #expect(stats.pinboardCounts[boardB.id] == 1)
        #expect(try await store.fetch(matching: ClipQuery(pinboardID: boardA.id)).isEmpty)
        #expect(try await store.fetch(matching: ClipQuery(pinboardID: boardB.id)).count == 1)

        try await store.assignPinboard(clipID: clip.id, pinboardID: nil)
        stats = try await store.fetchWorkspaceStats(since: Date().addingTimeInterval(-3600))
        #expect(stats.pinboardCounts[boardB.id] == nil)
        #expect(try await store.fetch(matching: ClipQuery()).count == 1)

        try await store.softDelete(id: clip.id)
        #expect(try await store.fetchRecentlyDeleted(limit: 10).count == 1)
        try await store.restore(id: clip.id)
        try await store.assignPinboard(clipID: clip.id, pinboardID: boardA.id)
        #expect(try await store.fetch(matching: ClipQuery(pinboardID: boardA.id)).count == 1)
    }

    @Test("BlobStore rejects path-traversal and non-SHA256 blob references (PA-04)")
    func blobStoreRejectsUnsafeReferences() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let blobStore = try ContentAddressedBlobStore(rootDirectory: dir.appendingPathComponent("blobs"))
        let secretOutside = dir.appendingPathComponent("outside.txt")
        try Data("do-not-read".utf8).write(to: secretOutside)

        let maliciousRefs = [
            "../outside.txt",
            "../../etc/passwd",
            "/etc/passwd",
            "subdir/file",
            "not-a-sha256",
            String(repeating: "A", count: 64),
            String(repeating: "g", count: 64),
            String(repeating: "a", count: 63)
        ]

        for ref in maliciousRefs {
            #expect(ContentAddressedBlobStore.isValidReference(ref) == false)
            #expect(blobStore.safeBlobURL(for: ref) == nil)
            #expect(try await blobStore.load(reference: ref) == nil)
        }

        let validData = Data("safe-blob-payload".utf8)
        let validRef = try await blobStore.store(validData)
        #expect(ContentAddressedBlobStore.isValidReference(validRef) == true)
        #expect(blobStore.safeBlobURL(for: validRef) != nil)
        #expect(try await blobStore.load(reference: validRef) == validData)
    }

    @Test("updateOCRText rebuilds normalized_search_text without retaining stale OCR tokens (PA-10)")
    func updateOCRTextRebuildsSearchIndexCleanly() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("ocr-rebuild.sqlite"))
        let clip = ClipItem(
            contentHash: "ocr-rebuild-1",
            kind: .image,
            plainTextPreview: "Image 1200x800",
            sourceAppName: "Preview"
        )
        try await store.save(clip)

        try await store.updateOCRText(id: clip.id, ocrText: "OldObsoleteToken Alpha")
        #expect(try await store.fetch(matching: ClipQuery(searchText: "OldObsoleteToken")).count == 1)

        try await store.updateOCRText(id: clip.id, ocrText: "FreshUpdatedToken Beta")
        #expect(try await store.fetch(matching: ClipQuery(searchText: "FreshUpdatedToken")).count == 1)
        #expect(try await store.fetch(matching: ClipQuery(searchText: "OldObsoleteToken")).isEmpty)
        // Original source app metadata remains searchable
        #expect(try await store.fetch(matching: ClipQuery(searchText: "Preview")).count == 1)
    }

    @Test("importBackup commits pinboards and non-sensitive clips atomically while filtering secrets (PA-08)")
    func importBackupCommitsAtomically() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("backup-tx.sqlite"))
        let board = Pinboard(name: "Restored Board", accentToken: "arcBlue", symbolName: "star.fill", sortOrder: 0)
        let standardClip = ClipItem(
            contentHash: "bak-tx-1",
            kind: .plainText,
            plainTextPreview: "Restored standard note",
            pinboardID: board.id
        )
        let secretClip = ClipItem(
            contentHash: "bak-tx-secret",
            kind: .plainText,
            plainTextPreview: "sk_live_secret_should_never_import",
            sensitivity: .sensitiveSecret
        )

        let imported = try await store.importBackup(pinboards: [board], clips: [standardClip, secretClip])
        #expect(imported == 1)
        #expect(try await store.fetchPinboards().count == 1)
        let fetched = try await store.fetch(matching: ClipQuery())
        #expect(fetched.count == 1)
        #expect(fetched.first?.contentHash == "bak-tx-1")
    }

    @Test("Storage files enforce strict owner-only 0600 POSIX permissions (PA-07)")
    func storageFilesEnforceOwnerOnlyPermissions() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("secure.sqlite")
        _ = try SQLiteFTS5ClipStore(databaseURL: dbURL)
        let dbAttrs = try FileManager.default.attributesOfItem(atPath: dbURL.path)
        let dbPerms = (dbAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(dbPerms == 0o600)

        let blobStore = try ContentAddressedBlobStore(rootDirectory: dir.appendingPathComponent("blobs"))
        let ref = try await blobStore.store(Data("owner-only-blob".utf8))
        let blobURL = try #require(blobStore.safeBlobURL(for: ref))
        let blobAttrs = try FileManager.default.attributesOfItem(atPath: blobURL.path)
        let blobPerms = (blobAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(blobPerms == 0o600)
    }
}
