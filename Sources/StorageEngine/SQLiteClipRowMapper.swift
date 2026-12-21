import Foundation
import SQLite3
import CoreModels

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Pure SRP helper for binding Swift values and decoding SQLite result rows.
enum SQLiteClipRowMapper {
    static func bindText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    static func bindDouble(_ stmt: OpaquePointer, index: Int32, value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    static func decodeClip(_ stmt: OpaquePointer) -> ClipItem? {
        guard let idRaw = columnString(stmt, 0),
              let id = UUID(uuidString: idRaw),
              let hash = columnString(stmt, 1),
              let kindRaw = columnString(stmt, 2),
              let kind = ClipContentKind(rawValue: kindRaw),
              let preview = columnString(stmt, 4) else {
            return nil
        }

        let title = columnString(stmt, 3)
        let charCount = Int(sqlite3_column_int64(stmt, 5))
        let sourceBundleID = columnString(stmt, 6)
        let sourceAppName = columnString(stmt, 7)
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
        let lastUsedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
        let isPinned = sqlite3_column_int(stmt, 10) != 0
        let pinboardID = columnString(stmt, 11).flatMap(UUID.init(uuidString:))
        let sensitivity = columnString(stmt, 12).flatMap(ClipSensitivity.init(rawValue:)) ?? .standard
        let expiresAt = columnDouble(stmt, 13).map(Date.init(timeIntervalSince1970:))
        let deletedAt = columnDouble(stmt, 14).map(Date.init(timeIntervalSince1970:))
        let blobReference = columnString(stmt, 15)
        let payloadUTI = columnString(stmt, 16)
        let payloadByteSize = Int(sqlite3_column_int64(stmt, 17))
        let fileURLsJSON = columnString(stmt, 18) ?? "[]"
        let fileURLStrings = decodeStringArray(fileURLsJSON)
        let ocrText = columnString(stmt, 19)

        return ClipItem(
            id: id,
            contentHash: hash,
            kind: kind,
            title: title,
            plainTextPreview: preview,
            characterCount: charCount,
            sourceBundleID: sourceBundleID,
            sourceAppName: sourceAppName,
            createdAt: createdAt,
            lastUsedAt: lastUsedAt,
            isPinned: isPinned,
            pinboardID: pinboardID,
            sensitivity: sensitivity,
            expiresAt: expiresAt,
            deletedAt: deletedAt,
            blobReference: blobReference,
            payloadUTI: payloadUTI,
            payloadByteSize: payloadByteSize,
            fileURLStrings: fileURLStrings,
            ocrText: ocrText
        )
    }

    static func decodePinboard(_ stmt: OpaquePointer) -> Pinboard? {
        guard let idRaw = columnString(stmt, 0),
              let id = UUID(uuidString: idRaw),
              let name = columnString(stmt, 1),
              let accent = columnString(stmt, 2),
              let symbol = columnString(stmt, 3) else {
            return nil
        }
        let sortOrder = Int(sqlite3_column_int(stmt, 4))
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
        return Pinboard(
            id: id,
            name: name,
            accentToken: accent,
            symbolName: symbol,
            sortOrder: sortOrder,
            createdAt: createdAt
        )
    }

    static func encodeStringArray(_ array: [String]) -> String {
        guard !array.isEmpty,
              let data = try? JSONEncoder().encode(array),
              let string = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return string
    }

    /// Escapes SQLite `LIKE` wildcards (`\`, `%`, `_`) for use with `ESCAPE '\'`.
    static func escapeLikePattern(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var escaped = String()
        escaped.reserveCapacity(raw.count + 4)
        for ch in raw {
            if ch == "\\" || ch == "%" || ch == "_" {
                escaped.append("\\")
            }
            escaped.append(ch)
        }
        return escaped
    }

    /// Builds a safe FTS5 prefix-AND query, skipping punctuation-only tokens that would otherwise
    /// fail or produce empty matches under SQLite's `unicode61` tokenizer.
    static func buildFTSQuery(from raw: String) -> String? {
        let tokens = raw
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { token -> String? in
                let hasIndexableScalar = token.unicodeScalars.contains { scalar in
                    scalar.properties.isAlphabetic
                        || scalar.properties.numericType != nil
                        || SearchTextNormalizer.isCJKScalar(scalar)
                        || SearchTextNormalizer.isRTLScalar(scalar)
                }
                guard hasIndexableScalar else { return nil }
                let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\"*"
            }
        guard !tokens.isEmpty else { return nil }
        return tokens.joined(separator: " AND ")
    }

    private static func decodeStringArray(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let array = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return array
    }

    private static func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    private static func columnDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }
}
