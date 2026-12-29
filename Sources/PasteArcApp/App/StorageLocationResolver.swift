import Foundation
import StorageEngine

/// Single source of truth inside `PasteArcApp` for resolving the active local storage directory
/// across `AppCoordinator`, `PasteQueueController`, and `PasteArcAppIntents`.
/// Caches and balances security-scoped resource access so SwiftUI renders never leak kernel scopes.
public enum StorageLocationResolver {
    private final class ScopedAccessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var activeURL: URL?

        func currentActiveURL() -> URL? {
            lock.lock()
            defer { lock.unlock() }
            return activeURL
        }

        /// Activates security-scoped access once for `url`, releasing any previous distinct scope.
        func activate(_ url: URL) {
            let canonical = StorageLocationEngine.canonicalDirectoryURL(url)
            lock.lock()
            defer { lock.unlock() }
            if let existing = activeURL {
                if existing.path == canonical.path {
                    return
                }
                existing.stopAccessingSecurityScopedResource()
                activeURL = nil
            }
            if url.startAccessingSecurityScopedResource() {
                activeURL = url
            }
        }

        func release() {
            lock.lock()
            let existing = activeURL
            activeURL = nil
            lock.unlock()
            existing?.stopAccessingSecurityScopedResource()
        }
    }

    private static let scopedAccess = ScopedAccessBox()

    /// Resolves the currently active `StoragePaths`, honoring a user-selected custom folder
    /// (via security-scoped bookmark or path) and safely falling back to the default Application Support
    /// directory if the custom volume is currently unmounted or inaccessible.
    public static func activePaths() -> StoragePaths {
        if let customRoot = resolveCustomRootDirectory() {
            return StoragePaths(rootDirectory: customRoot)
        }
        return StoragePaths.defaultPaths()
    }

    public static var isUsingCustomLocation: Bool {
        guard let customRoot = resolveCustomRootDirectory() else { return false }
        return !StorageLocationEngine.refersToSameDirectory(customRoot, StoragePaths.defaultRootDirectory())
    }

    /// True when the user configured a custom storage folder (e.g. external SSD) that is currently
    /// unavailable/disconnected, causing a temporary fallback to the default directory.
    public static var isCustomLocationUnavailable: Bool {
        guard let rawPath = SettingsStore.string(for: .customStoragePath), !rawPath.isEmpty else {
            return false
        }
        return resolveCustomRootDirectory() == nil
    }

    public static var configuredCustomDisplayPath: String? {
        guard let rawPath = SettingsStore.string(for: .customStoragePath), !rawPath.isEmpty else {
            return nil
        }
        return abbreviatedDisplayPath(for: URL(fileURLWithPath: rawPath, isDirectory: true))
    }

    /// Resolves and activates a security-scoped bookmark if stored (at most once per distinct URL);
    /// returns the accessible canonical URL if valid.
    public static func resolveCustomRootDirectory() -> URL? {
        let fm = FileManager.default
        if let bookmarkData = SettingsStore.data(for: .customStorageBookmark) {
            // Fast path: reuse already-activated scoped URL if it still exists on disk
            if let cached = scopedAccess.currentActiveURL() {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: cached.path, isDirectory: &isDir), isDir.boolValue {
                    return StorageLocationEngine.canonicalDirectoryURL(cached)
                }
                scopedAccess.release()
            }

            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                scopedAccess.activate(resolved)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                    if isStale, let refreshed = try? resolved.bookmarkData(
                        options: .withSecurityScope,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        SettingsStore.set(refreshed, for: .customStorageBookmark)
                    }
                    return StorageLocationEngine.canonicalDirectoryURL(resolved)
                }
                scopedAccess.release()
            }
        }

        if let rawPath = SettingsStore.string(for: .customStoragePath), !rawPath.isEmpty {
            let url = StorageLocationEngine.canonicalDirectoryURL(URL(fileURLWithPath: rawPath, isDirectory: true))
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
        }

        return nil
    }

    /// Releases any active security-scoped resource handle (called on app shutdown or reset).
    public static func releaseSecurityScopedAccess() {
        scopedAccess.release()
    }

    /// Persists a custom storage root directory (with security-scoped bookmark when supported),
    /// or clears custom storage settings when `rootURL` matches the default Application Support path.
    public static func saveCustomRootDirectory(_ rootURL: URL?) {
        scopedAccess.release()
        guard let rootURL else {
            SettingsStore.remove(for: .customStoragePath)
            SettingsStore.remove(for: .customStorageBookmark)
            return
        }
        let canonical = StorageLocationEngine.canonicalDirectoryURL(rootURL)
        if StorageLocationEngine.refersToSameDirectory(canonical, StoragePaths.defaultRootDirectory()) {
            SettingsStore.remove(for: .customStoragePath)
            SettingsStore.remove(for: .customStorageBookmark)
            return
        }
        SettingsStore.set(canonical.path, for: .customStoragePath)
        if let bookmark = try? canonical.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            SettingsStore.set(bookmark, for: .customStorageBookmark)
        } else {
            SettingsStore.remove(for: .customStorageBookmark)
        }
    }

    public static func abbreviatedDisplayPath(for url: URL) -> String {
        let path = url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }
}
