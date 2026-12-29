import CryptoKit
import Foundation
import SQLite3
import CoreModels

/// Production actor-isolated SQLite + FTS5 clip store with WAL, 4 MB cache cap,
/// 30-day Recently Deleted trash, disk quota enforcement, and Orphan GC.
public actor SQLiteFTS5ClipStore: ClipStoring {
    private static let selectColumns = """
        c.id, c.content_hash, c.kind, c.title, c.plain_text_preview,
        c.character_count, c.source_bundle_id, c.source_app_name,
        c.created_at, c.last_used_at, c.is_pinned, c.pinboard_id,
        c.sensitivity, c.expires_at, c.deleted_at, c.blob_reference,
        c.payload_uti, c.payload_byte_size, c.file_urls_json, c.ocr_text
    """

    private let db: SQLiteConnection
    private var isWriteLocked = false
    private var writeWaiters: [CheckedContinuation<Void, Never>] = []
    public nonisolated let didRecoverFromCorruption: Bool
    public nonisolated let quarantinedCorruptPath: String?

    public init(databaseURL: URL) throws {
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        do {
            let connection = try SQLiteConnection(path: databaseURL.path)
            try connection.verifyQuickIntegrity()
            try SQLiteSchemaMigrator.migrate(connection)
            self.db = connection
            self.didRecoverFromCorruption = false
            self.quarantinedCorruptPath = nil
        } catch let storageError as StorageError where storageError.isCorruptionError {
            // Self-healing quarantine ONLY for genuine SQLite corruption (never for transient lock/env/migration errors):
            // preserve corrupted DB + WAL/SHM for forensic recovery, then initialize a fresh healthy database.
            let quarantined = try Self.quarantineCorruptedDatabase(at: databaseURL)
            let freshConnection = try SQLiteConnection(path: databaseURL.path)
            try freshConnection.verifyQuickIntegrity()
            try SQLiteSchemaMigrator.migrate(freshConnection)
            self.db = freshConnection
            self.didRecoverFromCorruption = true
            self.quarantinedCorruptPath = quarantined
        }
    }

    /// Non-reentrant FIFO write serializer enforced at the storage boundary.
    /// Guarantees every mutation, multi-step transaction, and quota sweep executes in strict arrival order
    /// without interleaving across actor suspension points.
    private func withSerializedWrite<T>(_ body: () async throws -> T) async throws -> T {
        if isWriteLocked {
            await withCheckedContinuation { continuation in
                writeWaiters.append(continuation)
            }
        }
        isWriteLocked = true
        defer {
            if !writeWaiters.isEmpty {
                let next = writeWaiters.removeFirst()
                next.resume()
            } else {
                isWriteLocked = false
            }
        }
        return try await body()
    }

    public func drainWrites() async {
        try? await withSerializedWrite {}
    }

    public func checkpointWAL() async {
        try? await withSerializedWrite {
            db.checkpointWAL()
        }
    }

    /// Checkpoints WAL and closes the underlying SQLite handle so subsequent `checkpointWAL()` calls
    /// (e.g. during `applicationWillTerminate`) become no-ops and never recreate `-wal`/`-shm` after erase.
    public func close() async {
        try? await withSerializedWrite {
            db.close()
        }
    }

    private static func quarantineCorruptedDatabase(at databaseURL: URL) throws -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: databaseURL.path) else { return nil }
        let stamp = Int(Date().timeIntervalSince1970)
        let baseName = databaseURL.deletingPathExtension().lastPathComponent
        let ext = databaseURL.pathExtension.isEmpty ? "sqlite" : databaseURL.pathExtension
        let parent = databaseURL.deletingLastPathComponent()
        let quarantineURL = parent.appendingPathComponent("\(baseName).corrupt.\(stamp).\(ext)")

        try fm.moveItem(atPath: databaseURL.path, toPath: quarantineURL.path)
        for suffix in ["-wal", "-shm"] {
            let src = databaseURL.path + suffix
            let dst = quarantineURL.path + suffix
            if fm.fileExists(atPath: src) {
                try? fm.moveItem(atPath: src, toPath: dst)
            }
        }
        return quarantineURL.path
    }

    public func save(_ item: ClipItem) async throws {
        try await withSerializedWrite {
            try saveUnlocked(item)
        }
    }

    private func saveUnlocked(_ item: ClipItem) throws {
        let normalizedSearch = SQLiteSchemaMigrator.buildNormalizedSearchText(
            title: item.title,
            preview: item.plainTextPreview,
            sourceAppName: item.sourceAppName,
            ocrText: item.ocrText,
            kind: item.kind
        )
        let sql = """
        INSERT INTO clips (
            id, content_hash, kind, title, plain_text_preview, character_count,
            source_bundle_id, source_app_name, created_at, last_used_at,
            is_pinned, pinboard_id, sensitivity, expires_at, deleted_at,
            blob_reference, payload_uti, payload_byte_size, file_urls_json, ocr_text,
            normalized_search_text
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21)
        ON CONFLICT(content_hash) DO UPDATE SET
            last_used_at = excluded.last_used_at,
            deleted_at = NULL,
            is_pinned = MAX(clips.is_pinned, excluded.is_pinned),
            pinboard_id = COALESCE(clips.pinboard_id, excluded.pinboard_id),
            title = COALESCE(clips.title, excluded.title),
            ocr_text = COALESCE(excluded.ocr_text, clips.ocr_text),
            normalized_search_text = CASE
                WHEN length(excluded.normalized_search_text) >= length(clips.normalized_search_text)
                THEN excluded.normalized_search_text
                ELSE clips.normalized_search_text
            END;
        """
        let stmt = try db.prepare(sql)
        defer { sqlite3_finalize(stmt) }

        SQLiteClipRowMapper.bindText(stmt, index: 1, value: item.id.uuidString)
        SQLiteClipRowMapper.bindText(stmt, index: 2, value: item.contentHash)
        SQLiteClipRowMapper.bindText(stmt, index: 3, value: item.kind.rawValue)
        SQLiteClipRowMapper.bindText(stmt, index: 4, value: item.title)
        SQLiteClipRowMapper.bindText(stmt, index: 5, value: item.plainTextPreview)
        sqlite3_bind_int64(stmt, 6, Int64(item.characterCount))
        SQLiteClipRowMapper.bindText(stmt, index: 7, value: item.sourceBundleID)
        SQLiteClipRowMapper.bindText(stmt, index: 8, value: item.sourceAppName)
        sqlite3_bind_double(stmt, 9, item.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 10, item.lastUsedAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 11, item.isPinned ? 1 : 0)
        SQLiteClipRowMapper.bindText(stmt, index: 12, value: item.pinboardID?.uuidString)
        SQLiteClipRowMapper.bindText(stmt, index: 13, value: item.sensitivity.rawValue)
        SQLiteClipRowMapper.bindDouble(stmt, index: 14, value: item.expiresAt?.timeIntervalSince1970)
        SQLiteClipRowMapper.bindDouble(stmt, index: 15, value: item.deletedAt?.timeIntervalSince1970)
        SQLiteClipRowMapper.bindText(stmt, index: 16, value: item.blobReference)
        SQLiteClipRowMapper.bindText(stmt, index: 17, value: item.payloadUTI)
        sqlite3_bind_int64(stmt, 18, Int64(item.payloadByteSize))
        SQLiteClipRowMapper.bindText(stmt, index: 19, value: SQLiteClipRowMapper.encodeStringArray(item.fileURLStrings))
        SQLiteClipRowMapper.bindText(stmt, index: 20, value: item.ocrText)
        SQLiteClipRowMapper.bindText(stmt, index: 21, value: normalizedSearch)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw StorageError.stepFailed(message: db.lastErrorMessage())
        }
    }

    public func fetch(matching query: ClipQuery) async throws -> [ClipItem] {
        let trimmed = query.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let (langFilter, remainingSearch) = SearchTextNormalizer.extractLanguageFilter(from: trimmed)
        let normalizedQuery = SearchTextNormalizer.normalize(remainingSearch)
        let compactQuery = normalizedQuery.replacingOccurrences(of: " ", with: "")
        let usesSearch = !normalizedQuery.isEmpty
        let ftsQuery = usesSearch ? SQLiteClipRowMapper.buildFTSQuery(from: normalizedQuery) : nil

        do {
            return try executeFetch(
                query: query,
                langFilter: langFilter,
                normalizedQuery: normalizedQuery,
                compactQuery: compactQuery,
                ftsQuery: ftsQuery
            )
        } catch {
            // If FTS5 MATCH ever rejects an exotic token sequence, retry cleanly with escaped LIKE only
            if ftsQuery != nil {
                return try executeFetch(
                    query: query,
                    langFilter: langFilter,
                    normalizedQuery: normalizedQuery,
                    compactQuery: compactQuery,
                    ftsQuery: nil
                )
            }
            throw error
        }
    }

    private func executeFetch(
        query: ClipQuery,
        langFilter: String?,
        normalizedQuery: String,
        compactQuery: String,
        ftsQuery: String?
    ) throws -> [ClipItem] {
        let usesSearch = !normalizedQuery.isEmpty
        let usesCompactLike = usesSearch && compactQuery != normalizedQuery && !compactQuery.isEmpty
        let trimmedAppName = query.sourceAppName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAppNameFilter = (trimmedAppName?.isEmpty == false)

        var sql = "SELECT \(Self.selectColumns) FROM clips c "

        var conditions = ["c.deleted_at IS NULL", "(c.expires_at IS NULL OR c.expires_at > ?1)"]
        if langFilter != nil {
            conditions.append("c.normalized_search_text LIKE ?11 ESCAPE '\\'")
        }
        if usesSearch {
            // Native multilingual FTS5 (when indexable tokens exist) + escaped pre-normalized substring LIKE
            var searchBranches: [String] = []
            if ftsQuery != nil {
                searchBranches.append("c.rowid IN (SELECT rowid FROM clips_fts WHERE clips_fts MATCH ?2)")
            }
            searchBranches.append("c.normalized_search_text LIKE ?9 ESCAPE '\\'")
            if usesCompactLike {
                searchBranches.append("c.normalized_search_text LIKE ?10 ESCAPE '\\'")
            }
            conditions.append("(\(searchBranches.joined(separator: " OR ")))")
        }
        if query.pinnedOnly { conditions.append("c.is_pinned = 1") }
        if query.kindFilter != nil { conditions.append("c.kind = ?3") }
        if query.pinboardID != nil { conditions.append("c.pinboard_id = ?4") }
        if query.sourceBundleID != nil { conditions.append("c.source_bundle_id = ?5") }
        if hasAppNameFilter { conditions.append("c.source_app_name = ?12 COLLATE NOCASE") }
        if query.hasOCROnly { conditions.append("c.ocr_text IS NOT NULL AND c.ocr_text != ''") }
        if query.createdAfter != nil { conditions.append("c.created_at >= ?7") }
        if query.createdBefore != nil { conditions.append("c.created_at <= ?8") }

        sql += "WHERE \(conditions.joined(separator: " AND ")) "
        // Pure chronological recency; when Time Machine scrubbing (createdBefore != nil), order by created_at DESC
        // so visible clips align 1:1 with the Timeline histogram and cutoff timestamp.
        if query.createdBefore != nil {
            sql += "ORDER BY c.created_at DESC LIMIT ?6;"
        } else {
            sql += "ORDER BY c.last_used_at DESC LIMIT ?6;"
        }

        let stmt = try db.prepare(sql)
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
        if let langFilter {
            let escapedLang = SQLiteClipRowMapper.escapeLikePattern("__lang_\(langFilter)")
            SQLiteClipRowMapper.bindText(stmt, index: 11, value: "%\(escapedLang)%")
        }
        if usesSearch {
            if let ftsQuery {
                SQLiteClipRowMapper.bindText(stmt, index: 2, value: ftsQuery)
            }
            let escapedNormalized = SQLiteClipRowMapper.escapeLikePattern(normalizedQuery)
            SQLiteClipRowMapper.bindText(stmt, index: 9, value: "%\(escapedNormalized)%")
            if usesCompactLike {
                let escapedCompact = SQLiteClipRowMapper.escapeLikePattern(compactQuery)
                SQLiteClipRowMapper.bindText(stmt, index: 10, value: "%\(escapedCompact)%")
            }
        }
        if let kind = query.kindFilter {
            SQLiteClipRowMapper.bindText(stmt, index: 3, value: kind.rawValue)
        }
        if let pinboardID = query.pinboardID {
            SQLiteClipRowMapper.bindText(stmt, index: 4, value: pinboardID.uuidString)
        }
        if let bundleID = query.sourceBundleID {
            SQLiteClipRowMapper.bindText(stmt, index: 5, value: bundleID)
        }
        if let appName = trimmedAppName, !appName.isEmpty {
            SQLiteClipRowMapper.bindText(stmt, index: 12, value: appName)
        }
        sqlite3_bind_int64(stmt, 6, Int64(query.limit))
        if let after = query.createdAfter {
            sqlite3_bind_double(stmt, 7, after.timeIntervalSince1970)
        }
        if let before = query.createdBefore {
            sqlite3_bind_double(stmt, 8, before.timeIntervalSince1970)
        }

        var results: [ClipItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = SQLiteClipRowMapper.decodeClip(stmt) {
                results.append(item)
            }
        }
        return results
    }

    public func fetchRecentlyDeleted(limit: Int = 100) async throws -> [ClipItem] {
        let sql = "SELECT \(Self.selectColumns) FROM clips c WHERE c.deleted_at IS NOT NULL ORDER BY c.deleted_at DESC LIMIT ?1;"
        let stmt = try db.prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(limit))

        var results: [ClipItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = SQLiteClipRowMapper.decodeClip(stmt) {
                results.append(item)
            }
        }
        return results
    }

    public func updateContent(id: UUID, title: String?, plainTextPreview: String, kind: ClipContentKind? = nil) async throws {
        try await withSerializedWrite {
            var existingSourceApp: String?
            var existingOCR: String?
            var existingKind: ClipContentKind = .plainText
            let metaStmt = try db.prepare("SELECT source_app_name, ocr_text, kind FROM clips WHERE id = ?1 LIMIT 1;")
            defer { sqlite3_finalize(metaStmt) }
            SQLiteClipRowMapper.bindText(metaStmt, index: 1, value: id.uuidString)
            if sqlite3_step(metaStmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(metaStmt, 0) { existingSourceApp = String(cString: c) }
                if let c = sqlite3_column_text(metaStmt, 1) { existingOCR = String(cString: c) }
                if let c = sqlite3_column_text(metaStmt, 2), let parsed = ClipContentKind(rawValue: String(cString: c)) {
                    existingKind = parsed
                }
            }

            let resolvedKind = kind ?? (existingKind == .richText ? .plainText : existingKind)
            let normalizedSearch = SQLiteSchemaMigrator.buildNormalizedSearchText(
                title: title,
                preview: plainTextPreview,
                sourceAppName: existingSourceApp,
                ocrText: existingOCR,
                kind: resolvedKind
            )
            // Recompute canonical content_hash so re-copying the old pre-edit text never collides with this edited clip.
            let canonical = plainTextPreview.precomposedStringWithCanonicalMapping
            let baseHash = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
            var resolvedHash = baseHash
            let collideStmt = try db.prepare("SELECT 1 FROM clips WHERE content_hash = ?1 AND id != ?2 LIMIT 1;")
            defer { sqlite3_finalize(collideStmt) }
            SQLiteClipRowMapper.bindText(collideStmt, index: 1, value: baseHash)
            SQLiteClipRowMapper.bindText(collideStmt, index: 2, value: id.uuidString)
            if sqlite3_step(collideStmt) == SQLITE_ROW {
                resolvedHash = "\(baseHash)-edit-\(id.uuidString.prefix(8))"
            }

            // Clear stale RTF/HTML/oversized blob_reference so pasting after Quick Edit always pastes the edited text.
            let sql = """
            UPDATE clips
            SET title = ?1,
                plain_text_preview = ?2,
                character_count = ?3,
                payload_byte_size = ?4,
                last_used_at = ?5,
                blob_reference = NULL,
                payload_uti = 'public.utf8-plain-text',
                kind = COALESCE(?8, CASE WHEN kind = 'richText' THEN 'plainText' ELSE kind END),
                normalized_search_text = ?7,
                content_hash = ?9
            WHERE id = ?6;
            """
            let stmt = try db.prepare(sql)
            defer { sqlite3_finalize(stmt) }
            SQLiteClipRowMapper.bindText(stmt, index: 1, value: title)
            SQLiteClipRowMapper.bindText(stmt, index: 2, value: plainTextPreview)
            sqlite3_bind_int64(stmt, 3, Int64(plainTextPreview.count))
            sqlite3_bind_int64(stmt, 4, Int64(plainTextPreview.utf8.count))
            sqlite3_bind_double(stmt, 5, Date().timeIntervalSince1970)
            SQLiteClipRowMapper.bindText(stmt, index: 6, value: id.uuidString)
            SQLiteClipRowMapper.bindText(stmt, index: 7, value: normalizedSearch)
            SQLiteClipRowMapper.bindText(stmt, index: 8, value: kind?.rawValue)
            SQLiteClipRowMapper.bindText(stmt, index: 9, value: resolvedHash)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StorageError.stepFailed(message: db.lastErrorMessage())
            }
        }
    }

    public func touchLastUsed(id: UUID) async throws {
        try await withSerializedWrite {
            let stmt = try db.prepare("UPDATE clips SET last_used_at = ?1 WHERE id = ?2;")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            SQLiteClipRowMapper.bindText(stmt, index: 2, value: id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StorageError.stepFailed(message: db.lastErrorMessage())
            }
        }
    }

    public func fetchStorageSummary() async throws -> StorageUsageSummary {
        let sql = """
        SELECT COALESCE(SUM(CASE WHEN deleted_at IS NULL THEN 1 ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN deleted_at IS NULL AND kind = 'image' THEN 1 ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN deleted_at IS NULL AND is_pinned = 1 THEN 1 ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN deleted_at IS NULL AND is_pinned = 0 AND pinboard_id IS NULL THEN 1 ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN deleted_at IS NULL THEN payload_byte_size ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN deleted_at IS NOT NULL THEN 1 ELSE 0 END), 0)
        FROM clips;
        """
        let stmt = try db.prepare(sql)
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return StorageUsageSummary(
                totalClips: Int(sqlite3_column_int64(stmt, 0)),
                imageClips: Int(sqlite3_column_int64(stmt, 1)),
                pinnedClips: Int(sqlite3_column_int64(stmt, 2)),
                clearableUnpinnedClips: Int(sqlite3_column_int64(stmt, 3)),
                trashClips: Int(sqlite3_column_int64(stmt, 5)),
                totalPayloadBytes: sqlite3_column_int64(stmt, 4)
            )
        }
        return StorageUsageSummary(totalClips: 0, imageClips: 0, pinnedClips: 0, clearableUnpinnedClips: 0, trashClips: 0, totalPayloadBytes: 0)
    }

    public func fetchDistinctSourceApps() async throws -> [String] {
        let stmt = try db.prepare("""
            SELECT DISTINCT source_app_name FROM clips
            WHERE deleted_at IS NULL AND source_app_name IS NOT NULL AND source_app_name != ''
            ORDER BY source_app_name COLLATE NOCASE ASC;
            """)
        defer { sqlite3_finalize(stmt) }
        var apps: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                apps.append(String(cString: cStr))
            }
        }
        return apps
    }

    public func fetchWorkspaceStats(since: Date) async throws -> WorkspaceClipStats {
        var dates: [Date] = []
        let dateStmt = try db.prepare("SELECT created_at FROM clips WHERE deleted_at IS NULL AND created_at >= ?1;")
        defer { sqlite3_finalize(dateStmt) }
        sqlite3_bind_double(dateStmt, 1, since.timeIntervalSince1970)
        while sqlite3_step(dateStmt) == SQLITE_ROW {
            dates.append(Date(timeIntervalSince1970: sqlite3_column_double(dateStmt, 0)))
        }

        var counts: [UUID: Int] = [:]
        let countStmt = try db.prepare("SELECT pinboard_id, COUNT(*) FROM clips WHERE deleted_at IS NULL AND pinboard_id IS NOT NULL GROUP BY pinboard_id;")
        defer { sqlite3_finalize(countStmt) }
        while sqlite3_step(countStmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(countStmt, 0),
               let uuid = UUID(uuidString: String(cString: cStr)) {
                counts[uuid] = Int(sqlite3_column_int64(countStmt, 1))
            }
        }
        return WorkspaceClipStats(timelineDates: dates, pinboardCounts: counts)
    }

    public func togglePin(id: UUID) async throws {
        try await withSerializedWrite {
            try runUpdate("UPDATE clips SET is_pinned = CASE WHEN is_pinned = 1 THEN 0 ELSE 1 END WHERE id = ?1;", id: id)
        }
    }

    public func assignPinboard(clipID: UUID, pinboardID: UUID?) async throws {
        try await withSerializedWrite {
            let stmt = try db.prepare("UPDATE clips SET pinboard_id = ?1 WHERE id = ?2;")
            defer { sqlite3_finalize(stmt) }
            SQLiteClipRowMapper.bindText(stmt, index: 1, value: pinboardID?.uuidString)
            SQLiteClipRowMapper.bindText(stmt, index: 2, value: clipID.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StorageError.stepFailed(message: db.lastErrorMessage())
            }
        }
    }

    public func updateOCRText(id: UUID, ocrText: String) async throws {
        try await withSerializedWrite {
            var title: String?
            var preview = ""
            var sourceAppName: String?
            var kind: ClipContentKind = .image

            let readStmt = try db.prepare("SELECT title, plain_text_preview, source_app_name, kind FROM clips WHERE id = ?1 LIMIT 1;")
            defer { sqlite3_finalize(readStmt) }
            SQLiteClipRowMapper.bindText(readStmt, index: 1, value: id.uuidString)
            guard sqlite3_step(readStmt) == SQLITE_ROW else { return }
            if let c = sqlite3_column_text(readStmt, 0) { title = String(cString: c) }
            if let c = sqlite3_column_text(readStmt, 1) { preview = String(cString: c) }
            if let c = sqlite3_column_text(readStmt, 2) { sourceAppName = String(cString: c) }
            if let c = sqlite3_column_text(readStmt, 3), let parsed = ClipContentKind(rawValue: String(cString: c)) {
                kind = parsed
            }

            let rebuiltSearch = SQLiteSchemaMigrator.buildNormalizedSearchText(
                title: title,
                preview: preview,
                sourceAppName: sourceAppName,
                ocrText: ocrText,
                kind: kind
            )
            let stmt = try db.prepare("""
                UPDATE clips
                SET ocr_text = ?1,
                    normalized_search_text = ?3
                WHERE id = ?2;
                """)
            defer { sqlite3_finalize(stmt) }
            SQLiteClipRowMapper.bindText(stmt, index: 1, value: ocrText)
            SQLiteClipRowMapper.bindText(stmt, index: 2, value: id.uuidString)
            SQLiteClipRowMapper.bindText(stmt, index: 3, value: rebuiltSearch)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StorageError.stepFailed(message: db.lastErrorMessage())
            }
        }
    }

    public func softDelete(id: UUID) async throws {
        try await withSerializedWrite {
            let stmt = try db.prepare("UPDATE clips SET deleted_at = ?1 WHERE id = ?2;")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            SQLiteClipRowMapper.bindText(stmt, index: 2, value: id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StorageError.stepFailed(message: db.lastErrorMessage())
            }
        }
    }

    public func softDeleteAllUnpinned() async throws -> [ClipItem] {
        try await withSerializedWrite {
            try db.execute("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let selectSQL = "SELECT \(Self.selectColumns) FROM clips c WHERE c.deleted_at IS NULL AND c.is_pinned = 0 AND c.pinboard_id IS NULL ORDER BY c.last_used_at DESC;"
                let selStmt = try db.prepare(selectSQL)
                defer { sqlite3_finalize(selStmt) }
                var moved: [ClipItem] = []
                while sqlite3_step(selStmt) == SQLITE_ROW {
                    if let item = SQLiteClipRowMapper.decodeClip(selStmt) {
                        moved.append(item)
                    }
                }
                if !moved.isEmpty {
                    let updStmt = try db.prepare("UPDATE clips SET deleted_at = ?1 WHERE deleted_at IS NULL AND is_pinned = 0 AND pinboard_id IS NULL;")
                    defer { sqlite3_finalize(updStmt) }
                    sqlite3_bind_double(updStmt, 1, Date().timeIntervalSince1970)
                    guard sqlite3_step(updStmt) == SQLITE_DONE else {
                        throw StorageError.stepFailed(message: db.lastErrorMessage())
                    }
                }
                try db.execute("COMMIT;")
                return moved
            } catch {
                try? db.execute("ROLLBACK;")
                throw error
            }
        }
    }

    public func restore(id: UUID) async throws {
        try await withSerializedWrite {
            try runUpdate("UPDATE clips SET deleted_at = NULL WHERE id = ?1;", id: id)
        }
    }

    public func restoreAllTrash() async throws -> Int {
        try await withSerializedWrite {
            let stmt = try db.prepare("UPDATE clips SET deleted_at = NULL WHERE deleted_at IS NOT NULL;")
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StorageError.stepFailed(message: db.lastErrorMessage())
            }
            return db.changesCount()
        }
    }

    public func delete(id: UUID) async throws {
        try await withSerializedWrite {
            try runUpdate("DELETE FROM clips WHERE id = ?1;", id: id)
        }
    }

    public func emptyAllTrash() async throws -> Int {
        try await emptyAllTrashReturningIDs().count
    }

    public func emptyAllTrashReturningIDs() async throws -> [UUID] {
        try await withSerializedWrite {
            try db.execute("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let selStmt = try db.prepare("SELECT id FROM clips WHERE deleted_at IS NOT NULL;")
                defer { sqlite3_finalize(selStmt) }
                var removedIDs: [UUID] = []
                while sqlite3_step(selStmt) == SQLITE_ROW {
                    if let cStr = sqlite3_column_text(selStmt, 0), let uuid = UUID(uuidString: String(cString: cStr)) {
                        removedIDs.append(uuid)
                    }
                }
                if !removedIDs.isEmpty {
                    let delStmt = try db.prepare("DELETE FROM clips WHERE deleted_at IS NOT NULL;")
                    defer { sqlite3_finalize(delStmt) }
                    guard sqlite3_step(delStmt) == SQLITE_DONE else {
                        throw StorageError.stepFailed(message: db.lastErrorMessage())
                    }
                }
                try db.execute("COMMIT;")
                return removedIDs
            } catch {
                try? db.execute("ROLLBACK;")
                throw error
            }
        }
    }

    public func purgeExpired(
        referenceDate: Date = Date(),
        trashRetentionDays: Int = 30,
        historyRetentionInterval: TimeInterval? = nil
    ) async throws -> Int {
        try await purgeExpiredReturningIDs(
            referenceDate: referenceDate,
            trashRetentionDays: trashRetentionDays,
            historyRetentionInterval: historyRetentionInterval
        ).count
    }

    public func purgeExpiredReturningIDs(
        referenceDate: Date = Date(),
        trashRetentionDays: Int = 30,
        historyRetentionInterval: TimeInterval? = nil
    ) async throws -> [UUID] {
        try await withSerializedWrite {
            try db.execute("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let trashCutoff = referenceDate.addingTimeInterval(-TimeInterval(trashRetentionDays) * 86_400)
                var removedIDs: [UUID] = []

                let selectExpiredSQL = """
                SELECT id FROM clips
                WHERE (deleted_at IS NOT NULL AND deleted_at <= ?1)
                   OR (expires_at IS NOT NULL AND expires_at <= ?2 AND is_pinned = 0 AND pinboard_id IS NULL);
                """
                let selStmt = try db.prepare(selectExpiredSQL)
                defer { sqlite3_finalize(selStmt) }
                sqlite3_bind_double(selStmt, 1, trashCutoff.timeIntervalSince1970)
                sqlite3_bind_double(selStmt, 2, referenceDate.timeIntervalSince1970)
                while sqlite3_step(selStmt) == SQLITE_ROW {
                    if let cStr = sqlite3_column_text(selStmt, 0), let uuid = UUID(uuidString: String(cString: cStr)) {
                        removedIDs.append(uuid)
                    }
                }

                let delExpiredSQL = """
                DELETE FROM clips
                WHERE (deleted_at IS NOT NULL AND deleted_at <= ?1)
                   OR (expires_at IS NOT NULL AND expires_at <= ?2 AND is_pinned = 0 AND pinboard_id IS NULL);
                """
                let delStmt = try db.prepare(delExpiredSQL)
                defer { sqlite3_finalize(delStmt) }
                sqlite3_bind_double(delStmt, 1, trashCutoff.timeIntervalSince1970)
                sqlite3_bind_double(delStmt, 2, referenceDate.timeIntervalSince1970)
                guard sqlite3_step(delStmt) == SQLITE_DONE else {
                    throw StorageError.stepFailed(message: db.lastErrorMessage())
                }

                if let retention = historyRetentionInterval, retention > 0 {
                    let historyCutoff = referenceDate.addingTimeInterval(-retention)
                    let selRetStmt = try db.prepare("""
                        SELECT id FROM clips
                        WHERE deleted_at IS NULL
                          AND is_pinned = 0
                          AND pinboard_id IS NULL
                          AND last_used_at < ?1;
                        """)
                    defer { sqlite3_finalize(selRetStmt) }
                    sqlite3_bind_double(selRetStmt, 1, historyCutoff.timeIntervalSince1970)
                    while sqlite3_step(selRetStmt) == SQLITE_ROW {
                        if let cStr = sqlite3_column_text(selRetStmt, 0), let uuid = UUID(uuidString: String(cString: cStr)) {
                            removedIDs.append(uuid)
                        }
                    }

                    let retStmt = try db.prepare("""
                        DELETE FROM clips
                        WHERE deleted_at IS NULL
                          AND is_pinned = 0
                          AND pinboard_id IS NULL
                          AND last_used_at < ?1;
                        """)
                    defer { sqlite3_finalize(retStmt) }
                    sqlite3_bind_double(retStmt, 1, historyCutoff.timeIntervalSince1970)
                    guard sqlite3_step(retStmt) == SQLITE_DONE else {
                        throw StorageError.stepFailed(message: db.lastErrorMessage())
                    }
                }

                try db.execute("COMMIT;")
                return removedIDs
            } catch {
                try? db.execute("ROLLBACK;")
                throw error
            }
        }
    }

    public func activeBlobReferences() async throws -> Set<String> {
        let stmt = try db.prepare("SELECT DISTINCT blob_reference FROM clips WHERE blob_reference IS NOT NULL;")
        defer { sqlite3_finalize(stmt) }
        var refs: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                refs.insert(String(cString: cStr))
            }
        }
        return refs
    }

    @discardableResult
    public func enforceQuota(_ quota: StorageQuota, blobStore: ContentAddressedBlobStore?) async throws -> Int {
        try await enforceQuotaReturningIDs(quota, blobStore: blobStore, protectedBlobReferences: []).count
    }

    @discardableResult
    public func enforceQuotaReturningIDs(
        _ quota: StorageQuota,
        blobStore: ContentAddressedBlobStore?,
        protectedBlobReferences: Set<String> = []
    ) async throws -> [UUID] {
        try await withSerializedWrite {
            // Fast O(1) aggregate pre-check: avoid full-table sorting/scanning on 99%+ of copies
            // when both unpinned clip count and total payload bytes are well within quota.
            let statsSQL = """
            SELECT COUNT(*), COALESCE(SUM(payload_byte_size), 0)
            FROM clips
            WHERE is_pinned = 0 AND pinboard_id IS NULL AND deleted_at IS NULL;
            """
            let statsStmt = try db.prepare(statsSQL)
            defer { sqlite3_finalize(statsStmt) }
            var unpinnedCount: Int64 = 0
            var unpinnedBytes: Int64 = 0
            if sqlite3_step(statsStmt) == SQLITE_ROW {
                unpinnedCount = sqlite3_column_int64(statsStmt, 0)
                unpinnedBytes = sqlite3_column_int64(statsStmt, 1)
            }
            let exceedsCount = unpinnedCount > Int64(quota.maxUnpinnedItems)
            let exceedsBytes = quota.maxBytes > 0 && unpinnedBytes > quota.maxBytes
            guard exceedsCount || exceedsBytes else {
                return []
            }

            var evictedIDs: [UUID] = []

            if exceedsCount {
                let selCountSQL = """
                SELECT id FROM clips
                WHERE is_pinned = 0 AND pinboard_id IS NULL AND deleted_at IS NULL
                ORDER BY last_used_at DESC
                LIMIT -1 OFFSET ?1;
                """
                let selCountStmt = try db.prepare(selCountSQL)
                defer { sqlite3_finalize(selCountStmt) }
                sqlite3_bind_int64(selCountStmt, 1, Int64(quota.maxUnpinnedItems))
                while sqlite3_step(selCountStmt) == SQLITE_ROW {
                    if let cStr = sqlite3_column_text(selCountStmt, 0), let uuid = UUID(uuidString: String(cString: cStr)) {
                        evictedIDs.append(uuid)
                    }
                }

                if !evictedIDs.isEmpty {
                    let delCountSQL = """
                    DELETE FROM clips WHERE id IN (
                        SELECT id FROM clips
                        WHERE is_pinned = 0 AND pinboard_id IS NULL AND deleted_at IS NULL
                        ORDER BY last_used_at DESC
                        LIMIT -1 OFFSET ?1
                    );
                    """
                    let stmt = try db.prepare(delCountSQL)
                    defer { sqlite3_finalize(stmt) }
                    sqlite3_bind_int64(stmt, 1, Int64(quota.maxUnpinnedItems))
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw StorageError.stepFailed(message: db.lastErrorMessage())
                    }
                }
            }

            // Also enforce maxBytes by evicting oldest unpinned clips only when total payload exceeds quota
            if exceedsBytes {
                let sizeStmt = try db.prepare("SELECT id, payload_byte_size FROM clips WHERE is_pinned = 0 AND pinboard_id IS NULL AND deleted_at IS NULL ORDER BY last_used_at DESC;")
                defer { sqlite3_finalize(sizeStmt) }
                var runningBytes: Int64 = 0
                var idsToEvict: [String] = []
                while sqlite3_step(sizeStmt) == SQLITE_ROW {
                    let bytes = sqlite3_column_int64(sizeStmt, 1)
                    runningBytes += bytes
                    if runningBytes > quota.maxBytes, let cStr = sqlite3_column_text(sizeStmt, 0) {
                        idsToEvict.append(String(cString: cStr))
                    }
                }
                for idStr in idsToEvict {
                    let delStmt = try db.prepare("DELETE FROM clips WHERE id = ?1;")
                    defer { sqlite3_finalize(delStmt) }
                    SQLiteClipRowMapper.bindText(delStmt, index: 1, value: idStr)
                    if sqlite3_step(delStmt) == SQLITE_DONE, db.changesCount() > 0, let uuid = UUID(uuidString: idStr) {
                        evictedIDs.append(uuid)
                    }
                }
            }

            if !evictedIDs.isEmpty {
                if let blobStore {
                    let activeRefs = try await activeBlobReferences().union(protectedBlobReferences)
                    _ = try await blobStore.sweepOrphans(retaining: activeRefs)
                }
                try? db.execute("PRAGMA incremental_vacuum(64);")
            }
            return evictedIDs
        }
    }

    public func savePinboard(_ pinboard: Pinboard) async throws {
        try await withSerializedWrite {
            try savePinboardUnlocked(pinboard)
        }
    }

    private func savePinboardUnlocked(_ pinboard: Pinboard) throws {
        let sql = """
        INSERT INTO pinboards (id, name, accent_token, symbol_name, sort_order, created_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            accent_token = excluded.accent_token,
            symbol_name = excluded.symbol_name,
            sort_order = excluded.sort_order;
        """
        let stmt = try db.prepare(sql)
        defer { sqlite3_finalize(stmt) }
        SQLiteClipRowMapper.bindText(stmt, index: 1, value: pinboard.id.uuidString)
        SQLiteClipRowMapper.bindText(stmt, index: 2, value: pinboard.name)
        SQLiteClipRowMapper.bindText(stmt, index: 3, value: pinboard.accentToken)
        SQLiteClipRowMapper.bindText(stmt, index: 4, value: pinboard.symbolName)
        sqlite3_bind_int(stmt, 5, Int32(pinboard.sortOrder))
        sqlite3_bind_double(stmt, 6, pinboard.createdAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw StorageError.stepFailed(message: db.lastErrorMessage())
        }
    }

    public func fetchPinboards() async throws -> [Pinboard] {
        let stmt = try db.prepare("SELECT id, name, accent_token, symbol_name, sort_order, created_at FROM pinboards ORDER BY sort_order ASC, created_at ASC;")
        defer { sqlite3_finalize(stmt) }
        var boards: [Pinboard] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let board = SQLiteClipRowMapper.decodePinboard(stmt) {
                boards.append(board)
            }
        }
        return boards
    }

    public func deletePinboard(id: UUID) async throws {
        try await withSerializedWrite {
            try runUpdate("DELETE FROM pinboards WHERE id = ?1;", id: id)
        }
    }

    public func importBackup(pinboards: [Pinboard], clips: [ClipItem]) async throws -> Int {
        try await withSerializedWrite {
            try db.execute("BEGIN IMMEDIATE TRANSACTION;")
            do {
                for board in pinboards {
                    try savePinboardUnlocked(board)
                }
                var importedCount = 0
                for clip in clips where clip.sensitivity != .sensitiveSecret {
                    try saveUnlocked(clip)
                    importedCount += 1
                }
                try db.execute("COMMIT;")
                return importedCount
            } catch {
                try? db.execute("ROLLBACK;")
                throw error
            }
        }
    }

    private func runUpdate(_ sql: String, id: UUID) throws {
        let stmt = try db.prepare(sql)
        defer { sqlite3_finalize(stmt) }
        SQLiteClipRowMapper.bindText(stmt, index: 1, value: id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw StorageError.stepFailed(message: db.lastErrorMessage())
        }
    }
}
