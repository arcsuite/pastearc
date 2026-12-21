import Foundation

/// Typed errors thrown by StorageEngine components.
public enum StorageError: Error, LocalizedError, Sendable {
    case openFailed(message: String)
    case prepareFailed(sql: String, message: String)
    case stepFailed(message: String)
    case ioFailed(message: String)
    case corrupted(message: String)

    /// Returns `true` only when the error represents genuine SQLite structural/format corruption
    /// (distinct from transient lock, permission, disk-full, or schema migration failures).
    public var isCorruptionError: Bool {
        switch self {
        case .corrupted:
            return true
        case .openFailed(let message), .prepareFailed(_, let message), .stepFailed(let message):
            let lower = message.lowercased()
            return lower.contains("malformed")
                || lower.contains("not a database")
                || lower.contains("corrupt")
                || lower.contains("integrity check failed")
        case .ioFailed:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message): "Failed to open SQLite database: \(message)"
        case .prepareFailed(let sql, let message): "SQLite prepare error (\(message)) for: \(sql)"
        case .stepFailed(let message): "SQLite execution error: \(message)"
        case .ioFailed(let message): "Blob storage I/O error: \(message)"
        case .corrupted(let message): "SQLite database corruption detected: \(message)"
        }
    }
}
