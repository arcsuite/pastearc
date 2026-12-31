import AppKit
import Foundation
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices

/// Computed preference-forwarding properties for `AppCoordinator`, delegated to `UserPreferencesStore`.
extension AppCoordinator {
    // MARK: - Direct Distribution, Auto-Paste, Revolver, Sequence, Inline Hook & Finder Cut

    public var autoPasteEnabled: Bool {
        get { preferences.autoPasteEnabled }
        set { preferences.autoPasteEnabled = newValue }
    }

    public var revolverEnabled: Bool {
        get { preferences.revolverEnabled }
        set {
            let oldValue = preferences.revolverEnabled
            preferences.revolverEnabled = newValue
            if newValue != oldValue {
                onRevolverEnabledChanged?(newValue)
                onInlineHookConfigChanged?()
            }
        }
    }

    public var revolverShowItemIcons: Bool {
        get { preferences.revolverShowItemIcons }
        set { preferences.revolverShowItemIcons = newValue }
    }

    public var pasteSequenceEnabled: Bool {
        get { preferences.pasteSequenceEnabled }
        set {
            let oldValue = preferences.pasteSequenceEnabled
            preferences.pasteSequenceEnabled = newValue
            if newValue != oldValue {
                if !newValue {
                    cancelPasteAllSequence()
                    pasteQueue.isRecording = false
                    pasteQueue.isDrawerExpanded = false
                    pasteQueue.dismissCopyBurstSuggestion()
                }
                onPasteSequenceEnabledChanged?(newValue)
                onSequenceStateChanged?()
            }
        }
    }

    public var autoOCREnabled: Bool {
        get { preferences.autoOCREnabled }
        set { preferences.autoOCREnabled = newValue }
    }

    public var showSmartPinboards: Bool {
        get { preferences.showSmartPinboards }
        set {
            preferences.showSmartPinboards = newValue
            if !newValue && selectedSmartPinboard != nil {
                selectedSmartPinboard = nil
            }
        }
    }

    public var inlineTextHookEnabled: Bool {
        get { preferences.inlineTextHookEnabled }
        set {
            preferences.inlineTextHookEnabled = newValue
            onInlineHookConfigChanged?()
        }
    }

    public var inlineTextHookMode: InlineTextHookMode {
        get { preferences.inlineTextHookMode }
        set {
            preferences.inlineTextHookMode = newValue
            onInlineHookConfigChanged?()
        }
    }

    public var inlineHookMutedBundleIDs: [String] {
        get { preferences.inlineHookMutedBundleIDs }
        set {
            preferences.inlineHookMutedBundleIDs = newValue
            onInlineHookConfigChanged?()
        }
    }

    public var finderCutEnabled: Bool {
        get { preferences.finderCutEnabled }
        set {
            let oldValue = preferences.finderCutEnabled
            preferences.finderCutEnabled = newValue
            if newValue != oldValue {
                onFinderCutConfigChanged?()
            }
        }
    }

    public var finderCutShowHUD: Bool {
        get { preferences.finderCutShowHUD }
        set {
            preferences.finderCutShowHUD = newValue
            onFinderCutConfigChanged?()
        }
    }

    public var finderCutStickyMiniPill: Bool {
        get { preferences.finderCutStickyMiniPill }
        set {
            preferences.finderCutStickyMiniPill = newValue
            onFinderCutConfigChanged?()
        }
    }

    public var finderCutHUDPosition: FinderCutHUDPosition {
        get { preferences.finderCutHUDPosition }
        set {
            let oldValue = preferences.finderCutHUDPosition
            preferences.finderCutHUDPosition = newValue
            if newValue != oldValue {
                onFinderCutConfigChanged?()
                onPreviewFinderCutHUDRequested?()
            }
        }
    }

    public var finderCutHUDSize: FinderCutHUDSize {
        get { preferences.finderCutHUDSize }
        set {
            let oldValue = preferences.finderCutHUDSize
            preferences.finderCutHUDSize = newValue
            if newValue != oldValue {
                onFinderCutConfigChanged?()
                onPreviewFinderCutHUDRequested?()
            }
        }
    }

    public var finderCutHapticFeedback: Bool {
        get { preferences.finderCutHapticFeedback }
        set { preferences.finderCutHapticFeedback = newValue }
    }

    public var finderCutCancelOnEscape: Bool {
        get { preferences.finderCutCancelOnEscape }
        set { preferences.finderCutCancelOnEscape = newValue }
    }

    public var finderCutSkipHistory: Bool {
        get { preferences.finderCutSkipHistory }
        set { preferences.finderCutSkipHistory = newValue }
    }

    // MARK: - Dock, Menu Bar, Sound, Haptics, Spotlight & Context Rules

    public var showInDock: Bool {
        get { preferences.showInDock }
        set {
            let oldValue = preferences.showInDock
            preferences.showInDock = newValue
            if newValue != oldValue {
                applyDockIconPolicy()
            }
        }
    }

    public var showInMenuBar: Bool {
        get { preferences.showInMenuBar }
        set {
            let oldValue = preferences.showInMenuBar
            preferences.showInMenuBar = newValue
            if newValue != oldValue {
                onMenuBarVisibilityChanged?(newValue)
            }
        }
    }

    public static let supportedSoundVolumeLevels: [Int] = UserPreferencesStore.supportedSoundVolumeLevels

    public var soundVolumePercent: Int {
        get { preferences.soundVolumePercent }
        set { preferences.soundVolumePercent = newValue }
    }

    public var soundFeedbackEnabled: Bool {
        get { preferences.soundFeedbackEnabled }
        set { preferences.soundFeedbackEnabled = newValue }
    }

    public var hapticFeedbackStrength: HapticFeedbackStrength {
        get { preferences.hapticFeedbackStrength }
        set { preferences.hapticFeedbackStrength = newValue }
    }

    public var hapticFeedbackEnabled: Bool {
        get { preferences.hapticFeedbackEnabled }
        set { preferences.hapticFeedbackEnabled = newValue }
    }

    public static func snapSoundVolume(_ raw: Int) -> Int {
        UserPreferencesStore.snapSoundVolume(raw)
    }

    public var spotlightIndexingEnabled: Bool {
        get { preferences.spotlightIndexingEnabled }
        set {
            preferences.spotlightIndexingEnabled = newValue
            let source = recentUnfilteredItems.isEmpty ? items : recentUnfilteredItems
            SpotlightIndexManager.syncIndex(items: source, enabled: newValue)
        }
    }

    public var requireTouchIDForSecrets: Bool {
        get { preferences.requireTouchIDForSecrets }
        set { preferences.requireTouchIDForSecrets = newValue }
    }

    public var contextAutoRulesEnabled: Bool {
        get { preferences.contextAutoRulesEnabled }
        set { preferences.contextAutoRulesEnabled = newValue }
    }

    public var contextPasteRules: [ContextPasteRule] {
        get { preferences.contextPasteRules }
        set { preferences.contextPasteRules = newValue }
    }

    public var userFontScale: CGFloat {
        get { preferences.userFontScale }
        set {
            let oldValue = preferences.userFontScale
            preferences.userFontScale = newValue
            if newValue != oldValue { onDisplayEnvironmentChanged?() }
        }
    }

    public var watchedScreenshotsPath: String? {
        get { preferences.watchedScreenshotsPath }
        set { preferences.watchedScreenshotsPath = newValue }
    }

    public var lastFeedbackBanner: String? {
        get { feedbackStore.toastBanner }
        set { feedbackStore.toastBanner = newValue }
    }
}
