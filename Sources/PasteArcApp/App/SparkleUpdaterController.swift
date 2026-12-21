import AppKit
import Foundation
import Observation
#if DIRECT_DISTRIBUTION && canImport(Sparkle)
import Sparkle
#endif

/// Clean, zero-noise Sparkle 2 (MIT) software update controller for Direct Distribution builds.
/// Automatically activates `SPUStandardUpdaterController` once `SUFeedURL` is configured in `Info.plist`,
/// and stays completely silent and offline during local development when no appcast feed is set.
@MainActor
@Observable
public final class SparkleUpdaterController {
    public static let shared = SparkleUpdaterController()

    public private(set) var isFeedConfigured: Bool = false
    public private(set) var canCheckForUpdates: Bool = false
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

    public var currentVersionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    private init() {
        #if DIRECT_DISTRIBUTION && canImport(Sparkle)
        let rawFeed = (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let url = URL(string: rawFeed),
           let scheme = url.scheme?.lowercased(),
           (scheme == "https" || scheme == "http"),
           url.host != nil {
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

    /// Triggers an interactive Sparkle update check when an appcast feed is configured.
    /// Calls `onUnconfigured` if `SUFeedURL` has not been set in `Info.plist` yet.
    public func checkForUpdates(onUnconfigured: (() -> Void)? = nil) {
        #if DIRECT_DISTRIBUTION && canImport(Sparkle)
        guard isFeedConfigured, let controller = updaterController else {
            onUnconfigured?()
            return
        }
        controller.checkForUpdates(nil)
        #else
        onUnconfigured?()
        #endif
    }
}
