import AppKit
import Foundation
import Observation
import AppCore
#if DIRECT_DISTRIBUTION && canImport(Sparkle)
import Sparkle
#endif

/// Clean, zero-noise Sparkle 2 (MIT) software update controller for Direct Distribution builds.
/// Activates `SPUStandardUpdaterController` only when BOTH an HTTPS `SUFeedURL` AND a valid 32-byte
/// Base64 EdDSA `SUPublicEDKey` are configured in `Info.plist`, and stays completely silent and offline
/// during local development or unconfigured direct builds.
@MainActor
@Observable
public final class SparkleUpdaterController {
    public static let shared = SparkleUpdaterController()

    public private(set) var validationStatus: SparkleFeedValidationCore.Status = .unconfigured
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

    /// Clean, user-friendly status copy for Settings and menus (never leaks raw Info.plist key names).
    public var unconfiguredUserMessage: String {
        switch validationStatus {
        case .valid:
            return "Automatic updates are active."
        case .unconfigured:
            return "Automatic updates aren't enabled in this local build yet. You're running v\(currentVersionString)."
        case .insecureFeedScheme:
            return "Update check paused: the update feed must use a secure HTTPS connection."
        case .invalidFeedURL, .missingOrInvalidPublicEDKey:
            return "Update signature configuration is incomplete for this build. Re-download the latest signed release."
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

    /// Triggers an interactive Sparkle update check when a signed HTTPS appcast feed is configured.
    /// Calls `onUnconfigured` if the build is not configured for remote Sparkle checks.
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
