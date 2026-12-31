import Foundation

/// Centralized, type-safe UserDefaults persistence layer for PasteArc.
/// Eliminates scattered raw `UserDefaults.standard` string literals across `AppCoordinator`.
public enum SettingsStore {
    public enum Key: String {
        case autoPasteEnabled = "PasteArc.autoPasteEnabled"
        case dismissAccessibilityBanner = "PasteArc.dismissAccessibilityBanner"
        case hadAccessibilityPermissionBefore = "PasteArc.hadAccessibilityPermissionBefore"
        case defaultPlainTextPaste = "PasteArc.defaultPlainTextPaste"
        case singleClickToCopy = "PasteArc.singleClickToCopy"
        case excludedBundleIDs = "PasteArc.excludedBundleIDs"
        case secretAutoExpireSeconds = "PasteArc.secretAutoExpireSeconds"
        case autoDetectSecretsEnabled = "PasteArc.autoDetectSecretsEnabled"
        case safeModeForCreativeApps = "PasteArc.safeModeForCreativeApps"
        case ignoreUniversalClipboard = "PasteArc.ignoreUniversalClipboard"
        case viewMode = "PasteArc.viewMode"
        case surfaceAppearance = "PasteArc.surfaceAppearance"
        case colorThemeMode = "PasteArc.colorThemeMode"
        case isWindowPinned = "PasteArc.isWindowPinned"
        case isCompactDensity = "PasteArc.isCompactDensity"
        case showScrollbars = "PasteArc.showScrollbars"
        case showShortcutHints = "PasteArc.showShortcutHints"
        case retentionPolicy = "PasteArc.retentionPolicy"
        case shortcutConfig = "PasteArc.shortcutConfig"
        case hideInScreenSharing = "PasteArc.hideInScreenSharing"
        case showInDock = "PasteArc.showInDock"
        case showInMenuBar = "PasteArc.showInMenuBar"
        case soundFeedbackEnabled = "PasteArc.soundFeedbackEnabled"
        case soundVolumePercent = "PasteArc.soundVolumePercent"
        case revolverSoundEnabled = "PasteArc.revolverSoundEnabled"
        case hapticFeedbackEnabled = "PasteArc.hapticFeedbackEnabled"
        case hapticFeedbackStrength = "PasteArc.hapticFeedbackStrength"
        case userFontScale = "PasteArc.userFontScale"
        case watchedScreenshotsPath = "PasteArc.watchedScreenshotsPath"
        case watchedScreenshotsBookmark = "PasteArc.watchedScreenshotsBookmark"
        case usageCounts = "PasteArc.usageCounts"
        case spotlightIndexingEnabled = "PasteArc.spotlightIndexingEnabled"
        case requireTouchIDForSecrets = "PasteArc.requireTouchIDForSecrets"
        case contextAutoRulesEnabled = "PasteArc.contextAutoRulesEnabled"
        case contextPasteRules = "PasteArc.contextPasteRules"
        case inlineTextHookMode = "PasteArc.inlineTextHookMode"
        case lastActiveInlineHookMode = "PasteArc.lastActiveInlineHookMode"
        case inlineHookMutedBundleIDs = "PasteArc.inlineHookMutedBundleIDs"
        case revolverEnabled = "PasteArc.revolverEnabled"
        case revolverShowItemIcons = "PasteArc.revolverShowItemIcons"
        case airClipConfig = "PasteArc.airClipConfig"
        case pasteSequenceEnabled = "PasteArc.pasteSequenceEnabled"
        case autoOCREnabled = "PasteArc.autoOCREnabled"
        case showSmartPinboards = "PasteArc.showSmartPinboards"
        case storageMaxBytes = "PasteArc.storageMaxBytes"
        case storageMaxUnpinnedItems = "PasteArc.storageMaxUnpinnedItems"
        case lastBackupDate = "PasteArc.lastBackupDate"
        case hasCompletedFeatureGuide = "PasteArc.hasCompletedFeatureGuide"
        case savedWindowWidth = "PasteArc.savedWindowWidth"
        case savedStageAnchorNormalized = "PasteArc.savedStageAnchorNormalized"
        case legacyWindowTopOrigin = "PasteArc.savedWindowTopOrigin"
        case legacyWindowFrame = "PasteArc.savedWindowFrame"
        case seqDelimiter = "PasteArc.seq.delimiter"
        case seqCustomDelimiter = "PasteArc.seq.customDelimiter"
        case seqRemoveAfterPaste = "PasteArc.seq.removeAfterPaste"
        case seqOrderMode = "PasteArc.seq.orderMode"
        case seqPace = "PasteArc.seq.pace"
        case seqAlwaysPlainText = "PasteArc.seq.alwaysPlainText"
        case seqAppAwareDelimiter = "PasteArc.seq.appAwareDelimiter"
        case seqAutoClearIdleMinutes = "PasteArc.seq.autoClearIdleMinutes"
        case revolverShortcutMigratedFromOptCmdV = "PasteArc.revolverShortcutMigratedFromOptCmdV"
        case seqHudPosition = "PasteArc.seq.hudPosition"
        case seqHudDensity = "PasteArc.seq.hudDensity"
        case seqAutoDimHUD = "PasteArc.seq.autoDimHUD"
        case seqPlayCompletionCue = "PasteArc.seq.playCompletionCue"
        case seqHudPositionMigratedTopCenter = "PasteArc.seq.hudPositionMigratedTopCenter"
        case finderCutEnabled = "PasteArc.finderCut.enabled"
        case finderCutShowHUD = "PasteArc.finderCut.showHUD"
        case finderCutStickyMiniPill = "PasteArc.finderCut.stickyMiniPill"
        case finderCutHUDPosition = "PasteArc.finderCut.hudPosition"
        case finderCutHUDSize = "PasteArc.finderCut.hudSize"
        case finderCutHapticFeedback = "PasteArc.finderCut.hapticFeedback"
        case finderCutCancelOnEscape = "PasteArc.finderCut.cancelOnEscape"
        case finderCutSkipHistory = "PasteArc.finderCut.skipHistory"
        case burnCopyEnabled = "PasteArc.burnCopy.enabled"
        case burnCopyTimeoutSeconds = "PasteArc.burnCopy.timeoutSeconds"
        case customStoragePath = "PasteArc.customStoragePath"
        case customStorageBookmark = "PasteArc.customStorageBookmark"
    }

    /// Removes all persisted PasteArc UserDefaults preferences during Factory Reset
    /// (including updater metadata keys).
    public static func resetAllPreferences() {
        let updaterKeys: Set<String> = [
            "PasteArcAutoCheckUpdates",
            "PasteArcLastUpdateCheckTimestamp",
            "PasteArcLastUpdateETag",
            "PasteArcSkippedReleaseVersion"
        ]
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("PasteArc.") || updaterKeys.contains(key) {
            defaults.removeObject(forKey: key)
        }
        defaults.synchronize()
    }

    /// Removes persisted PasteArc preference keys while preserving storage location pointers,
    /// onboarding completion, accessibility history, usage counts, and backup metadata.
    public static func resetPreferencesKeepingDataAndStorage() {
        let preservedKeys: Set<String> = [
            Key.customStoragePath.rawValue,
            Key.customStorageBookmark.rawValue,
            Key.hasCompletedFeatureGuide.rawValue,
            Key.hadAccessibilityPermissionBefore.rawValue,
            Key.usageCounts.rawValue,
            Key.lastBackupDate.rawValue,
            Key.revolverShortcutMigratedFromOptCmdV.rawValue,
            Key.seqHudPositionMigratedTopCenter.rawValue
        ]
        let resettableUpdaterKeys: Set<String> = [
            "PasteArcAutoCheckUpdates",
            "PasteArcSkippedReleaseVersion"
        ]
        for key in defaults.dictionaryRepresentation().keys {
            if preservedKeys.contains(key) { continue }
            if key.hasPrefix("PasteArc.") || resettableUpdaterKeys.contains(key) {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.synchronize()
    }

    private static var defaults: UserDefaults { .standard }

    public static func hasValue(for key: Key) -> Bool {
        defaults.object(forKey: key.rawValue) != nil
    }

    public static func remove(for key: Key) {
        defaults.removeObject(forKey: key.rawValue)
    }

    public static func bool(for key: Key, default defaultValue: Bool = false) -> Bool {
        defaults.object(forKey: key.rawValue) != nil ? defaults.bool(forKey: key.rawValue) : defaultValue
    }

    public static func int(for key: Key, default defaultValue: Int) -> Int {
        defaults.object(forKey: key.rawValue) != nil ? defaults.integer(forKey: key.rawValue) : defaultValue
    }

    public static func set(_ value: Int, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    public static func int64(for key: Key, default defaultValue: Int64) -> Int64 {
        guard let num = defaults.object(forKey: key.rawValue) as? NSNumber else { return defaultValue }
        return num.int64Value
    }

    public static func set(_ value: Int64, for key: Key) {
        defaults.set(NSNumber(value: value), forKey: key.rawValue)
    }

    public static func set(_ value: Bool, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    public static func double(for key: Key, default defaultValue: Double) -> Double {
        defaults.object(forKey: key.rawValue) != nil ? defaults.double(forKey: key.rawValue) : defaultValue
    }

    public static func set(_ value: Double, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    public static func string(for key: Key) -> String? {
        defaults.string(forKey: key.rawValue)
    }

    public static func set(_ value: String?, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    public static func stringArray(for key: Key) -> [String]? {
        defaults.stringArray(forKey: key.rawValue)
    }

    public static func set(_ value: [String], for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    public static func data(for key: Key) -> Data? {
        defaults.data(forKey: key.rawValue)
    }

    public static func set(_ value: Data?, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    public static func dictionary(for key: Key) -> [String: Any]? {
        defaults.dictionary(forKey: key.rawValue)
    }

    public static func set(_ value: [String: Int], for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }
}
