import AppKit

/// Memory-safe, zero-idle-CPU cache resolving authentic macOS application icons
/// from `NSWorkspace` by bundle identifier or application name.
@MainActor
public final class AppIconCache {
    public static let shared = AppIconCache()

    private let cache = NSCache<NSString, NSImage>()
    private var missingKeys = Set<String>()

    private init() {
        cache.countLimit = 96
    }

    /// Evicts all cached application icons and negative lookups (e.g., under macOS memory pressure).
    public func evictAll() {
        cache.removeAllObjects()
        missingKeys.removeAll()
    }

    public func icon(bundleID: String?, appName: String?) -> NSImage? {
        let key = "\(bundleID ?? "")|\(appName ?? "")"
        guard key != "|" else { return nil }
        let nsKey = key as NSString

        if let cached = cache.object(forKey: nsKey) {
            return cached
        }
        if missingKeys.contains(key) {
            return nil
        }

        if let resolved = resolveIcon(bundleID: bundleID, appName: appName) {
            resolved.size = NSSize(width: 32, height: 32)
            cache.setObject(resolved, forKey: nsKey)
            return resolved
        }

        missingKeys.insert(key)
        return nil
    }

    private func resolveIcon(bundleID: String?, appName: String?) -> NSImage? {
        let ws = NSWorkspace.shared

        // 1. Resolve via bundle identifier (fastest & most accurate)
        if let bundleID, !bundleID.isEmpty {
            if let appURL = ws.urlForApplication(withBundleIdentifier: bundleID) {
                return ws.icon(forFile: appURL.path)
            }
            if let running = ws.runningApplications.first(where: { $0.bundleIdentifier == bundleID }),
               let icon = running.icon {
                return icon
            }
        }

        // 2. Fallback via localized app name (running apps + standard macOS app directories)
        if let appName, !appName.isEmpty {
            if let running = ws.runningApplications.first(where: {
                ($0.localizedName ?? "").localizedCaseInsensitiveCompare(appName) == .orderedSame
            }), let icon = running.icon {
                return icon
            }

            let candidatePaths = [
                "/Applications/\(appName).app",
                "/System/Applications/\(appName).app",
                "/System/Applications/Utilities/\(appName).app",
                "/System/Library/CoreServices/\(appName).app",
                NSHomeDirectory() + "/Applications/\(appName).app"
            ]
            for path in candidatePaths where FileManager.default.fileExists(atPath: path) {
                return ws.icon(forFile: path)
            }
        }

        return nil
    }
}
