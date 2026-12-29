import Foundation

/// Canonical on-disk paths for a PasteArc local storage root directory.
public struct StoragePaths: Sendable, Equatable {
    public let rootDirectory: URL
    public let databaseURL: URL
    public let blobsDirectory: URL
    public let sequencePresetsURL: URL
    public let sequenceActiveURL: URL
    public let savedAirClipsURL: URL

    public init(rootDirectory: URL) {
        let canonical = StorageLocationEngine.canonicalDirectoryURL(rootDirectory)
        self.rootDirectory = canonical
        self.databaseURL = canonical.appendingPathComponent("pastearc.sqlite", isDirectory: false)
        self.blobsDirectory = canonical.appendingPathComponent("blobs", isDirectory: true)
        self.sequencePresetsURL = canonical.appendingPathComponent("sequence_presets.json", isDirectory: false)
        self.sequenceActiveURL = canonical.appendingPathComponent("sequence_active.json", isDirectory: false)
        self.savedAirClipsURL = canonical.appendingPathComponent("saved_air_clips.json", isDirectory: false)
    }

    public static func defaultRootDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return StorageLocationEngine.canonicalDirectoryURL(
            appSupport.appendingPathComponent("PasteArc", isDirectory: true)
        )
    }

    public static func defaultPaths() -> StoragePaths {
        StoragePaths(rootDirectory: defaultRootDirectory())
    }
}

public enum StorageLocationValidationError: Error, LocalizedError, Sendable, Equatable {
    case sameLocation
    case nestedInsideCurrentLocation
    case containsCurrentLocation
    case notADirectory
    case notWritable
    case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case migrationFailed(String)
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .sameLocation:
            return "PasteArc is already storing data in this folder."
        case .nestedInsideCurrentLocation:
            return "Choose a folder outside your current PasteArc storage directory."
        case .containsCurrentLocation:
            return "Choose a folder that does not wrap your current PasteArc storage directory."
        case .notADirectory:
            return "The selected location is not a folder."
        case .notWritable:
            return "PasteArc does not have permission to write to the selected folder."
        case .insufficientDiskSpace(let required, let available):
            let reqStr = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
            let availStr = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
            return "Not enough free disk space at the destination (needs \(reqStr), only \(availStr) available)."
        case .migrationFailed(let detail):
            return "Could not move PasteArc data: \(detail)"
        case .verificationFailed(let detail):
            return "Data verification failed after copy (your original data was not touched): \(detail)"
        }
    }
}

public enum StorageMigrationMode: String, Sendable, Equatable {
    case migrated
    case attachedExisting
}

/// Governs how `migrateData` handles a destination folder that already contains a `pastearc.sqlite` file.
public enum ExistingDestinationPolicy: Sendable, Equatable {
    /// Default for user-picked folders: switch to the existing database without overwriting it.
    case attachExisting
    /// Used when resetting back to the default Application Support folder: safely archive any stale
    /// fallback database (`pastearc.pre-reset.<ts>.sqlite`) before migrating the active database back.
    case archiveExistingAndMigrate
}

public struct StorageMigrationResult: Sendable, Equatable {
    public let sourceRoot: URL
    public let targetRoot: URL
    public let copiedBlobCount: Int
    public let mode: StorageMigrationMode
    public let archivedDestinationBackupURL: URL?

    public init(
        sourceRoot: URL,
        targetRoot: URL,
        copiedBlobCount: Int,
        mode: StorageMigrationMode,
        archivedDestinationBackupURL: URL? = nil
    ) {
        self.sourceRoot = sourceRoot
        self.targetRoot = targetRoot
        self.copiedBlobCount = copiedBlobCount
        self.mode = mode
        self.archivedDestinationBackupURL = archivedDestinationBackupURL
    }
}

/// Pure, zero-data-loss storage location validation, atomic copy-verify migration, and clean erase engine.
/// Never touches unrelated user files in custom directories.
public enum StorageLocationEngine {
    /// PasteArc-owned top-level filenames/folders inside a storage root directory.
    public static let ownedTopLevelNames: [String] = [
        "pastearc.sqlite",
        "pastearc.sqlite-wal",
        "pastearc.sqlite-shm",
        "blobs",
        "sequence_presets.json",
        "sequence_active.json",
        "saved_air_clips.json",
        "diagnostics.log"
    ]

    /// Canonicalizes symlinks/firmlinks (e.g. `/var` → `/private/var`, `/tmp` → `/private/tmp`)
    /// so path containment and equality checks can never be bypassed by symlink aliases.
    public static func canonicalDirectoryURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Returns true if two URLs refer to the exact same on-disk directory (handling symlinks,
    /// firmlinks, and case-insensitive APFS volumes via `fileResourceIdentifierKey`).
    public static func refersToSameDirectory(_ lhs: URL, _ rhs: URL) -> Bool {
        let a = canonicalDirectoryURL(lhs)
        let b = canonicalDirectoryURL(rhs)
        if a.path == b.path { return true }
        if let idA = (try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject,
           let idB = (try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject {
            return idA.isEqual(idB)
        }
        return false
    }

    /// Detects cloud-synced folders where concurrent SQLite WAL writes can risk database corruption.
    public static func isCloudSyncedPath(_ url: URL) -> Bool {
        let lower = canonicalDirectoryURL(url).path.lowercased()
        let markers = [
            "/library/mobile documents/",
            "/library/clouddocs/",
            "/dropbox/",
            "/google drive/",
            "/googledrive/",
            "/onedrive",
            "/library/cloudstorage/"
        ]
        return markers.contains { lower.contains($0) }
    }

    /// Resolves the actual PasteArc root inside a user-selected folder:
    /// - If the folder already contains `pastearc.sqlite` or is empty (ignoring `.DS_Store`), use it directly.
    /// - Otherwise, isolate PasteArc files inside a dedicated subfolder (`PasteArc`, or `PasteArcData`
    ///   if the selected non-empty folder is already named `PasteArc`) so unrelated user files stay untouched.
    public static func resolveTargetRootDirectory(selectedFolder: URL) -> URL {
        let canonical = canonicalDirectoryURL(selectedFolder)
        let fm = FileManager.default
        let existingDB = canonical.appendingPathComponent("pastearc.sqlite", isDirectory: false)
        if fm.fileExists(atPath: existingDB.path) {
            return canonical
        }
        if let contents = try? fm.contentsOfDirectory(atPath: canonical.path) {
            let meaningful = contents.filter { $0 != ".DS_Store" }
            if meaningful.isEmpty {
                return canonical
            }
        }
        let subfolderName = canonical.lastPathComponent.caseInsensitiveCompare("PasteArc") == .orderedSame
            ? "PasteArcData"
            : "PasteArc"
        return canonical.appendingPathComponent(subfolderName, isDirectory: true).standardizedFileURL
    }

    /// Validates that `selectedFolder` is a writable directory and returns the resolved target root directory.
    public static func validateDestination(from sourceRoot: URL, selectedFolder: URL) throws -> URL {
        let fm = FileManager.default
        let src = canonicalDirectoryURL(sourceRoot)
        let chosen = canonicalDirectoryURL(selectedFolder)

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: chosen.path, isDirectory: &isDir), isDir.boolValue else {
            throw StorageLocationValidationError.notADirectory
        }

        if refersToSameDirectory(chosen, src) {
            throw StorageLocationValidationError.sameLocation
        }

        let target = resolveTargetRootDirectory(selectedFolder: chosen)
        if refersToSameDirectory(target, src) {
            throw StorageLocationValidationError.sameLocation
        }

        let srcNorm = src.path.lowercased()
        let targetNorm = target.path.lowercased()
        let srcPrefix = srcNorm.hasSuffix("/") ? srcNorm : srcNorm + "/"
        if targetNorm.hasPrefix(srcPrefix) {
            throw StorageLocationValidationError.nestedInsideCurrentLocation
        }

        let targetPrefix = targetNorm.hasSuffix("/") ? targetNorm : targetNorm + "/"
        if srcNorm.hasPrefix(targetPrefix) {
            throw StorageLocationValidationError.containsCurrentLocation
        }

        // Verify real write permission in the selected folder
        let probeURL = chosen.appendingPathComponent(".pastearc-write-probe-\(UUID().uuidString)")
        do {
            try Data("ok".utf8).write(to: probeURL, options: [.atomic])
            try? fm.removeItem(at: probeURL)
        } catch {
            throw StorageLocationValidationError.notWritable
        }

        return target
    }

    /// Performs a copy-first, verify-second migration of PasteArc's SQLite database, SHA-256 blobs,
    /// and Paste Sequence JSON files. Callers performing two-phase pointer commits can pass
    /// `removeSourceArtifactsAfterVerify: false`, persist the new pointer durably, and then call
    /// `eraseAllPasteArcData(at: sourceRoot)`.
    public static func migrateData(
        from sourceRoot: URL,
        to targetRoot: URL,
        existingDestinationPolicy: ExistingDestinationPolicy = .attachExisting,
        removeSourceArtifactsAfterVerify: Bool = true
    ) throws -> StorageMigrationResult {
        let fm = FileManager.default
        let srcPaths = StoragePaths(rootDirectory: sourceRoot)
        let dstPaths = StoragePaths(rootDirectory: targetRoot)

        do {
            try fm.createDirectory(at: dstPaths.rootDirectory, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dstPaths.rootDirectory.path)
        } catch {
            throw StorageLocationValidationError.migrationFailed(error.localizedDescription)
        }

        var archivedBackupURL: URL?

        // Handle existing destination database according to policy
        if fm.fileExists(atPath: dstPaths.databaseURL.path) {
            switch existingDestinationPolicy {
            case .attachExisting:
                do {
                    let conn = try SQLiteConnection(path: dstPaths.databaseURL.path)
                    try conn.verifyQuickIntegrity()
                    conn.close()
                    return StorageMigrationResult(
                        sourceRoot: srcPaths.rootDirectory,
                        targetRoot: dstPaths.rootDirectory,
                        copiedBlobCount: 0,
                        mode: .attachedExisting
                    )
                } catch {
                    throw StorageLocationValidationError.verificationFailed(error.localizedDescription)
                }
            case .archiveExistingAndMigrate:
                let stamp = Int(Date().timeIntervalSince1970)
                let archiveBase = dstPaths.rootDirectory.appendingPathComponent("pastearc.pre-reset.\(stamp).sqlite", isDirectory: false)
                do {
                    try fm.moveItem(at: dstPaths.databaseURL, to: archiveBase)
                    for suffix in ["-wal", "-shm"] {
                        let sidecarSrc = URL(fileURLWithPath: dstPaths.databaseURL.path + suffix)
                        let sidecarDst = URL(fileURLWithPath: archiveBase.path + suffix)
                        if fm.fileExists(atPath: sidecarSrc.path) {
                            try? fm.moveItem(at: sidecarSrc, to: sidecarDst)
                        }
                    }
                    archivedBackupURL = archiveBase
                } catch {
                    throw StorageLocationValidationError.migrationFailed("Could not archive existing database at destination: \(error.localizedDescription)")
                }
            }
        }

        // Pre-flight free disk space check (source PasteArc artifacts + 10 MB safety margin).
        // Falls back cleanly across APFS, exFAT, and sandboxed volumes where `importantUsage` may report 0.
        let requiredBytes = ownedArtifactsByteSize(at: srcPaths.rootDirectory) + 10 * 1_048_576
        let availableBytes: Int64? = {
            if let vals = try? dstPaths.rootDirectory.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ]) {
                if let important = vals.volumeAvailableCapacityForImportantUsage, important > 0 {
                    return important
                }
                if let basic = vals.volumeAvailableCapacity, basic > 0 {
                    return Int64(basic)
                }
            }
            if let attrs = try? fm.attributesOfFileSystem(forPath: dstPaths.rootDirectory.path),
               let free = (attrs[.systemFreeSize] as? NSNumber)?.int64Value, free > 0 {
                return free
            }
            return nil
        }()
        if let available = availableBytes, available < requiredBytes {
            restoreArchivedDatabaseIfNeeded(archivedBackupURL, to: dstPaths.databaseURL)
            throw StorageLocationValidationError.insufficientDiskSpace(
                requiredBytes: requiredBytes,
                availableBytes: available
            )
        }

        // 1. Copy SQLite database + sidecar files (if any)
        do {
            for suffix in ["", "-wal", "-shm"] {
                let srcFile = URL(fileURLWithPath: srcPaths.databaseURL.path + suffix)
                let dstFile = URL(fileURLWithPath: dstPaths.databaseURL.path + suffix)
                if fm.fileExists(atPath: srcFile.path) {
                    if fm.fileExists(atPath: dstFile.path) {
                        try fm.removeItem(at: dstFile)
                    }
                    try fm.copyItem(at: srcFile, to: dstFile)
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dstFile.path)
                }
            }

            // 2. Copy blobs directory with strict permissions
            var copiedBlobs = 0
            if fm.fileExists(atPath: srcPaths.blobsDirectory.path) {
                try fm.createDirectory(at: dstPaths.blobsDirectory, withIntermediateDirectories: true)
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dstPaths.blobsDirectory.path)
                if let enumerator = fm.enumerator(
                    at: srcPaths.blobsDirectory,
                    includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                    options: []
                ) {
                    let srcBase = canonicalDirectoryURL(srcPaths.blobsDirectory).path
                    let prefix = srcBase.hasSuffix("/") ? srcBase : srcBase + "/"
                    for case let itemURL as URL in enumerator {
                        let stdPath = canonicalDirectoryURL(itemURL).path
                        guard stdPath.hasPrefix(prefix) else { continue }
                        let rel = String(stdPath.dropFirst(prefix.count))
                        let destURL = dstPaths.blobsDirectory.appendingPathComponent(rel)
                        let vals = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                        if vals?.isDirectory == true {
                            try fm.createDirectory(at: destURL, withIntermediateDirectories: true)
                            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destURL.path)
                        } else if vals?.isRegularFile == true {
                            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                            if !fm.fileExists(atPath: destURL.path) {
                                try fm.copyItem(at: itemURL, to: destURL)
                                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destURL.path)
                            }
                            copiedBlobs += 1
                        }
                    }
                }
            }

            // 3. Copy Paste Sequence & saved Air Clips JSON files
            for (srcFile, dstFile) in [
                (srcPaths.sequencePresetsURL, dstPaths.sequencePresetsURL),
                (srcPaths.sequenceActiveURL, dstPaths.sequenceActiveURL),
                (srcPaths.savedAirClipsURL, dstPaths.savedAirClipsURL)
            ] {
                if fm.fileExists(atPath: srcFile.path) {
                    if fm.fileExists(atPath: dstFile.path) {
                        try fm.removeItem(at: dstFile)
                    }
                    try fm.copyItem(at: srcFile, to: dstFile)
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dstFile.path)
                }
            }

            // 4. Verify copied database opens cleanly and passes PRAGMA quick_check (without auto-quarantining)
            if fm.fileExists(atPath: dstPaths.databaseURL.path) {
                do {
                    let conn = try SQLiteConnection(path: dstPaths.databaseURL.path)
                    try conn.verifyQuickIntegrity()
                    conn.close()
                } catch {
                    // Full atomic rollback: remove ALL copied PasteArc artifacts (including blobs/)
                    // and restore any archived destination DB while leaving source 100% untouched.
                    _ = try? eraseAllPasteArcData(at: dstPaths.rootDirectory, includeArchivedBackups: false)
                    restoreArchivedDatabaseIfNeeded(archivedBackupURL, to: dstPaths.databaseURL)
                    throw StorageLocationValidationError.verificationFailed(error.localizedDescription)
                }
            }

            // 5. Clean up PasteArc-owned files from source ONLY after destination is verified
            if removeSourceArtifactsAfterVerify {
                _ = try? eraseAllPasteArcData(at: srcPaths.rootDirectory)
            }

            return StorageMigrationResult(
                sourceRoot: srcPaths.rootDirectory,
                targetRoot: dstPaths.rootDirectory,
                copiedBlobCount: copiedBlobs,
                mode: .migrated,
                archivedDestinationBackupURL: archivedBackupURL
            )
        } catch let validationError as StorageLocationValidationError {
            throw validationError
        } catch {
            _ = try? eraseAllPasteArcData(at: dstPaths.rootDirectory, includeArchivedBackups: false)
            restoreArchivedDatabaseIfNeeded(archivedBackupURL, to: dstPaths.databaseURL)
            throw StorageLocationValidationError.migrationFailed(error.localizedDescription)
        }
    }

    private static func restoreArchivedDatabaseIfNeeded(_ archivedBase: URL?, to dstDatabaseURL: URL) {
        guard let archivedBase else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: archivedBase.path), !fm.fileExists(atPath: dstDatabaseURL.path) {
            try? fm.moveItem(at: archivedBase, to: dstDatabaseURL)
            for suffix in ["-wal", "-shm"] {
                let sidecarSrc = URL(fileURLWithPath: archivedBase.path + suffix)
                let sidecarDst = URL(fileURLWithPath: dstDatabaseURL.path + suffix)
                if fm.fileExists(atPath: sidecarSrc.path) {
                    try? fm.moveItem(at: sidecarSrc, to: sidecarDst)
                }
            }
        }
    }

    /// Computes total byte size of PasteArc-owned artifacts inside `rootDirectory` (for disk-space pre-flight checks).
    public static func ownedArtifactsByteSize(at rootDirectory: URL) -> Int64 {
        let fm = FileManager.default
        let root = canonicalDirectoryURL(rootDirectory)
        var total: Int64 = 0
        for name in ownedTopLevelNames {
            let candidate = root.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: candidate.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: candidate,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: []
                ) {
                    for case let fileURL as URL in enumerator {
                        if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                           vals.isRegularFile == true {
                            total += Int64(vals.fileSize ?? 0)
                        }
                    }
                }
            } else if let vals = try? candidate.resourceValues(forKeys: [.fileSizeKey]) {
                total += Int64(vals.fileSize ?? 0)
            }
        }
        return total
    }

    /// Removes ONLY PasteArc-owned files inside `rootDirectory` (database, WAL/SHM, blobs,
    /// sequence JSONs, logs, and optionally quarantined `.corrupt.` / `.pre-reset.` backups).
    /// Never touches unrelated user files.
    @discardableResult
    public static func eraseAllPasteArcData(at rootDirectory: URL, includeArchivedBackups: Bool = true) throws -> Int {
        let fm = FileManager.default
        let root = canonicalDirectoryURL(rootDirectory)
        guard fm.fileExists(atPath: root.path) else { return 0 }

        var removedCount = 0
        for name in ownedTopLevelNames {
            let candidate = root.appendingPathComponent(name)
            if fm.fileExists(atPath: candidate.path) {
                try fm.removeItem(at: candidate)
                removedCount += 1
            }
        }

        if includeArchivedBackups, let entries = try? fm.contentsOfDirectory(atPath: root.path) {
            for entry in entries where entry.hasPrefix("pastearc.corrupt.") || entry.hasPrefix("pastearc.pre-reset.") {
                let candidate = root.appendingPathComponent(entry)
                if fm.fileExists(atPath: candidate.path) {
                    try? fm.removeItem(at: candidate)
                    removedCount += 1
                }
            }
        }

        // Remove the folder itself ONLY if it is now completely empty and is a PasteArc-managed folder name
        let folderName = root.lastPathComponent
        let isManagedFolderName = folderName.caseInsensitiveCompare("PasteArc") == .orderedSame
            || folderName.caseInsensitiveCompare("PasteArcData") == .orderedSame
        if isManagedFolderName,
           let remaining = try? fm.contentsOfDirectory(atPath: root.path),
           remaining.filter({ $0 != ".DS_Store" }).isEmpty {
            try? fm.removeItem(at: root)
        }

        return removedCount
    }
}
