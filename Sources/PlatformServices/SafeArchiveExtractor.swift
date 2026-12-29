import Foundation

/// Typed security and runtime errors for `SafeArchiveExtractor`.
public enum SafeArchiveError: Error, Equatable, Sendable {
    case archiveNotFound
    case unsafePathTraversal(String)
    case unsafeSymlinkEscape(String)
    case entryLimitExceeded
    case extractionFailed(Int32)
    case emptyArchive
}

/// Hardened offline archive extractor for macOS (`ditto` / `tar` / `unzip`) that prevents:
/// 1. Tar-Slip & Zip-Slip path traversal (`../` or absolute `/` entry paths) via pre-extraction listing validation.
/// 2. Symlink escape attacks via post-extraction canonical containment verification.
/// 3. Subprocess pipe deadlocks & console noise via `FileHandle.nullDevice` redirection and bounded stdout reads.
/// 4. Leading-dash filename flag injection via canonical absolute paths.
public enum SafeArchiveExtractor: Sendable {
    public struct ExtractionResult: Sendable {
        public let targetURL: URL
        public let itemCount: Int

        public init(targetURL: URL, itemCount: Int) {
            self.targetURL = targetURL
            self.itemCount = itemCount
        }
    }

    private static let maxListingBytes = 4_000_000 // 4 MB cap for archive entry listing

    /// Validates raw archive member paths before extraction to block Tar-Slip / Zip-Slip traversal.
    public static func validateArchiveEntryPaths(_ entries: [String], maxEntries: Int = 5_000) throws {
        var validCount = 0
        for rawEntry in entries {
            let trimmed = rawEntry.trimmingCharacters(in: .newlines)
            guard !trimmed.isEmpty else { continue }
            validCount += 1
            if validCount > maxEntries {
                throw SafeArchiveError.entryLimitExceeded
            }
            if trimmed.contains("\0") {
                throw SafeArchiveError.unsafePathTraversal(trimmed)
            }
            if trimmed.hasPrefix("/") || trimmed.hasPrefix("\\") {
                throw SafeArchiveError.unsafePathTraversal(trimmed)
            }
            let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
            let components = normalized.split(separator: "/", omittingEmptySubsequences: false)
            if components.contains("..") {
                throw SafeArchiveError.unsafePathTraversal(trimmed)
            }
        }
    }

    /// Recursively verifies that every extracted file, directory, and symlink target inside `destinationRoot`
    /// resolves strictly within canonical `destinationRoot`. Removes escaping trees immediately on violation.
    public static func verifyExtractedContainment(in destinationRoot: URL) throws {
        let fm = FileManager.default
        let canonicalRoot = destinationRoot.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = canonicalRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        guard let enumerator = fm.enumerator(
            at: canonicalRoot,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return
        }

        for case let itemURL as URL in enumerator {
            let resolvedPath = itemURL.resolvingSymlinksInPath().standardizedFileURL.path
            let isInside = (resolvedPath == rootPath) || resolvedPath.hasPrefix(rootPrefix)
            if !isInside {
                try? fm.removeItem(at: canonicalRoot)
                throw SafeArchiveError.unsafeSymlinkEscape(itemURL.lastPathComponent)
            }
            // Also verify raw symlink destination in case of dangling symlinks pointing outside root
            if let values = try? itemURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true,
               let rawTarget = try? fm.destinationOfSymbolicLink(atPath: itemURL.path) {
                let targetURL: URL
                if rawTarget.hasPrefix("/") {
                    targetURL = URL(fileURLWithPath: rawTarget).standardizedFileURL
                } else {
                    targetURL = itemURL.deletingLastPathComponent()
                        .appendingPathComponent(rawTarget)
                        .standardizedFileURL
                }
                let targetPath = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
                let targetInside = (targetPath == rootPath) || targetPath.hasPrefix(rootPrefix)
                if !targetInside {
                    try? fm.removeItem(at: canonicalRoot)
                    throw SafeArchiveError.unsafeSymlinkEscape(itemURL.lastPathComponent)
                }
            }
        }
    }

    /// Safely inspects and extracts a `.zip` or `.tar`/`.tgz`/`.tar.gz`/`.tar.bz2`/`.tar.xz` archive
    /// into `destinationRoot`, returning either the single extracted top-level item or `destinationRoot`.
    public static func extract(
        archiveURL: URL,
        into destinationRoot: URL,
        maxEntries: Int = 5_000
    ) throws -> ExtractionResult {
        let fm = FileManager.default
        let safeArchiveURL = archiveURL.standardizedFileURL
        let safeDestRoot = destinationRoot.standardizedFileURL
        guard fm.fileExists(atPath: safeArchiveURL.path) else {
            throw SafeArchiveError.archiveNotFound
        }

        let isZip = safeArchiveURL.pathExtension.lowercased() == "zip"

        // 1. Pre-extraction entry path validation (blocks Tar-Slip / Zip-Slip before any disk write)
        let entries = try listArchiveEntries(archiveURL: safeArchiveURL, isZip: isZip)
        try validateArchiveEntryPaths(entries, maxEntries: maxEntries)

        // 2. Extract into isolated destination directory with nullDevice I/O
        try fm.createDirectory(at: safeDestRoot, withIntermediateDirectories: true)
        let process = Process()
        if isZip {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", safeArchiveURL.path, safeDestRoot.path]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xf", safeArchiveURL.path, "-C", safeDestRoot.path]
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            try? fm.removeItem(at: safeDestRoot)
            throw SafeArchiveError.extractionFailed(process.terminationStatus)
        }

        // 3. Post-extraction symlink & canonical containment verification
        try verifyExtractedContainment(in: safeDestRoot)

        let children = (try? fm.contentsOfDirectory(
            at: safeDestRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let visible = children.filter { $0.lastPathComponent != "__MACOSX" }
        guard !visible.isEmpty else {
            throw SafeArchiveError.emptyArchive
        }
        if visible.count == 1 {
            return ExtractionResult(targetURL: visible[0], itemCount: 1)
        }
        return ExtractionResult(targetURL: safeDestRoot, itemCount: visible.count)
    }

    private static func listArchiveEntries(archiveURL: URL, isZip: Bool) throws -> [String] {
        let process = Process()
        if isZip {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-Z1", archiveURL.path]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-tf", archiveURL.path]
        }
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        try process.run()

        var collected = Data()
        let reader = outPipe.fileHandleForReading
        while true {
            let chunk = try reader.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            collected.append(chunk)
            if collected.count > maxListingBytes {
                process.terminate()
                process.waitUntilExit()
                throw SafeArchiveError.entryLimitExceeded
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SafeArchiveError.extractionFailed(process.terminationStatus)
        }
        let output = String(data: collected, encoding: .utf8) ?? String(decoding: collected, as: UTF8.self)
        return output.components(separatedBy: .newlines)
    }
}
