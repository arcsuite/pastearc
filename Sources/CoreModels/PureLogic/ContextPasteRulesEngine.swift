import Foundation

/// Smart per-destination-app transformation applied automatically on paste when Context-Aware Auto-Rules are enabled.
public enum ContextPasteRuleAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case forcePlainText
    case shellEscapePath
    case colorToHex
    case stripURLTrackers
    case trimWhitespace

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .forcePlainText: "Paste as Plain Text"
        case .shellEscapePath: "Shell-Escaped Path"
        case .colorToHex: "Convert Color to HEX"
        case .stripURLTrackers: "Strip URL Trackers"
        case .trimWhitespace: "Trim Whitespace"
        }
    }

    public var shortBadge: String {
        switch self {
        case .forcePlainText: "Plain"
        case .shellEscapePath: "Shell Path"
        case .colorToHex: "HEX"
        case .stripURLTrackers: "Clean URL"
        case .trimWhitespace: "Trim"
        }
    }
}

/// Configurable destination-app auto-rule.
public struct ContextPasteRule: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var appDisplayName: String
    public var bundleIDs: [String]
    public var targetKind: ClipContentKind
    public var action: ContextPasteRuleAction
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        appDisplayName: String,
        bundleIDs: [String],
        targetKind: ClipContentKind,
        action: ContextPasteRuleAction,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.appDisplayName = appDisplayName
        self.bundleIDs = bundleIDs
        self.targetKind = targetKind
        self.action = action
        self.isEnabled = isEnabled
    }
}

/// Pure, 100% offline rule matcher for Context-Aware Auto-Rules.
public enum ContextPasteRulesEngine: Sendable {
    public static let defaultRules: [ContextPasteRule] = [
        ContextPasteRule(
            appDisplayName: "Terminals (Terminal, iTerm2, Warp, Ghostty)",
            bundleIDs: [
                "com.apple.Terminal",
                "com.googlecode.iterm2",
                "dev.warp.Warp-Stable",
                "com.mitchellh.ghostty",
                "net.kovidgoyal.kitty",
                "co.zeit.hyper"
            ],
            targetKind: .file,
            action: .shellEscapePath,
            isEnabled: true
        ),
        ContextPasteRule(
            appDisplayName: "Terminals (Plain Text)",
            bundleIDs: [
                "com.apple.Terminal",
                "com.googlecode.iterm2",
                "dev.warp.Warp-Stable",
                "com.mitchellh.ghostty",
                "net.kovidgoyal.kitty",
                "co.zeit.hyper"
            ],
            targetKind: .richText,
            action: .forcePlainText,
            isEnabled: true
        ),
        ContextPasteRule(
            appDisplayName: "Design Tools (Figma, Sketch, Photoshop)",
            bundleIDs: [
                "com.figma.Desktop",
                "com.bohemiancoding.sketch3",
                "com.adobe.Photoshop"
            ],
            targetKind: .color,
            action: .colorToHex,
            isEnabled: true
        ),
        ContextPasteRule(
            appDisplayName: "Messaging (Slack, Discord, Telegram, WhatsApp)",
            bundleIDs: [
                "com.tinyspeck.slackmacgap",
                "com.hnc.Discord",
                "ru.keepcoder.Telegram",
                "net.whatsapp.WhatsApp"
            ],
            targetKind: .url,
            action: .stripURLTrackers,
            isEnabled: true
        )
    ]

    /// Finds the first enabled rule matching both the destination app's bundle identifier and the clip's content kind.
    public static func match(
        for kind: ClipContentKind,
        destinationBundleID: String?,
        rules: [ContextPasteRule]
    ) -> ContextPasteRule? {
        guard let rawBundle = destinationBundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawBundle.isEmpty else {
            return nil
        }
        return rules.first { rule in
            guard rule.isEnabled, rule.targetKind == kind else { return false }
            return rule.bundleIDs.contains { $0.localizedCaseInsensitiveCompare(rawBundle) == .orderedSame }
        }
    }
}
