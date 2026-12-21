import Foundation
import SQLite3
import CoreModels

/// Creates and migrates PasteArc's SQLite + FTS5 schema (non-destructive, with bilingual normalized FTS5 index).
enum SQLiteSchemaMigrator {
    static func migrate(_ db: SQLiteConnection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS pinboards (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            accent_token TEXT NOT NULL,
            symbol_name TEXT NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS clips (
            rowid INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT NOT NULL UNIQUE,
            content_hash TEXT NOT NULL UNIQUE,
            kind TEXT NOT NULL,
            title TEXT,
            plain_text_preview TEXT NOT NULL,
            character_count INTEGER NOT NULL,
            source_bundle_id TEXT,
            source_app_name TEXT,
            created_at REAL NOT NULL,
            last_used_at REAL NOT NULL,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            pinboard_id TEXT REFERENCES pinboards(id) ON DELETE SET NULL,
            sensitivity TEXT NOT NULL DEFAULT 'standard',
            expires_at REAL,
            deleted_at REAL,
            blob_reference TEXT,
            payload_uti TEXT,
            payload_byte_size INTEGER NOT NULL DEFAULT 0,
            file_urls_json TEXT NOT NULL DEFAULT '[]',
            ocr_text TEXT,
            normalized_search_text TEXT NOT NULL DEFAULT ''
        );

        CREATE INDEX IF NOT EXISTS idx_clips_last_used ON clips(is_pinned DESC, last_used_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clips_deleted ON clips(deleted_at);
        CREATE INDEX IF NOT EXISTS idx_clips_expires ON clips(expires_at);
        CREATE INDEX IF NOT EXISTS idx_clips_pinboard ON clips(pinboard_id);
        """)

        let hasNormalizedCol = try columnExists(db, table: "clips", column: "normalized_search_text")
        if !hasNormalizedCol {
            try db.execute("ALTER TABLE clips ADD COLUMN normalized_search_text TEXT NOT NULL DEFAULT '';")
        }

        let ftsHasNormalized = try ftsTableHasNormalizedColumn(db)
        if !ftsHasNormalized {
            try db.execute("""
            DROP TRIGGER IF EXISTS clips_ai;
            DROP TRIGGER IF EXISTS clips_ad;
            DROP TRIGGER IF EXISTS clips_au;
            DROP TABLE IF EXISTS clips_fts;
            """)
        }

        try db.execute("""
        CREATE VIRTUAL TABLE IF NOT EXISTS clips_fts USING fts5(
            title,
            plain_text_preview,
            source_app_name,
            ocr_text,
            normalized_search_text,
            content='clips',
            content_rowid='rowid',
            tokenize='unicode61'
        );

        CREATE TRIGGER IF NOT EXISTS clips_ai AFTER INSERT ON clips BEGIN
            INSERT INTO clips_fts(rowid, title, plain_text_preview, source_app_name, ocr_text, normalized_search_text)
            VALUES (new.rowid, COALESCE(new.title, ''), new.plain_text_preview, COALESCE(new.source_app_name, ''), COALESCE(new.ocr_text, ''), COALESCE(new.normalized_search_text, ''));
        END;

        CREATE TRIGGER IF NOT EXISTS clips_ad AFTER DELETE ON clips BEGIN
            INSERT INTO clips_fts(clips_fts, rowid, title, plain_text_preview, source_app_name, ocr_text, normalized_search_text)
            VALUES ('delete', old.rowid, COALESCE(old.title, ''), old.plain_text_preview, COALESCE(old.source_app_name, ''), COALESCE(old.ocr_text, ''), COALESCE(old.normalized_search_text, ''));
        END;

        CREATE TRIGGER IF NOT EXISTS clips_au AFTER UPDATE OF title, plain_text_preview, source_app_name, ocr_text, normalized_search_text ON clips BEGIN
            INSERT INTO clips_fts(clips_fts, rowid, title, plain_text_preview, source_app_name, ocr_text, normalized_search_text)
            VALUES ('delete', old.rowid, COALESCE(old.title, ''), old.plain_text_preview, COALESCE(old.source_app_name, ''), COALESCE(old.ocr_text, ''), COALESCE(old.normalized_search_text, ''));
            INSERT INTO clips_fts(rowid, title, plain_text_preview, source_app_name, ocr_text, normalized_search_text)
            VALUES (new.rowid, COALESCE(new.title, ''), new.plain_text_preview, COALESCE(new.source_app_name, ''), COALESCE(new.ocr_text, ''), COALESCE(new.normalized_search_text, ''));
        END;
        """)

        let currentVersion = schemaVersion(db)
        let targetVersion = 4
        if !hasNormalizedCol || !ftsHasNormalized || currentVersion < 3 {
            try backfillNormalizedSearchText(db, forceAll: currentVersion < 3)
            try db.execute("INSERT INTO clips_fts(clips_fts) VALUES('rebuild');")
        }
        if currentVersion < targetVersion {
            // Upgrade existing databases from broad AFTER UPDATE trigger to text-columns-only trigger
            // so metadata updates (last_used_at, is_pinned, deleted_at, pinboard_id) never churn clips_fts.
            try db.execute("""
            DROP TRIGGER IF EXISTS clips_au;
            CREATE TRIGGER clips_au AFTER UPDATE OF title, plain_text_preview, source_app_name, ocr_text, normalized_search_text ON clips BEGIN
                INSERT INTO clips_fts(clips_fts, rowid, title, plain_text_preview, source_app_name, ocr_text, normalized_search_text)
                VALUES ('delete', old.rowid, COALESCE(old.title, ''), old.plain_text_preview, COALESCE(old.source_app_name, ''), COALESCE(old.ocr_text, ''), COALESCE(old.normalized_search_text, ''));
                INSERT INTO clips_fts(rowid, title, plain_text_preview, source_app_name, ocr_text, normalized_search_text)
                VALUES (new.rowid, COALESCE(new.title, ''), new.plain_text_preview, COALESCE(new.source_app_name, ''), COALESCE(new.ocr_text, ''), COALESCE(new.normalized_search_text, ''));
            END;
            PRAGMA user_version = \(targetVersion);
            """)
        }
    }

    private static func schemaVersion(_ db: SQLiteConnection) -> Int {
        guard let stmt = try? db.prepare("PRAGMA user_version;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return 0
    }

    static func buildNormalizedSearchText(
        title: String?,
        preview: String,
        sourceAppName: String?,
        ocrText: String?,
        kind: ClipContentKind
    ) -> String {
        let raw = [title ?? "", preview, sourceAppName ?? "", ocrText ?? "", kind.displayName]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return SearchTextNormalizer.buildIndexableText(raw)
    }

    private static func columnExists(_ db: SQLiteConnection, table: String, column: String) throws -> Bool {
        let stmt = try db.prepare("PRAGMA table_info(\(table));")
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 1), String(cString: cStr) == column {
                return true
            }
        }
        return false
    }

    private static func ftsTableHasNormalizedColumn(_ db: SQLiteConnection) throws -> Bool {
        let stmt = try db.prepare("SELECT sql FROM sqlite_master WHERE type='table' AND name='clips_fts';")
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
            return String(cString: cStr).contains("normalized_search_text")
        }
        return false
    }

    private static func backfillNormalizedSearchText(_ db: SQLiteConnection, forceAll: Bool = false) throws {
        let sql = forceAll
            ? "SELECT rowid, kind, title, plain_text_preview, source_app_name, ocr_text FROM clips;"
            : "SELECT rowid, kind, title, plain_text_preview, source_app_name, ocr_text FROM clips WHERE normalized_search_text = '' OR normalized_search_text IS NULL;"
        let selectStmt = try db.prepare(sql)
        defer { sqlite3_finalize(selectStmt) }

        var updates: [(rowid: Int64, normalized: String)] = []
        while sqlite3_step(selectStmt) == SQLITE_ROW {
            let rowid = sqlite3_column_int64(selectStmt, 0)
            let kindRaw = sqlite3_column_text(selectStmt, 1).map { String(cString: $0) } ?? "plainText"
            let kind = ClipContentKind(rawValue: kindRaw) ?? .plainText
            let title = sqlite3_column_text(selectStmt, 2).map { String(cString: $0) }
            let preview = sqlite3_column_text(selectStmt, 3).map { String(cString: $0) } ?? ""
            let appName = sqlite3_column_text(selectStmt, 4).map { String(cString: $0) }
            let ocrText = sqlite3_column_text(selectStmt, 5).map { String(cString: $0) }
            let norm = buildNormalizedSearchText(
                title: title,
                preview: preview,
                sourceAppName: appName,
                ocrText: ocrText,
                kind: kind
            )
            updates.append((rowid, norm))
        }

        guard !updates.isEmpty else { return }
        try db.execute("BEGIN TRANSACTION;")
        do {
            let updateStmt = try db.prepare("UPDATE clips SET normalized_search_text = ?1 WHERE rowid = ?2;")
            defer { sqlite3_finalize(updateStmt) }
            for entry in updates {
                sqlite3_reset(updateStmt)
                SQLiteClipRowMapper.bindText(updateStmt, index: 1, value: entry.normalized)
                sqlite3_bind_int64(updateStmt, 2, entry.rowid)
                _ = sqlite3_step(updateStmt)
            }
            try db.execute("COMMIT;")
        } catch {
            try? db.execute("ROLLBACK;")
            throw error
        }
    }
}
