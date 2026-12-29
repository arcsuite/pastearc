import Foundation
import SQLite3

/// Thin, safe wrapper around native libsqlite3 with billion-dollar resource PRAGMAs.
final class SQLiteConnection {
    private(set) var handle: OpaquePointer?

    init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let opened = db else {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown open error"
            sqlite3_close(db)
            if rc == SQLITE_CORRUPT || rc == SQLITE_NOTADB {
                throw StorageError.corrupted(message: message)
            }
            throw StorageError.openFailed(message: message)
        }
        self.handle = opened
        try configurePragmas()
        Self.restrictPermissions(databasePath: path)
    }

    deinit {
        if let handle {
            sqlite3_close_v2(handle)
        }
    }

    private static func restrictPermissions(databasePath: String) {
        let fm = FileManager.default
        let dbURL = URL(fileURLWithPath: databasePath)
        let parentPath = dbURL.deletingLastPathComponent().path
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parentPath)
        for suffix in ["", "-wal", "-shm"] {
            let candidate = databasePath + suffix
            if fm.fileExists(atPath: candidate) {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: candidate)
            }
        }
    }

    func execute(_ sql: String) throws {
        guard let handle else { throw StorageError.openFailed(message: "Closed connection") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
            sqlite3_free(errMsg)
            if rc == SQLITE_CORRUPT || rc == SQLITE_NOTADB {
                throw StorageError.corrupted(message: message)
            }
            throw StorageError.stepFailed(message: message)
        }
    }

    func prepare(_ sql: String) throws -> OpaquePointer {
        guard let handle else { throw StorageError.openFailed(message: "Closed connection") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            let message = lastErrorMessage()
            if rc == SQLITE_CORRUPT || rc == SQLITE_NOTADB {
                throw StorageError.corrupted(message: message)
            }
            throw StorageError.prepareFailed(sql: sql, message: message)
        }
        return prepared
    }

    func lastErrorMessage() -> String {
        guard let handle else { return "Closed connection" }
        return String(cString: sqlite3_errmsg(handle))
    }

    func changesCount() -> Int {
        guard let handle else { return 0 }
        return Int(sqlite3_changes(handle))
    }

    /// Runs `PRAGMA quick_check;` and throws `.corrupted` if SQLite reports any structural corruption.
    func verifyQuickIntegrity() throws {
        let stmt = try prepare("PRAGMA quick_check;")
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) else {
            if rc == SQLITE_CORRUPT || rc == SQLITE_NOTADB {
                throw StorageError.corrupted(message: lastErrorMessage())
            }
            throw StorageError.stepFailed(message: "PRAGMA quick_check failed: \(lastErrorMessage())")
        }
        let verdict = String(cString: cStr).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard verdict == "ok" else {
            throw StorageError.corrupted(message: "SQLite integrity check failed: \(verdict)")
        }
    }

    /// Flushes and truncates the Write-Ahead Log cleanly on app termination or maintenance.
    func checkpointWAL() {
        guard handle != nil else { return }
        try? execute("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    /// Cleanly checkpoints WAL and closes the underlying SQLite handle so on-disk files can be safely
    /// migrated or erased without leaving open file descriptors or recreating `-wal`/`-shm` on quit.
    func close() {
        guard let active = handle else { return }
        try? execute("PRAGMA wal_checkpoint(TRUNCATE);")
        sqlite3_close_v2(active)
        handle = nil
    }

    private func configurePragmas() throws {
        try execute("""
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA temp_store = MEMORY;
        PRAGMA cache_size = -4000;
        PRAGMA foreign_keys = ON;
        PRAGMA auto_vacuum = INCREMENTAL;
        PRAGMA busy_timeout = 3000;
        """)
    }
}
