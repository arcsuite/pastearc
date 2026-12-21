import CryptoKit
import Foundation

/// Content-Addressed Disk Blob Store keyed by SHA-256.
/// Keeps large images, RTF, and HTML payloads out of RAM & SQLite with 0-byte deduplication.
public actor ContentAddressedBlobStore {
    public let rootDirectory: URL
    private let fileManager: FileManager

    public init(rootDirectory: URL) throws {
        self.rootDirectory = rootDirectory
        self.fileManager = FileManager.default
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootDirectory.path)
    }

    /// Stores payload on disk under `<root>/<prefix>/<sha256>.blob` and returns the SHA-256 key.
    public func store(_ data: Data) throws -> String {
        let digest = SHA256.hash(data: data)
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        let destination = blobURL(for: hash)

        if fileManager.fileExists(atPath: destination.path) {
            return hash
        }

        let shardDir = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: shardDir, withIntermediateDirectories: true)
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shardDir.path)
        try data.write(to: destination, options: [.atomic, .completeFileProtectionUnlessOpen])
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        return hash
    }

    /// Validates that a blob reference is strictly a 64-character lowercase SHA-256 hex digest
    /// (prevents path traversal via `../`, `/`, NUL bytes, or malformed identifiers).
    public nonisolated static func isValidReference(_ hash: String) -> Bool {
        guard hash.count == 64 else { return false }
        return hash.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
        }
    }

    /// Reads payload using memory-mapped I/O when safe to minimize dirty RAM pages.
    /// Rejects any invalid or out-of-root blob reference without touching the filesystem.
    public func load(reference hash: String) throws -> Data? {
        guard let url = safeBlobURL(for: hash) else { return nil }
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// Returns a validated, canonicalized on-disk file URL strictly contained within `rootDirectory`,
    /// or `nil` if `hash` is not a valid SHA-256 hex reference.
    public nonisolated func safeBlobURL(for hash: String) -> URL? {
        guard Self.isValidReference(hash) else { return nil }
        let prefix = String(hash.prefix(2))
        let candidate = rootDirectory
            .appendingPathComponent(prefix, isDirectory: true)
            .appendingPathComponent("\(hash).blob", isDirectory: false)
            .standardizedFileURL
        let rootPath = rootDirectory.standardizedFileURL.path
        let requiredPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard candidate.path.hasPrefix(requiredPrefix) else { return nil }
        return candidate
    }

    /// Returns the on-disk file URL for ImageIO direct-from-disk thumbnail downsampling.
    /// For invalid references, returns a guaranteed non-existent sentinel path inside `rootDirectory`
    /// so no caller can ever escape `rootDirectory`.
    public nonisolated func blobURL(for hash: String) -> URL {
        if let validated = safeBlobURL(for: hash) {
            return validated
        }
        return rootDirectory.appendingPathComponent(".invalid-blob-reference", isDirectory: false)
    }

    /// Removes any blob file not present in `referencedHashes` (Orphan Garbage Collection).
    @discardableResult
    public func sweepOrphans(retaining referencedHashes: Set<String>) throws -> Int {
        guard let enumerator = fileManager.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var removedCount = 0
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "blob" else { continue }
            let hash = fileURL.deletingPathExtension().lastPathComponent
            if !referencedHashes.contains(hash) {
                try? fileManager.removeItem(at: fileURL)
                removedCount += 1
            }
        }
        return removedCount
    }

    /// Computes total disk bytes currently occupied by all blobs.
    public func totalBytesOnDisk() -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "blob",
                  let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }
}
