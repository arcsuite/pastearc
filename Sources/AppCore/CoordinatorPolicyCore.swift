import Foundation
import ContentIntelligence
import CoreModels

/// Pure ambient capture-pulse RGB tint classifier (zero AppKit / Coordinator coupling).
public enum CapturePulseTintCore: Sendable {
    public struct RGBTint: Equatable, Sendable {
        public let r: Double
        public let g: Double
        public let b: Double

        public init(r: Double, g: Double, b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }
    }

    public static func tint(for item: ClipItem, detectedColor: ColorValue?) -> RGBTint {
        if item.sensitivity == .sensitiveSecret {
            return RGBTint(r: 1.0, g: 0.62, b: 0.04)
        }
        if item.kind == .color, let c = detectedColor {
            return RGBTint(r: c.red, g: c.green, b: c.blue)
        }
        switch item.kind {
        case .code: return RGBTint(r: 0.35, g: 0.34, b: 0.84)
        case .url: return RGBTint(r: 0.19, g: 0.69, b: 0.78)
        case .image: return RGBTint(r: 0.69, g: 0.32, b: 0.87)
        case .file: return RGBTint(r: 1.0, g: 0.58, b: 0.0)
        case .richText, .plainText, .color: return RGBTint(r: 0.04, g: 0.52, b: 1.0)
        }
    }
}

/// Pure smart-dismissal policy deciding whether the main floating stage should auto-hide on focus loss.
public enum DismissalPolicyCore: Sendable {
    public static func shouldAutoDismissOnFocusLoss(
        isWindowPinned: Bool,
        isEditingClip: Bool,
        isEditingInsideInspector: Bool,
        hasTemplateToFill: Bool,
        showNewSnippetSheet: Bool,
        showFeatureGuide: Bool,
        hasLightboxImage: Bool,
        isEditingSequenceInlineText: Bool
    ) -> Bool {
        !isWindowPinned
            && !isEditingClip
            && !isEditingInsideInspector
            && !hasTemplateToFill
            && !showNewSnippetSheet
            && !showFeatureGuide
            && !hasLightboxImage
            && !isEditingSequenceInlineText
    }
}

/// Pure bounded usage-frequency counter for "Most Used" grouping (deterministic LRU/top-K cap).
public enum UsageCounterCore: Sendable {
    public static func increment(
        clipID: UUID,
        in counts: [String: Int],
        maxEntries: Int = 1000,
        trimTo: Int = 600
    ) -> [String: Int] {
        var next = counts
        let key = clipID.uuidString
        next[key, default: 0] += 1
        if next.count > maxEntries {
            let trimmed = next.sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }.prefix(trimTo)
            return Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        return next
    }
}

/// Pure chronological arbitrator deciding whether `⌘Z` should restore a deleted Pinboard or deleted clips.
public enum UndoArbitratorCore: Sendable {
    public enum Target: Equatable, Sendable {
        case pinboard
        case clips
        case none
    }

    public static func chooseTarget(
        lastPinboardDeletedAt: Date?,
        lastClipBatchDeletedAt: Date?
    ) -> Target {
        switch (lastPinboardDeletedAt, lastClipBatchDeletedAt) {
        case (nil, nil):
            return .none
        case (.some, nil):
            return .pinboard
        case (nil, .some):
            return .clips
        case (.some(let pbDate), .some(let clipDate)):
            return pbDate >= clipDate ? .pinboard : .clips
        }
    }
}

/// Pure Sparkle 2 appcast & EdDSA public-key configuration validator (enforces HTTPS + valid 32-byte Ed25519 key).
public enum SparkleFeedValidationCore: Sendable {
    public enum Status: Equatable, Sendable {
        case valid(URL)
        case unconfigured
        case insecureFeedScheme(String)
        case invalidFeedURL
        case missingOrInvalidPublicEDKey

        public var isReady: Bool {
            if case .valid = self { return true }
            return false
        }
    }

    public static func validate(feedURLString: String?, publicEDKey: String?) -> Status {
        let rawFeed = feedURLString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawKey = publicEDKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if rawFeed.isEmpty && rawKey.isEmpty {
            return .unconfigured
        }
        guard !rawFeed.isEmpty,
              let url = URL(string: rawFeed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host,
              !host.isEmpty else {
            return .invalidFeedURL
        }
        guard scheme == "https" else {
            return .insecureFeedScheme(scheme)
        }
        guard !rawKey.isEmpty,
              let keyData = Data(base64Encoded: rawKey),
              keyData.count == 32 else {
            return .missingOrInvalidPublicEDKey
        }
        return .valid(url)
    }
}
