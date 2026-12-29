import Foundation
import Observation
import AppCore
import CoreModels
import PasteDispatch
import PrivacyShield
import StorageEngine
import PlatformServices

/// Single Source of Truth for all persisted PasteArc user preferences backed by `SettingsStore`.
/// Centralizes persistence hydration, encoding, and audio/haptic invariants so `AppCoordinator`
/// stays focused on orchestration without mutually-mutating `didSet` chains.
@MainActor
@Observable
public final class UserPreferencesStore {
    public static let supportedSoundVolumeLevels: [Int] = [0, 25, 50, 75, 100]

    public static func snapSoundVolume(_ raw: Int) -> Int {
        supportedSoundVolumeLevels.min(by: { abs($0 - raw) < abs($1 - raw) }) ?? 100
    }

    // MARK: - Core Behavior & Feature Toggles

    public var autoPasteEnabled: Bool {
        didSet { SettingsStore.set(autoPasteEnabled, for: .autoPasteEnabled) }
    }
    public var revolverEnabled: Bool {
        didSet { SettingsStore.set(revolverEnabled, for: .revolverEnabled) }
    }
    public var revolverShowItemIcons: Bool {
        didSet { SettingsStore.set(revolverShowItemIcons, for: .revolverShowItemIcons) }
    }
    public var pasteSequenceEnabled: Bool {
        didSet { SettingsStore.set(pasteSequenceEnabled, for: .pasteSequenceEnabled) }
    }
    public var finderCutEnabled: Bool {
        didSet { SettingsStore.set(finderCutEnabled, for: .finderCutEnabled) }
    }
    public var finderCutShowHUD: Bool {
        didSet { SettingsStore.set(finderCutShowHUD, for: .finderCutShowHUD) }
    }
    public var finderCutStickyMiniPill: Bool {
        didSet { SettingsStore.set(finderCutStickyMiniPill, for: .finderCutStickyMiniPill) }
    }
    public var finderCutHUDPosition: FinderCutHUDPosition {
        didSet { SettingsStore.set(finderCutHUDPosition.rawValue, for: .finderCutHUDPosition) }
    }
    public var finderCutHUDSize: FinderCutHUDSize {
        didSet { SettingsStore.set(finderCutHUDSize.rawValue, for: .finderCutHUDSize) }
    }
    public var finderCutHapticFeedback: Bool {
        didSet { SettingsStore.set(finderCutHapticFeedback, for: .finderCutHapticFeedback) }
    }
    public var finderCutCancelOnEscape: Bool {
        didSet { SettingsStore.set(finderCutCancelOnEscape, for: .finderCutCancelOnEscape) }
    }
    public var finderCutSkipHistory: Bool {
        didSet { SettingsStore.set(finderCutSkipHistory, for: .finderCutSkipHistory) }
    }
    public var autoOCREnabled: Bool {
        didSet { SettingsStore.set(autoOCREnabled, for: .autoOCREnabled) }
    }
    public var showSmartPinboards: Bool {
        didSet { SettingsStore.set(showSmartPinboards, for: .showSmartPinboards) }
    }
    @ObservationIgnored public private(set) var lastActiveInlineHookMode: InlineTextHookMode = .smart
    public var inlineTextHookMode: InlineTextHookMode {
        didSet {
            SettingsStore.set(inlineTextHookMode.rawValue, for: .inlineTextHookMode)
            if inlineTextHookMode != .off {
                lastActiveInlineHookMode = inlineTextHookMode
                SettingsStore.set(inlineTextHookMode.rawValue, for: .lastActiveInlineHookMode)
            }
        }
    }
    public var inlineTextHookEnabled: Bool {
        get { inlineTextHookMode != .off }
        set { inlineTextHookMode = newValue ? lastActiveInlineHookMode : .off }
    }
    public var inlineHookMutedBundleIDs: [String] {
        didSet { SettingsStore.set(inlineHookMutedBundleIDs, for: .inlineHookMutedBundleIDs) }
    }
    public var airClipConfig: AirClipConfiguration {
        didSet {
            if let data = try? JSONEncoder().encode(airClipConfig) {
                SettingsStore.set(data, for: .airClipConfig)
            }
        }
    }
    public var dismissAccessibilityBanner: Bool {
        didSet { SettingsStore.set(dismissAccessibilityBanner, for: .dismissAccessibilityBanner) }
    }
    public var hadAccessibilityPermissionBefore: Bool {
        didSet { SettingsStore.set(hadAccessibilityPermissionBefore, for: .hadAccessibilityPermissionBefore) }
    }
    public var defaultPlainTextPaste: Bool {
        didSet { SettingsStore.set(defaultPlainTextPaste, for: .defaultPlainTextPaste) }
    }
    public var singleClickToCopy: Bool {
        didSet { SettingsStore.set(singleClickToCopy, for: .singleClickToCopy) }
    }

    // MARK: - Privacy Shield

    public var excludedBundleIDs: [String] {
        didSet { SettingsStore.set(excludedBundleIDs, for: .excludedBundleIDs) }
    }
    public var secretAutoExpireSeconds: Double {
        didSet { SettingsStore.set(secretAutoExpireSeconds, for: .secretAutoExpireSeconds) }
    }
    public var autoDetectSecretsEnabled: Bool {
        didSet { SettingsStore.set(autoDetectSecretsEnabled, for: .autoDetectSecretsEnabled) }
    }
    public var safeModeForCreativeApps: Bool {
        didSet { SettingsStore.set(safeModeForCreativeApps, for: .safeModeForCreativeApps) }
    }
    public var ignoreUniversalClipboard: Bool {
        didSet { SettingsStore.set(ignoreUniversalClipboard, for: .ignoreUniversalClipboard) }
    }
    public var requireTouchIDForSecrets: Bool {
        didSet { SettingsStore.set(requireTouchIDForSecrets, for: .requireTouchIDForSecrets) }
    }
    public var burnCopyEnabled: Bool {
        didSet { SettingsStore.set(burnCopyEnabled, for: .burnCopyEnabled) }
    }
    public var burnCopyTimeoutSeconds: Int {
        didSet {
            let clamped = BurnCopyPolicy.clampTimeoutSeconds(burnCopyTimeoutSeconds)
            if burnCopyTimeoutSeconds != clamped {
                burnCopyTimeoutSeconds = clamped
                return
            }
            SettingsStore.set(clamped, for: .burnCopyTimeoutSeconds)
        }
    }

    // MARK: - Appearance & Workspace

    public internal(set) var lastNonSplitViewMode: ClipboardViewMode = .horizontalGrid
    public var viewMode: ClipboardViewMode {
        didSet {
            if viewMode != .splitList {
                lastNonSplitViewMode = viewMode
            }
            SettingsStore.set(viewMode.rawValue, for: .viewMode)
        }
    }
    public var surfaceAppearance: SurfaceAppearanceStyle {
        didSet { SettingsStore.set(surfaceAppearance.rawValue, for: .surfaceAppearance) }
    }
    public var colorThemeMode: ColorThemeMode {
        didSet { SettingsStore.set(colorThemeMode.rawValue, for: .colorThemeMode) }
    }
    public var isWindowPinned: Bool {
        didSet { SettingsStore.set(isWindowPinned, for: .isWindowPinned) }
    }
    public var isCompactDensity: Bool {
        didSet { SettingsStore.set(isCompactDensity, for: .isCompactDensity) }
    }
    public var showScrollbars: Bool {
        didSet { SettingsStore.set(showScrollbars, for: .showScrollbars) }
    }
    public var showShortcutHints: Bool {
        didSet { SettingsStore.set(showShortcutHints, for: .showShortcutHints) }
    }
    public var hasCompletedFeatureGuide: Bool {
        didSet { SettingsStore.set(hasCompletedFeatureGuide, for: .hasCompletedFeatureGuide) }
    }
    public var userFontScale: CGFloat {
        didSet { SettingsStore.set(Double(userFontScale), for: .userFontScale) }
    }

    // MARK: - Storage, Shortcuts & System Integration

    public var retentionPolicy: RetentionPolicy {
        didSet { SettingsStore.set(retentionPolicy.rawValue, for: .retentionPolicy) }
    }
    public var storageQuota: StorageQuota {
        didSet {
            guard storageQuota != oldValue else { return }
            SettingsStore.set(storageQuota.maxBytes, for: .storageMaxBytes)
            SettingsStore.set(storageQuota.maxUnpinnedItems, for: .storageMaxUnpinnedItems)
        }
    }
    public var lastBackupDate: Date? {
        didSet {
            SettingsStore.set(lastBackupDate?.timeIntervalSince1970 ?? 0.0, for: .lastBackupDate)
        }
    }
    public var shortcutConfig: ShortcutConfiguration {
        didSet {
            if let data = try? JSONEncoder().encode(shortcutConfig) {
                SettingsStore.set(data, for: .shortcutConfig)
            }
        }
    }
    public var hideInScreenSharing: Bool {
        didSet { SettingsStore.set(hideInScreenSharing, for: .hideInScreenSharing) }
    }
    public var showInDock: Bool {
        didSet { SettingsStore.set(showInDock, for: .showInDock) }
    }
    public var showInMenuBar: Bool {
        didSet { SettingsStore.set(showInMenuBar, for: .showInMenuBar) }
    }
    public var spotlightIndexingEnabled: Bool {
        didSet { SettingsStore.set(spotlightIndexingEnabled, for: .spotlightIndexingEnabled) }
    }
    public var contextAutoRulesEnabled: Bool {
        didSet { SettingsStore.set(contextAutoRulesEnabled, for: .contextAutoRulesEnabled) }
    }
    public var contextPasteRules: [ContextPasteRule] {
        didSet {
            if let data = try? JSONEncoder().encode(contextPasteRules) {
                SettingsStore.set(data, for: .contextPasteRules)
            }
        }
    }
    public var watchedScreenshotsPath: String? {
        didSet { SettingsStore.set(watchedScreenshotsPath, for: .watchedScreenshotsPath) }
    }

    // MARK: - Sensory Feedback (Single-Source-of-Truth Invariants — Zero Mutually-Mutating didSet Loops)

    private var _soundVolumePercent: Int
    public var soundVolumePercent: Int {
        get { _soundVolumePercent }
        set {
            let clamped = Self.snapSoundVolume(newValue)
            guard _soundVolumePercent != clamped else { return }
            _soundVolumePercent = clamped
            applySoundSettings(percent: clamped)
        }
    }
    public var soundFeedbackEnabled: Bool {
        get { _soundVolumePercent > 0 }
        set {
            if newValue && _soundVolumePercent == 0 {
                soundVolumePercent = 100
            } else if !newValue && _soundVolumePercent > 0 {
                soundVolumePercent = 0
            }
        }
    }

    private var _hapticFeedbackStrength: HapticFeedbackStrength
    public var hapticFeedbackStrength: HapticFeedbackStrength {
        get { _hapticFeedbackStrength }
        set {
            guard _hapticFeedbackStrength != newValue else { return }
            _hapticFeedbackStrength = newValue
            applyHapticSettings(strength: newValue)
        }
    }
    public var hapticFeedbackEnabled: Bool {
        get { _hapticFeedbackStrength != .off }
        set {
            if newValue && _hapticFeedbackStrength == .off {
                hapticFeedbackStrength = .full
            } else if !newValue && _hapticFeedbackStrength != .off {
                hapticFeedbackStrength = .off
            }
        }
    }

    private func applySoundSettings(percent: Int) {
        let enabled = percent > 0
        let scale = Float(percent) / 100.0
        SettingsStore.set(percent, for: .soundVolumePercent)
        SettingsStore.set(enabled, for: .soundFeedbackEnabled)
        SettingsStore.set(enabled, for: .revolverSoundEnabled)
        RevolverSoundEngine.shared.volumeScale = scale
        RevolverSoundEngine.shared.isEnabled = enabled
        FeedbackSoundPlayer.volumeScale = scale
    }

    private func applyHapticSettings(strength: HapticFeedbackStrength) {
        let enabled = strength != .off
        SettingsStore.set(strength.rawValue, for: .hapticFeedbackStrength)
        SettingsStore.set(enabled, for: .hapticFeedbackEnabled)
        HapticDetentEngine.strength = strength
        HapticDetentEngine.isEnabled = enabled
    }

    // MARK: - Initialization (Hydrates Once from SettingsStore)

    public init() {
        self.autoPasteEnabled = SettingsStore.bool(for: .autoPasteEnabled, default: AccessibilityPermissionHelper.isDirectBuild)
        self.revolverEnabled = SettingsStore.bool(for: .revolverEnabled, default: true)
        self.revolverShowItemIcons = SettingsStore.bool(for: .revolverShowItemIcons, default: true)
        self.pasteSequenceEnabled = SettingsStore.bool(for: .pasteSequenceEnabled, default: true)
        self.finderCutEnabled = SettingsStore.bool(for: .finderCutEnabled, default: AccessibilityPermissionHelper.isDirectBuild)
        self.finderCutShowHUD = SettingsStore.bool(for: .finderCutShowHUD, default: true)
        self.finderCutStickyMiniPill = SettingsStore.bool(for: .finderCutStickyMiniPill, default: true)
        if let savedPos = SettingsStore.string(for: .finderCutHUDPosition), let parsedPos = FinderCutHUDPosition(rawValue: savedPos) {
            self.finderCutHUDPosition = parsedPos
        } else {
            self.finderCutHUDPosition = .bottomCenter
        }
        if let savedSize = SettingsStore.string(for: .finderCutHUDSize), let parsedSize = FinderCutHUDSize(rawValue: savedSize) {
            self.finderCutHUDSize = parsedSize
        } else {
            self.finderCutHUDSize = .standard
        }
        self.finderCutHapticFeedback = SettingsStore.bool(for: .finderCutHapticFeedback, default: true)
        self.finderCutCancelOnEscape = SettingsStore.bool(for: .finderCutCancelOnEscape, default: true)
        self.finderCutSkipHistory = SettingsStore.bool(for: .finderCutSkipHistory, default: true)
        self.autoOCREnabled = SettingsStore.bool(for: .autoOCREnabled, default: true)
        self.showSmartPinboards = SettingsStore.bool(for: .showSmartPinboards, default: true)

        var resolvedLastActiveHook: InlineTextHookMode = .smart
        if let savedLast = SettingsStore.string(for: .lastActiveInlineHookMode),
           let parsedLast = InlineTextHookMode(rawValue: savedLast),
           parsedLast != .off {
            resolvedLastActiveHook = parsedLast
        }
        var resolvedHookMode: InlineTextHookMode = .smart
        if let savedHook = SettingsStore.string(for: .inlineTextHookMode),
           let parsedHook = InlineTextHookMode(rawValue: savedHook) {
            resolvedHookMode = parsedHook
            if parsedHook != .off {
                resolvedLastActiveHook = parsedHook
            }
        }
        self.lastActiveInlineHookMode = resolvedLastActiveHook
        self.inlineTextHookMode = resolvedHookMode
        self.inlineHookMutedBundleIDs = SettingsStore.stringArray(for: .inlineHookMutedBundleIDs) ?? []

        if let airData = SettingsStore.data(for: .airClipConfig),
           let parsedAir = try? JSONDecoder().decode(AirClipConfiguration.self, from: airData) {
            self.airClipConfig = parsedAir
        } else {
            self.airClipConfig = AirClipConfiguration()
        }

        let previouslyGranted = SettingsStore.bool(for: .hadAccessibilityPermissionBefore)
        let currentlyGranted = AccessibilityPermissionHelper.isAccessibilityGranted
        let effectivePreviouslyGranted = previouslyGranted || currentlyGranted
        self.hadAccessibilityPermissionBefore = effectivePreviouslyGranted
        if currentlyGranted && !previouslyGranted {
            SettingsStore.set(true, for: .hadAccessibilityPermissionBefore)
        }
        // If macOS silently invalidated/reset Accessibility (e.g. after an app update/rebuild),
        // auto-un-dismiss the warning banner so the user immediately knows why dependent features paused.
        let wasReset = AccessibilityPermissionHelper.isDirectBuild && effectivePreviouslyGranted && !currentlyGranted
        if wasReset {
            self.dismissAccessibilityBanner = false
            SettingsStore.set(false, for: .dismissAccessibilityBanner)
        } else {
            self.dismissAccessibilityBanner = SettingsStore.bool(for: .dismissAccessibilityBanner)
        }
        self.defaultPlainTextPaste = SettingsStore.bool(for: .defaultPlainTextPaste)
        self.singleClickToCopy = SettingsStore.bool(for: .singleClickToCopy)

        self.excludedBundleIDs = SettingsStore.stringArray(for: .excludedBundleIDs)
            ?? Array(DefaultPrivacyShield.defaultExcludedBundleIDs).sorted()
        self.secretAutoExpireSeconds = SettingsStore.double(for: .secretAutoExpireSeconds, default: 45.0)
        self.autoDetectSecretsEnabled = SettingsStore.bool(for: .autoDetectSecretsEnabled, default: true)
        self.safeModeForCreativeApps = SettingsStore.bool(for: .safeModeForCreativeApps, default: true)
        self.ignoreUniversalClipboard = SettingsStore.bool(for: .ignoreUniversalClipboard, default: false)
        self.requireTouchIDForSecrets = SettingsStore.bool(for: .requireTouchIDForSecrets, default: false)
        self.burnCopyEnabled = SettingsStore.bool(for: .burnCopyEnabled, default: true)
        self.burnCopyTimeoutSeconds = BurnCopyPolicy.clampTimeoutSeconds(
            SettingsStore.int(for: .burnCopyTimeoutSeconds, default: BurnCopyPolicy.defaultTimeoutSeconds)
        )

        let resolvedViewMode: ClipboardViewMode = {
            if let savedView = SettingsStore.string(for: .viewMode),
               let parsedView = ClipboardViewMode(rawValue: savedView) {
                return parsedView
            }
            return .horizontalGrid
        }()
        self.viewMode = resolvedViewMode
        if resolvedViewMode != .splitList {
            self.lastNonSplitViewMode = resolvedViewMode
        }

        if let savedAppearance = SettingsStore.string(for: .surfaceAppearance),
           let parsedAppearance = SurfaceAppearanceStyle(rawValue: savedAppearance) {
            self.surfaceAppearance = parsedAppearance
        } else {
            self.surfaceAppearance = .liquidGlass
        }

        if let savedTheme = SettingsStore.string(for: .colorThemeMode),
           let parsedTheme = ColorThemeMode(rawValue: savedTheme) {
            self.colorThemeMode = parsedTheme
        } else {
            self.colorThemeMode = .system
        }

        self.isWindowPinned = SettingsStore.bool(for: .isWindowPinned)
        self.isCompactDensity = SettingsStore.bool(for: .isCompactDensity)
        self.showScrollbars = SettingsStore.bool(for: .showScrollbars)
        self.showShortcutHints = SettingsStore.bool(for: .showShortcutHints)
        self.hasCompletedFeatureGuide = SettingsStore.bool(for: .hasCompletedFeatureGuide, default: false)

        let savedScale = SettingsStore.double(for: .userFontScale, default: 1.0)
        self.userFontScale = (savedScale >= 0.85 && savedScale <= 1.4) ? CGFloat(savedScale) : 1.0

        if let savedRetention = SettingsStore.string(for: .retentionPolicy),
           let parsedRetention = RetentionPolicy(rawValue: savedRetention) {
            self.retentionPolicy = parsedRetention
        } else {
            self.retentionPolicy = .thirtyDays
        }

        let savedMaxBytes = SettingsStore.int64(for: .storageMaxBytes, default: 1_073_741_824)
        let savedMaxItems = SettingsStore.int(for: .storageMaxUnpinnedItems, default: 10_000)
        self.storageQuota = (savedMaxBytes > 0 && savedMaxItems > 0)
            ? StorageQuota(maxBytes: savedMaxBytes, maxUnpinnedItems: savedMaxItems)
            : StorageQuota()

        let savedBackupTS = SettingsStore.double(for: .lastBackupDate, default: 0)
        self.lastBackupDate = savedBackupTS > 0 ? Date(timeIntervalSince1970: savedBackupTS) : nil

        if let shortcutData = SettingsStore.data(for: .shortcutConfig),
           var parsedShortcuts = try? JSONDecoder().decode(ShortcutConfiguration.self, from: shortcutData) {
            var didMigrateShortcuts = false
            if !SettingsStore.bool(for: .revolverShortcutMigratedFromOptCmdV) {
                SettingsStore.set(true, for: .revolverShortcutMigratedFromOptCmdV)
                let legacyOptCmdV = KeyCombo(keyCode: 9, modifiers: KeyCombo.optionFlag | KeyCombo.cmdFlag, keyLabel: "V")
                if parsedShortcuts.bindings[.inlineGhostPaste] == legacyOptCmdV {
                    parsedShortcuts.bindings[.inlineGhostPaste] = KeyCombo.defaultCombo(for: .inlineGhostPaste)
                    didMigrateShortcuts = true
                }
            }
            for action in ShortcutAction.allCases where parsedShortcuts.bindings[action] == nil {
                parsedShortcuts.bindings[action] = KeyCombo.defaultCombo(for: action)
                didMigrateShortcuts = true
            }
            if didMigrateShortcuts, let updatedData = try? JSONEncoder().encode(parsedShortcuts) {
                SettingsStore.set(updatedData, for: .shortcutConfig)
            }
            self.shortcutConfig = parsedShortcuts
        } else {
            SettingsStore.set(true, for: .revolverShortcutMigratedFromOptCmdV)
            self.shortcutConfig = ShortcutConfiguration()
        }

        self.hideInScreenSharing = SettingsStore.bool(for: .hideInScreenSharing)
        self.showInDock = SettingsStore.bool(for: .showInDock, default: true)
        self.showInMenuBar = SettingsStore.bool(for: .showInMenuBar, default: true)
        self.spotlightIndexingEnabled = SettingsStore.bool(for: .spotlightIndexingEnabled, default: false)
        self.contextAutoRulesEnabled = SettingsStore.bool(for: .contextAutoRulesEnabled, default: true)

        if let rulesData = SettingsStore.data(for: .contextPasteRules),
           let decodedRules = try? JSONDecoder().decode([ContextPasteRule].self, from: rulesData),
           !decodedRules.isEmpty {
            self.contextPasteRules = decodedRules
        } else {
            self.contextPasteRules = ContextPasteRulesEngine.defaultRules
        }

        self.watchedScreenshotsPath = SettingsStore.string(for: .watchedScreenshotsPath)

        let initialSoundPercent: Int
        if SettingsStore.hasValue(for: .soundVolumePercent) {
            initialSoundPercent = Self.snapSoundVolume(SettingsStore.int(for: .soundVolumePercent, default: 100))
        } else {
            initialSoundPercent = SettingsStore.bool(for: .soundFeedbackEnabled, default: true) ? 100 : 0
        }
        self._soundVolumePercent = initialSoundPercent
        let soundScale = Float(initialSoundPercent) / 100.0
        RevolverSoundEngine.shared.volumeScale = soundScale
        RevolverSoundEngine.shared.isEnabled = initialSoundPercent > 0
        FeedbackSoundPlayer.volumeScale = soundScale

        let initialHapticStrength: HapticFeedbackStrength
        if let savedHaptic = SettingsStore.string(for: .hapticFeedbackStrength),
           let parsedHaptic = HapticFeedbackStrength(rawValue: savedHaptic) {
            initialHapticStrength = parsedHaptic
        } else {
            initialHapticStrength = SettingsStore.bool(for: .hapticFeedbackEnabled, default: true) ? .full : .off
        }
        self._hapticFeedbackStrength = initialHapticStrength
        HapticDetentEngine.strength = initialHapticStrength
        HapticDetentEngine.isEnabled = initialHapticStrength != .off
    }
}
