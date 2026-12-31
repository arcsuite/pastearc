import AppKit
import CryptoKit
import Foundation
import Observation
import AppCore
#if DIRECT_DISTRIBUTION && canImport(Sparkle)
import Sparkle
#endif

/// Snapshot of the latest GitHub Release returned by the lightweight updater.
public struct GitHubReleaseInfo: Sendable, Equatable {
    public let version: String
    public let tagName: String
    public let releasePageURL: URL
    public let dmgDownloadURL: URL?
    public let checksumsURL: URL?
    public let releaseNotes: String

    public var primaryDownloadURL: URL {
        dmgDownloadURL ?? releasePageURL
    }
}

/// Live state for in-app DMG download & SHA-256 verification.
public enum UpdateDownloadState: Sendable, Equatable {
    case idle
    case downloading(progress: Double)
    case verifying
    case ready(fileURL: URL, sha256Verified: Bool)
    case failed(String)
}

/// Unified software update controller for PasteArc:
/// 1. When both an HTTPS `SUFeedURL` and a valid 32-byte Base64 EdDSA `SUPublicEDKey` are configured
///    in `Info.plist`, delegates to Sparkle 2 (`SPUStandardUpdaterController`).
/// 2. Otherwise (standard open-source GitHub Releases & Homebrew distribution), supports:
///    - Quiet, opt-out 24-hour background checks using HTTP `ETag` (`304 Not Modified`, zero telemetry)
///    - Non-intrusive Liquid Glass update banners in Menu Bar & Main Stage (never interrupting modals)
///    - Native "What's New & Update" sheet with Markdown release notes, smart Homebrew detection,
///      and in-app DMG download with automatic SHA-256 verification against `SHA256SUMS.txt`.
@MainActor
@Observable
public final class SparkleUpdaterController {
    public static let shared = SparkleUpdaterController()

    private enum DefaultsKey {
        static let autoCheck = "PasteArcAutoCheckUpdates"
        static let lastCheckTimestamp = "PasteArcLastUpdateCheckTimestamp"
        static let lastETag = "PasteArcLastUpdateETag"
        static let skippedVersion = "PasteArcSkippedReleaseVersion"
    }

    private static let checkIntervalSeconds: TimeInterval = 24 * 60 * 60

    public private(set) var validationStatus: SparkleFeedValidationCore.Status = .unconfigured
    public private(set) var isFeedConfigured: Bool = false
    public private(set) var canCheckForUpdates: Bool = false
    public private(set) var isCheckingGitHub: Bool = false
    public private(set) var latestGitHubRelease: GitHubReleaseInfo?
    public private(set) var availableUpdate: GitHubReleaseInfo?
    public private(set) var isBannerDismissedForSession: Bool = false
    public private(set) var downloadState: UpdateDownloadState = .idle
    public private(set) var lastStatusMessage: String?

    private var scheduledCheckTask: Task<Void, Never>?
    private var activeDownloadTask: Task<Void, Never>?

    public var automaticallyChecksForUpdates: Bool {
        didSet {
            UserDefaults.standard.set(automaticallyChecksForUpdates, forKey: DefaultsKey.autoCheck)
            #if DIRECT_DISTRIBUTION && canImport(Sparkle)
            updaterController?.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            #endif
            if automaticallyChecksForUpdates {
                scheduleAutomaticCheckIfNeeded()
            } else {
                scheduledCheckTask?.cancel()
                scheduledCheckTask = nil
            }
        }
    }

    public var skippedReleaseVersion: String? {
        get { UserDefaults.standard.string(forKey: DefaultsKey.skippedVersion) }
        set {
            if let newValue, !newValue.isEmpty {
                UserDefaults.standard.set(newValue, forKey: DefaultsKey.skippedVersion)
            } else {
                UserDefaults.standard.removeObject(forKey: DefaultsKey.skippedVersion)
            }
        }
    }

    /// True when a newer release is available, not skipped, and not dismissed for this session.
    public var hasBannerUpdate: Bool {
        guard let update = availableUpdate else { return false }
        if isBannerDismissedForSession { return false }
        if let skipped = skippedReleaseVersion, skipped == update.version { return false }
        return Self.isVersion(update.version, newerThan: currentShortVersion)
    }

    /// Detects whether PasteArc was installed via Homebrew Cask (Apple Silicon or Intel prefix).
    public var isInstalledViaHomebrew: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: "/opt/homebrew/Caskroom/pastearc")
            || fm.fileExists(atPath: "/usr/local/Caskroom/pastearc")
    }

    #if DIRECT_DISTRIBUTION && canImport(Sparkle)
    private var updaterController: SPUStandardUpdaterController?
    private var canCheckObservation: NSKeyValueObservation?
    #endif

    public var githubRepoSlug: String {
        let configured = (Bundle.main.object(forInfoDictionaryKey: "PasteArcGitHubRepo") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let configured, !configured.isEmpty, configured.contains("/") {
            return configured
        }
        return "arcsuite/pastearc"
    }

    private func makeGitHubURL(host: String, path: String) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        return components.url!
    }

    public var githubRepositoryURL: URL {
        makeGitHubURL(host: "github.com", path: "/\(githubRepoSlug)")
    }

    public var githubIssuesURL: URL {
        makeGitHubURL(host: "github.com", path: "/\(githubRepoSlug)/issues")
    }

    public var githubReleasesURL: URL {
        makeGitHubURL(host: "github.com", path: "/\(githubRepoSlug)/releases")
    }

    public var homebrewUpgradeCommand: String {
        let org = githubRepoSlug.split(separator: "/").first.map(String.init) ?? "arcsuite"
        return "brew upgrade --cask \(org)/tap/pastearc"
    }

    public var currentShortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    public var currentVersionString: String {
        let short = currentShortVersion
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    /// Clean, user-friendly status copy for Settings and menus (never leaks raw Info.plist key names).
    public var unconfiguredUserMessage: String {
        switch validationStatus {
        case .valid:
            return "Automatic updates are active."
        case .unconfigured:
            if automaticallyChecksForUpdates {
                return "Quietly checks GitHub Releases once per day (ETag cached, zero telemetry). Running v\(currentVersionString)."
            }
            return "Checks GitHub Releases only when you click Check for Updates. Running v\(currentVersionString)."
        case .insecureFeedScheme:
            return "Update check paused: the update feed must use a secure HTTPS connection."
        case .invalidFeedURL, .missingOrInvalidPublicEDKey:
            return "Using GitHub Releases for updates. Running v\(currentVersionString)."
        }
    }

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: DefaultsKey.autoCheck) == nil {
            self.automaticallyChecksForUpdates = true
        } else {
            self.automaticallyChecksForUpdates = defaults.bool(forKey: DefaultsKey.autoCheck)
        }

        #if DIRECT_DISTRIBUTION && canImport(Sparkle)
        let rawFeed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        let rawKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        let status = SparkleFeedValidationCore.validate(feedURLString: rawFeed, publicEDKey: rawKey)
        self.validationStatus = status
        if status.isReady {
            isFeedConfigured = true
            let controller = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: nil,
                userDriverDelegate: nil
            )
            self.updaterController = controller
            self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
            self.canCheckForUpdates = controller.updater.canCheckForUpdates
            self.canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
                guard let allowed = change.newValue else { return }
                Task { @MainActor [weak self] in
                    self?.canCheckForUpdates = allowed
                }
            }
        }
        #endif
    }

    /// Schedules a single quiet background check after startup if 24 hours have passed since the last check.
    /// Zero polling timers, zero CPU while idle, strictly respects `automaticallyChecksForUpdates`.
    public func scheduleAutomaticCheckIfNeeded() {
        #if DIRECT_DISTRIBUTION
        guard !isFeedConfigured, automaticallyChecksForUpdates else { return }
        scheduledCheckTask?.cancel()
        scheduledCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, self.automaticallyChecksForUpdates else { return }
            let lastTimestamp = UserDefaults.standard.double(forKey: DefaultsKey.lastCheckTimestamp)
            let elapsed = Date().timeIntervalSince1970 - lastTimestamp
            if lastTimestamp == 0 || elapsed >= Self.checkIntervalSeconds {
                self.checkGitHubReleases(interactive: false, onStatus: nil)
            }
        }
        #endif
    }

    /// Triggers an interactive update check from Settings or Command Bar.
    public func checkForUpdates(onStatus: ((String) -> Void)? = nil) {
        #if DIRECT_DISTRIBUTION && canImport(Sparkle)
        if isFeedConfigured, let controller = updaterController {
            controller.checkForUpdates(nil)
            return
        }
        #endif
        checkGitHubReleases(interactive: true, onStatus: onStatus)
    }

    /// Backwards-compatible overload for callers expecting an `onUnconfigured` callback.
    public func checkForUpdates(onUnconfigured: (() -> Void)? = nil) {
        checkForUpdates(onStatus: { _ in onUnconfigured?() })
    }

    /// Opens the native Liquid Glass "What's New & Update" window for the currently available release.
    public func presentUpdateWindow() {
        guard let release = availableUpdate ?? latestGitHubRelease else { return }
        UpdateWindowController.shared.show(release: release, updater: self)
    }

    /// Hides the inline update banner until the next app launch.
    public func dismissBannerForSession() {
        isBannerDismissedForSession = true
    }

    /// Persists the skipped version so banners stay hidden until a newer release ships.
    public func skipVersion(_ version: String) {
        skippedReleaseVersion = version
        isBannerDismissedForSession = true
        UpdateWindowController.shared.close()
    }

    /// Copies the Homebrew upgrade command via `PasteboardCoordinator.shared` (internal marker safe).
    public func copyHomebrewUpgradeCommand() {
        let cmd = homebrewUpgradeCommand
        PasteboardCoordinator.shared.writeData(
            Data(cmd.utf8),
            forType: .string,
            plainTextFallback: cmd,
            isSensitive: false
        )
        lastStatusMessage = "Copied: \(cmd)"
    }

    /// Checks GitHub Releases API (`releases/latest`) with optional `ETag` caching for silent checks.
    public func checkGitHubReleases(interactive: Bool = true, onStatus: ((String) -> Void)? = nil) {
        guard !isCheckingGitHub else { return }
        isCheckingGitHub = true
        if interactive {
            lastStatusMessage = "Checking GitHub Releases…"
        }
        let repo = githubRepoSlug
        let localVersion = currentShortVersion
        let releasesFallbackURL = githubReleasesURL
        let apiURL = makeGitHubURL(host: "api.github.com", path: "/repos/\(repo)/releases/latest")
        let cachedETag = interactive ? nil : UserDefaults.standard.string(forKey: DefaultsKey.lastETag)

        Task { @MainActor [weak self] in
            defer { self?.isCheckingGitHub = false }
            guard let self else { return }

            var request = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("PasteArc/\(localVersion) (macOS)", forHTTPHeaderField: "User-Agent")
            if let cachedETag, !cachedETag.isEmpty {
                request.setValue(cachedETag, forHTTPHeaderField: "If-None-Match")
            }

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let httpResponse = response as? HTTPURLResponse
                let statusCode = httpResponse?.statusCode ?? 0

                if statusCode == 304 {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: DefaultsKey.lastCheckTimestamp)
                    return
                }
                if statusCode == 404 {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: DefaultsKey.lastCheckTimestamp)
                    if interactive {
                        let msg = "No public GitHub release found yet (running v\(localVersion))."
                        self.lastStatusMessage = msg
                        onStatus?(msg)
                    }
                    return
                }
                guard (200...299).contains(statusCode) else {
                    if interactive {
                        let msg = "GitHub Releases returned HTTP \(statusCode). Try again later."
                        self.lastStatusMessage = msg
                        onStatus?(msg)
                    }
                    return
                }

                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: DefaultsKey.lastCheckTimestamp)
                if let etag = httpResponse?.value(forHTTPHeaderField: "ETag"), !etag.isEmpty {
                    UserDefaults.standard.set(etag, forKey: DefaultsKey.lastETag)
                }

                let decoded = try JSONDecoder().decode(GitHubLatestReleasePayload.self, from: data)
                let remoteVersion = Self.normalizedVersion(decoded.tagName)
                let releasePage = URL(string: decoded.htmlUrl) ?? releasesFallbackURL
                let dmgAsset = decoded.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
                let checksumsAsset = decoded.assets.first(where: {
                    let lower = $0.name.lowercased()
                    return lower == "sha256sums.txt" || lower.contains("sha256")
                })

                let info = GitHubReleaseInfo(
                    version: remoteVersion,
                    tagName: decoded.tagName,
                    releasePageURL: releasePage,
                    dmgDownloadURL: dmgAsset.flatMap { URL(string: $0.browserDownloadUrl) },
                    checksumsURL: checksumsAsset.flatMap { URL(string: $0.browserDownloadUrl) },
                    releaseNotes: decoded.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                )
                self.latestGitHubRelease = info

                if Self.isVersion(remoteVersion, newerThan: localVersion) {
                    self.availableUpdate = info
                    self.isBannerDismissedForSession = false
                    let msg = "PasteArc v\(remoteVersion) is available!"
                    self.lastStatusMessage = msg
                    onStatus?(msg)
                    if interactive {
                        UpdateWindowController.shared.show(release: info, updater: self)
                    }
                } else {
                    self.availableUpdate = nil
                    if interactive {
                        let msg = "You're up to date — PasteArc v\(localVersion) is the latest release."
                        self.lastStatusMessage = msg
                        onStatus?(msg)
                    }
                }
            } catch {
                if interactive {
                    let msg = "Couldn't reach GitHub Releases. Check your connection and try again."
                    self.lastStatusMessage = msg
                    onStatus?(msg)
                }
            }
        }
    }

    /// Downloads the release DMG directly in-app with live progress, verifies its SHA-256 checksum
    /// against `SHA256SUMS.txt` when attached, and opens the verified DMG cleanly.
    public func downloadAndVerifyDMG(for release: GitHubReleaseInfo) {
        guard let dmgURL = release.dmgDownloadURL else {
            NSWorkspace.shared.open(release.releasePageURL)
            return
        }
        activeDownloadTask?.cancel()
        downloadState = .downloading(progress: 0)

        activeDownloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var request = URLRequest(url: dmgURL, timeoutInterval: 120)
                request.setValue("PasteArc/\(self.currentShortVersion) (macOS)", forHTTPHeaderField: "User-Agent")

                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(statusCode) else {
                    self.downloadState = .failed("Download failed (HTTP \(statusCode)).")
                    return
                }

                let expectedLength = max(response.expectedContentLength, 0)
                var downloaded = Data()
                if expectedLength > 0, expectedLength < 250_000_000 {
                    downloaded.reserveCapacity(Int(expectedLength))
                }

                var chunk = Data()
                chunk.reserveCapacity(65_536)
                var lastProgressUpdate = Date.distantPast

                for try await byte in bytes {
                    try Task.checkCancellation()
                    chunk.append(byte)
                    if chunk.count >= 65_536 {
                        downloaded.append(chunk)
                        chunk.removeAll(keepingCapacity: true)
                        let now = Date()
                        if expectedLength > 0, now.timeIntervalSince(lastProgressUpdate) >= 0.08 {
                            lastProgressUpdate = now
                            self.downloadState = .downloading(progress: min(Double(downloaded.count) / Double(expectedLength), 0.99))
                        }
                    }
                }
                if !chunk.isEmpty {
                    downloaded.append(chunk)
                }

                self.downloadState = .verifying

                var sha256Verified = false
                if let checksumsURL = release.checksumsURL {
                    let (sumData, sumResponse) = try await URLSession.shared.data(from: checksumsURL)
                    let sumCode = (sumResponse as? HTTPURLResponse)?.statusCode ?? 0
                    if (200...299).contains(sumCode), let sumText = String(data: sumData, encoding: .utf8) {
                        let dmgName = dmgURL.lastPathComponent
                        if let expectedHash = Self.parseSHA256(from: sumText, matchingFilename: dmgName) {
                            let actualHash = SHA256.hash(data: downloaded)
                                .map { String(format: "%02x", $0) }
                                .joined()
                            guard actualHash.caseInsensitiveCompare(expectedHash) == .orderedSame else {
                                self.downloadState = .failed("SHA-256 checksum mismatch. Download discarded for your safety.")
                                return
                            }
                            sha256Verified = true
                        }
                    }
                }

                let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                    ?? FileManager.default.temporaryDirectory
                let destination = downloadsDir.appendingPathComponent(dmgURL.lastPathComponent)
                try downloaded.write(to: destination, options: .atomic)

                self.downloadState = .ready(fileURL: destination, sha256Verified: sha256Verified)
                NSWorkspace.shared.open(destination)
            } catch is CancellationError {
                self.downloadState = .idle
            } catch {
                self.downloadState = .failed("Download failed: \(error.localizedDescription)")
            }
        }
    }

    public func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        downloadState = .idle
    }

    /// Parses a standard `shasum -a 256` line (`<64-hex>  <filename>`) for a target asset filename.
    public static func parseSHA256(from checksumsText: String, matchingFilename filename: String) -> String? {
        for rawLine in checksumsText.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            let name = String(parts.last ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "* \t"))
            if hash.count == 64, (name == filename || name.hasSuffix("/\(filename)")) {
                return hash.lowercased()
            }
        }
        return nil
    }

    /// Strips a leading `v` / `V` and any pre-release suffix for numeric SemVer comparison.
    public static func normalizedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutPrefix = (trimmed.hasPrefix("v") || trimmed.hasPrefix("V"))
            ? String(trimmed.dropFirst())
            : trimmed
        return withoutPrefix.split(separator: "-", maxSplits: 1).first.map(String.init) ?? withoutPrefix
    }

    /// Pure numeric SemVer comparison (`1.2.0` > `1.1.9`, `1.0.1` > `1.0.0`).
    public static func isVersion(_ remote: String, newerThan local: String) -> Bool {
        let rParts = normalizedVersion(remote).split(separator: ".").compactMap { Int($0) }
        let lParts = normalizedVersion(local).split(separator: ".").compactMap { Int($0) }
        let count = max(rParts.count, lParts.count)
        guard count > 0 else { return false }
        for i in 0..<count {
            let rv = i < rParts.count ? rParts[i] : 0
            let lv = i < lParts.count ? lParts[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}

private struct GitHubLatestReleasePayload: Decodable {
    let tagName: String
    let htmlUrl: String
    let body: String?
    let assets: [Asset]

    struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadUrl = "browser_download_url"
        }
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlUrl = "html_url"
        case body
        case assets
    }
}
