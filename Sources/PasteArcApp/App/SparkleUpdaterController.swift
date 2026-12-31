import AppKit
import Foundation
import Observation
import AppCore
#if DIRECT_DISTRIBUTION && canImport(Sparkle)
import Sparkle
#endif

/// Snapshot of the latest GitHub Release returned by the lightweight on-demand updater.
public struct GitHubReleaseInfo: Sendable, Equatable {
    public let version: String
    public let tagName: String
    public let releasePageURL: URL
    public let dmgDownloadURL: URL?
    public let releaseNotes: String

    public var primaryDownloadURL: URL {
        dmgDownloadURL ?? releasePageURL
    }
}

/// Unified software update controller for PasteArc:
/// 1. When both an HTTPS `SUFeedURL` and a valid 32-byte Base64 EdDSA `SUPublicEDKey` are configured
///    in `Info.plist`, delegates to Sparkle 2 (`SPUStandardUpdaterController`).
/// 2. Otherwise (standard open-source GitHub Releases & Homebrew distribution), performs an explicit,
///    zero-telemetry on-demand check against GitHub Releases API only when the user clicks
///    "Check for Updates…" — keeping 0% idle CPU and zero background network calls.
@MainActor
@Observable
public final class SparkleUpdaterController {
    public static let shared = SparkleUpdaterController()

    public private(set) var validationStatus: SparkleFeedValidationCore.Status = .unconfigured
    public private(set) var isFeedConfigured: Bool = false
    public private(set) var canCheckForUpdates: Bool = false
    public private(set) var isCheckingGitHub: Bool = false
    public private(set) var latestGitHubRelease: GitHubReleaseInfo?
    public private(set) var lastStatusMessage: String?

    public var automaticallyChecksForUpdates: Bool = true {
        didSet {
            #if DIRECT_DISTRIBUTION && canImport(Sparkle)
            updaterController?.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            #endif
        }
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
            return "Checks GitHub Releases on demand (no background telemetry). You're running v\(currentVersionString)."
        case .insecureFeedScheme:
            return "Update check paused: the update feed must use a secure HTTPS connection."
        case .invalidFeedURL, .missingOrInvalidPublicEDKey:
            return "Using GitHub Releases for manual update checks. You're running v\(currentVersionString)."
        }
    }

    private init() {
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

    /// Triggers an interactive update check:
    /// - Uses Sparkle 2 if a signed HTTPS appcast feed is configured.
    /// - Otherwise checks GitHub Releases (`releases/latest`) on demand and reports the result cleanly.
    public func checkForUpdates(onStatus: ((String) -> Void)? = nil) {
        #if DIRECT_DISTRIBUTION && canImport(Sparkle)
        if isFeedConfigured, let controller = updaterController {
            controller.checkForUpdates(nil)
            return
        }
        #endif
        checkGitHubReleases(onStatus: onStatus)
    }

    /// Backwards-compatible overload for callers expecting an `onUnconfigured` callback.
    public func checkForUpdates(onUnconfigured: (() -> Void)? = nil) {
        checkForUpdates(onStatus: { _ in onUnconfigured?() })
    }

    /// Checks GitHub Releases API (`releases/latest`) explicitly on user request.
    public func checkGitHubReleases(onStatus: ((String) -> Void)? = nil) {
        guard !isCheckingGitHub else { return }
        isCheckingGitHub = true
        lastStatusMessage = "Checking GitHub Releases…"
        let repo = githubRepoSlug
        let localVersion = currentShortVersion
        let releasesFallbackURL = githubReleasesURL
        let apiURL = makeGitHubURL(host: "api.github.com", path: "/repos/\(repo)/releases/latest")

        Task { @MainActor [weak self] in
            defer { self?.isCheckingGitHub = false }
            guard let self else { return }

            var request = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("PasteArc/\(localVersion) (macOS)", forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                if statusCode == 404 {
                    let msg = "No public GitHub release found yet (running v\(localVersion))."
                    self.lastStatusMessage = msg
                    onStatus?(msg)
                    return
                }
                guard (200...299).contains(statusCode) else {
                    let msg = "GitHub Releases returned HTTP \(statusCode). Try again later."
                    self.lastStatusMessage = msg
                    onStatus?(msg)
                    return
                }

                let decoded = try JSONDecoder().decode(GitHubLatestReleasePayload.self, from: data)
                let remoteVersion = Self.normalizedVersion(decoded.tagName)
                let releasePage = URL(string: decoded.htmlUrl) ?? releasesFallbackURL
                let dmgAsset = decoded.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
                let dmgURL = dmgAsset.flatMap { URL(string: $0.browserDownloadUrl) }

                let info = GitHubReleaseInfo(
                    version: remoteVersion,
                    tagName: decoded.tagName,
                    releasePageURL: releasePage,
                    dmgDownloadURL: dmgURL,
                    releaseNotes: decoded.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                )
                self.latestGitHubRelease = info

                if Self.isVersion(remoteVersion, newerThan: localVersion) {
                    let msg = "PasteArc v\(remoteVersion) is available!"
                    self.lastStatusMessage = msg
                    onStatus?(msg)
                    self.presentUpdateAvailableAlert(for: info, localVersion: localVersion)
                } else {
                    let msg = "You're up to date — PasteArc v\(localVersion) is the latest release."
                    self.lastStatusMessage = msg
                    onStatus?(msg)
                }
            } catch {
                let msg = "Couldn't reach GitHub Releases. Check your connection and try again."
                self.lastStatusMessage = msg
                onStatus?(msg)
            }
        }
    }

    private func presentUpdateAvailableAlert(for release: GitHubReleaseInfo, localVersion: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "PasteArc v\(release.version) is Available"
        let trimmedNotes = release.releaseNotes.isEmpty
            ? "You are currently running v\(localVersion)."
            : String(release.releaseNotes.prefix(500))
        alert.informativeText = "Installed: v\(localVersion) → Latest: v\(release.version)\n\n\(trimmedNotes)"
        alert.addButton(withTitle: release.dmgDownloadURL != nil ? "Download DMG" : "Open Release Page")
        alert.addButton(withTitle: "Copy Homebrew Upgrade")
        alert.addButton(withTitle: "Later")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(release.primaryDownloadURL)
        case .alertSecondButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(homebrewUpgradeCommand, forType: .string)
            lastStatusMessage = "Copied: \(homebrewUpgradeCommand)"
        default:
            break
        }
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
