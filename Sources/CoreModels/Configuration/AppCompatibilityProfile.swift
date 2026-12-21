import Foundation

/// Controls how aggressively PasteArc reads `NSPasteboard` representations from a given source application.
public enum AppCaptureMode: String, Codable, Hashable, Sendable {
    /// Standard high-fidelity capture (files, images, rich containers, multi-UTI proprietary objects, text).
    case full
    /// Safe mode for apps with heavy lazy `NSPasteboardItemDataProvider`s (e.g. Adobe Creative Cloud, Excel):
    /// reads only lightweight `NSColor` or plain UTF-8 text without triggering PDF/TIFF/AICB/PSD/XML rasterization.
    case safeTextOnly
    /// Completely ignores clipboard updates from this app without reading any pasteboard data (Zero-Read).
    case ignore
}

/// Per-application timing profile for reliable synthetic paste delivery without dropped or swallowed keystrokes.
public struct AppPasteTimingProfile: Equatable, Sendable {
    public let settleDelayMs: Int
    public let keyHoldMs: Int
    public let category: String

    public init(settleDelayMs: Int, keyHoldMs: Int, category: String) {
        self.settleDelayMs = settleDelayMs
        self.keyHoldMs = keyHoldMs
        self.category = category
    }

    public static let nativeFast = AppPasteTimingProfile(settleDelayMs: 18, keyHoldMs: 12, category: "Native Fast")
    public static let terminal = AppPasteTimingProfile(settleDelayMs: 25, keyHoldMs: 16, category: "Terminal")
    public static let standard = AppPasteTimingProfile(settleDelayMs: 30, keyHoldMs: 14, category: "Standard")
    public static let chromiumElectron = AppPasteTimingProfile(settleDelayMs: 45, keyHoldMs: 18, category: "Chromium/Electron")
    public static let heavyIDEOrVM = AppPasteTimingProfile(settleDelayMs: 65, keyHoldMs: 22, category: "Heavy/VM/Office")
}

/// Curated macOS application compatibility profiles for clipboard capture and direct auto-paste timing.
public enum AppCompatibilityDefaults {
    /// Bundle ID prefixes of creative suites whose lazy pasteboard providers stall or break Paste-in-Place
    /// if eagerly read on every Cmd+C.
    public static let safeModeBundleIDPrefixes: [String] = [
        "com.adobe."
    ]

    /// Exact bundle IDs whose internal pasteboard state (e.g. Excel marching ants / Paste Special)
    /// is disrupted when third-party apps eagerly materialize heavy tabular/XML pasteboard types.
    public static let safeModeExactBundleIDs: Set<String> = [
        "com.microsoft.Excel"
    ]

    public static let nativeFastExactBundleIDs: Set<String> = [
        "com.apple.Notes",
        "com.apple.TextEdit",
        "com.apple.dt.Xcode",
        "com.apple.mail",
        "com.apple.Safari",
        "com.apple.MobileSMS",
        "com.apple.reminders"
    ]

    public static let nativeFastPrefixes: [String] = [
        "com.apple.iWork."
    ]

    public static let terminalExactBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty"
    ]

    public static let chromiumElectronExactBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.tinyspeck.slackmacgap",
        "notion.id",
        "com.linear",
        "md.obsidian",
        "com.hnc.Discord",
        "com.figma.Desktop",
        "com.openai.chat",
        "com.anthropic.claudefordesktop"
    ]

    public static let chromiumElectronPrefixes: [String] = [
        "com.todesktop."
    ]

    /// Virtualization, remote desktop, Office, Adobe, and JVM-based IDE prefixes that need slightly longer
    /// focus-settle time after PasteArc dismisses before receiving synthetic Cmd+V.
    public static let slowActivationBundleIDPrefixes: [String] = [
        "com.jetbrains.",
        "com.parallels.",
        "com.vmware.",
        "com.adobe."
    ]

    public static let slowActivationExactBundleIDs: Set<String> = [
        "com.utmapp.UTM",
        "com.microsoft.rdc.macos",
        "com.apple.ScreenSharing",
        "com.teamviewer.TeamViewer",
        "com.philandro.anydesk",
        "com.microsoft.Excel",
        "com.microsoft.Word",
        "com.microsoft.Powerpoint"
    ]

    /// Returns the recommended capture mode for a source application bundle ID.
    public static func defaultCaptureMode(
        forBundleID bundleID: String?,
        safeModeForCreativeApps: Bool
    ) -> AppCaptureMode {
        guard safeModeForCreativeApps, let bundleID, !bundleID.isEmpty else {
            return .full
        }
        if safeModeExactBundleIDs.contains(bundleID) {
            return .safeTextOnly
        }
        if safeModeBundleIDPrefixes.contains(where: { bundleID.hasPrefix($0) }) {
            return .safeTextOnly
        }
        return .full
    }

    /// Returns the full data-driven timing profile for synthetic auto-paste into a target application.
    public static func pasteTimingProfile(forBundleID bundleID: String?) -> AppPasteTimingProfile {
        guard let bundleID, !bundleID.isEmpty else { return .standard }
        if slowActivationExactBundleIDs.contains(bundleID)
            || slowActivationBundleIDPrefixes.contains(where: { bundleID.hasPrefix($0) }) {
            return .heavyIDEOrVM
        }
        if chromiumElectronExactBundleIDs.contains(bundleID)
            || chromiumElectronPrefixes.contains(where: { bundleID.hasPrefix($0) }) {
            return .chromiumElectron
        }
        if terminalExactBundleIDs.contains(bundleID) {
            return .terminal
        }
        if nativeFastExactBundleIDs.contains(bundleID)
            || nativeFastPrefixes.contains(where: { bundleID.hasPrefix($0) }) {
            return .nativeFast
        }
        return .standard
    }

    /// Returns the recommended post-activation settle delay (in milliseconds) before firing synthetic Cmd+V.
    public static func recommendedAutoPasteDelayMs(forBundleID bundleID: String?) -> Int {
        pasteTimingProfile(forBundleID: bundleID).settleDelayMs
    }
}
