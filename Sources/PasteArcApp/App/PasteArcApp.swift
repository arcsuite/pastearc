import AppKit
import SwiftUI
import AppCore
import ContentIntelligence
import CoreModels
import DesignSystem
import PlatformServices

@main
struct PasteArcApp: App {
    @NSApplicationDelegateAdaptor(PasteArcAppDelegate.self) private var appDelegate
    private let coordinator = AppCoordinator()
    private let panelController = FloatingPanelController()
    private let ghostController = InlineGhostPanelController()
    private let inlineHookController = InlineTextFieldHookController()
    private let finderCutController = FinderCutController()
    private let burnCopyController = BurnCopyController()
    private let radialController = RadialMorphPanelController()
    private let airClipController = AirClipPanelController()
    private let settingsController = SettingsWindowController()
    private let menuBarController = MenuBarController()
    private let menuBarState = MenuBarPopoverState()
    static let studioController = ShakeWheelStudioController()
    static var presentMainStageHandler: (@MainActor () -> Void)?
    private let autoRelaunchWatcher = AutoRelaunchWatcher()
    private let resilienceManager = RuntimeResilienceManager()
    private let serviceProvider: PasteArcServiceProvider

    init() {
        RuntimeResilienceManager.terminateOlderDuplicateInstances()
        AppCoordinator.cleanupMultiDragTempFiles(olderThanSeconds: 0)
        BilingualFontEngine.registerBundledFonts()
        let coord = coordinator
        let panel = panelController
        let ghost = ghostController
        let inlineHook = inlineHookController
        let finderCut = finderCutController
        let burnCopy = burnCopyController
        let radial = radialController
        let airClips = airClipController
        let settings = settingsController
        let menuBar = menuBarController
        let menuState = menuBarState
        self.serviceProvider = PasteArcServiceProvider(
            latestTextProvider: {
                guard let candidate = coord.recentUnfilteredItems.first(where: { $0.sensitivity != .sensitiveSecret })
                    ?? coord.items.first(where: { $0.sensitivity != .sensitiveSecret }) else {
                    return nil
                }
                return coord.resolveNonSensitiveTextForSystem(candidate)
            },
            onPinTextToAir: { text in
                coord.saveTextFromSystem(text, pinToAir: true, sourceName: "macOS Service")
            }
        )
        airClips.configure(
            configProvider: { coord.airClipConfig },
            isSolidProvider: { coord.surfaceAppearance == .solid },
            fontScaleProvider: { coord.userFontScale },
            soundEnabledProvider: { coord.soundFeedbackEnabled },
            hideInScreenSharing: coord.effectiveHideInScreenSharing,
            detectColor: { coord.analyzer.detectColor(in: $0) },
            onCopyClip: { item in
                coord.copyProtectedAware(item, asPlainText: false, applyDefaultPlainText: true, triggerAutoPaste: false)
            },
            onPasteClip: { item in
                coord.dispatchDirectPaste(item, asPlainText: false, applyDefaultPlainText: true)
            },
            onRevealInMainStage: { item in
                Self.presentMainStageHandler?()
                coord.revealClipFromSystem(id: item.id, sourceLabel: "Air Clip")
            },
            onFeedback: { msg in
                coord.notifyTransientFeedback(msg)
            },
            onStateChanged: { count, hasGhost in
                coord.activeAirClipCount = count
                coord.hasGhostAirClips = hasGhost
                menuBar.refreshStatusAppearance()
            }
        )
        coord.onAirClipConfigChanged = { _ in
            airClips.refreshAllPanelsForConfigChange()
            radial.syncExternalDragMonitoring()
            _ = Self.registerGlobalShortcutsStatic(
                coordinator: coord,
                panelController: panel,
                ghostController: ghost,
                radialController: radial,
                settingsController: settings
            )
        }
        coord.onRadialWheelConfigChanged = {
            radial.syncExternalDragMonitoring()
        }
        coord.onPinToAirRequested = { item, fullText, imageData, screenPoint in
            airClips.pin(item: item, fullText: fullText, imageData: imageData, at: screenPoint)
        }
        coord.onToggleAllAirGhostRequested = {
            airClips.toggleAllGhost()
        }
        coord.onCloseAllAirClipsRequested = {
            airClips.dismissAll()
        }
        coord.onDismissAirClipForClipID = { clipID in
            airClips.dismissIfMatchingClipID(clipID, reason: .secretExpired)
        }
        coord.applyColorThemeMode()
        NativeMenuPresenter.isSolidSurface = (coord.surfaceAppearance == .solid)
        NativeMenuPresenter.onPanelCreated = { menuPanel in
            PasteArcWindowRegistry.shared.register(menuPanel, role: .transientOverlay)
        }
        ModalPresentationHelper.hideInScreenSharing = coord.effectiveHideInScreenSharing
        NativeQuickLookController.shared.updateScreenSharingProtection(coord.effectiveHideInScreenSharing)
        UpdateWindowController.shared.updateScreenSharingProtection(coord.effectiveHideInScreenSharing)
        coord.onDisplayEnvironmentChanged = {
            coord.applyColorThemeMode()
            NativeMenuPresenter.isSolidSurface = (coord.surfaceAppearance == .solid)
            airClips.refreshDisplayEnvironment()
            inlineHook.updateDisplayEnvironment()
            finderCut.updateDisplayEnvironment()
            burnCopy.updateDisplayEnvironment()
        }
        coord.onScreenSharingChanged = { hide in
            ModalPresentationHelper.hideInScreenSharing = hide
            panel.updateScreenSharingProtection(hide)
            settings.updateScreenSharingProtection(hide)
            ghost.updateScreenSharingProtection(hide)
            inlineHook.updateScreenSharingProtection(hide)
            finderCut.updateScreenSharingProtection(hide)
            burnCopy.updateScreenSharingProtection(hide)
            radial.updateScreenSharingProtection(hide)
            airClips.updateScreenSharingProtection(hide)
            menuBar.updateScreenSharingProtection(hide)
            Self.studioController.updateScreenSharingProtection(hide)
            NativeQuickLookController.shared.updateScreenSharingProtection(hide)
            UpdateWindowController.shared.updateScreenSharingProtection(hide)
        }
        coord.onMenuBarVisibilityChanged = { visible in
            menuBar.setVisible(visible)
        }
        coord.onCaptureStatusChanged = {
            menuBar.refreshStatusAppearance()
        }
        coord.onInlineHookConfigChanged = {
            inlineHook.refreshConfiguration()
        }
        coord.onFinderCutConfigChanged = {
            finderCut.refreshConfiguration()
        }
        coord.onCancelFinderCutRequested = {
            finderCut.cancelActiveCutFromUI()
        }
        coord.onPreviewFinderCutHUDRequested = {
            finderCut.previewHUD()
        }
        coord.onBurnCopyConfigChanged = {
            burnCopy.refreshConfiguration()
            menuBar.refreshStatusAppearance()
            _ = Self.registerGlobalShortcutsStatic(
                coordinator: coord,
                panelController: panel,
                ghostController: ghost,
                radialController: radial,
                settingsController: settings
            )
        }
        coord.onTriggerBurnCopyRequested = {
            burnCopy.triggerBurnCopy()
        }
        coord.onBurnCopyNowRequested = {
            burnCopy.burnImmediately(showBurnedHUD: true)
        }
        coord.shouldSuppressClipboardChangeCount = { changeCount in
            finderCut.shouldSuppressClipboardCapture(changeCount: changeCount)
                || burnCopy.shouldSuppressClipboardCapture(changeCount: changeCount)
        }
        coord.onDockTransition = { action in
            settings.preserveWindowStabilityDuringTransition(action)
        }
        coord.onIdleMemoryTrim = {
            panel.releaseIdleContentViewIfHidden()
        }
        coord.onRevolverEnabledChanged = { enabled in
            if !enabled {
                ghost.hide(restoreFocus: false)
            }
            _ = Self.registerGlobalShortcutsStatic(
                coordinator: coord,
                panelController: panel,
                ghostController: ghost,
                radialController: radial,
                settingsController: settings
            )
        }
        coord.onPasteSequenceEnabledChanged = { _ in
            Self.syncQueuePill(coordinator: coord, panelController: panel)
            _ = Self.registerGlobalShortcutsStatic(
                coordinator: coord,
                panelController: panel,
                ghostController: ghost,
                radialController: radial,
                settingsController: settings
            )
        }
        let makeLayoutSpec: @MainActor () -> StageLayoutSpec = {
            StageLayoutSpec(
                viewMode: coord.viewMode,
                showTimeline: coord.showTimeMachine,
                showSequenceRail: coord.pasteSequenceEnabled && coord.pasteQueue.isDrawerExpanded
            )
        }
        coord.onResetWindowPosition = {
            panel.resetWindowFrame(for: makeLayoutSpec())
        }
        coord.onFocusSearchRequested = {
            panel.activatePanelForSearch()
        }
        coord.onLayoutContextChanged = {
            panel.adaptHeight(for: makeLayoutSpec(), resetManualHeight: true)
        }
        coord.onSequenceStateChanged = {
            Self.syncQueuePill(coordinator: coord, panelController: panel)
            menuBar.refreshStatusAppearance()
        }
        coord.onInitialCatalogLoaded = {
            guard coord.airClipConfig.isEnabled else { return }
            let savedRecords = airClips.persistedAirClipRecords()
            guard !savedRecords.isEmpty else { return }
            let lookup = Dictionary(uniqueKeysWithValues: coord.recentUnfilteredItems.map { ($0.id, $0) })
            for record in savedRecords {
                guard let item = lookup[record.clipID], item.sensitivity != .sensitiveSecret else { continue }
                let payloads = coord.resolveAirClipPayloads(for: item)
                airClips.restorePersistedAirClip(
                    item: item,
                    fullText: payloads.fullText,
                    imageData: payloads.imageData,
                    record: record
                )
            }
        }
        coord.onCatalogMutated = {
            if ghost.isVisible {
                ghost.syncItems(coord.recentUnfilteredItems)
            }
            inlineHook.updateClipCount(coord.recentUnfilteredItems.isEmpty ? coord.items.count : coord.recentUnfilteredItems.count)
            menuBar.refreshStatusAppearance()
            menuBar.pulseCapture()
        }
        SurfaceArbitrator.shared.onActiveSurfaceChanged = { surface in
            if surface != .none {
                inlineHook.dismissForActiveSurface()
                finderCut.dismissHUDForActiveSurface()
                burnCopy.dismissHUDForActiveSurface()
            } else {
                inlineHook.scheduleRefreshAfterSurfaceDismiss()
                finderCut.restoreHUDIfActiveAfterSurfaceDismiss()
                burnCopy.restoreHUDIfActiveAfterSurfaceDismiss()
            }
        }
        SurfaceArbitrator.shared.registerDismisser(for: .mainStage) {
            if panel.isVisible { panel.hide(restoreFocus: false) }
        }
        SurfaceArbitrator.shared.registerDismisser(for: .revolver) {
            if ghost.isVisible { ghost.hide(restoreFocus: false) }
        }
        SurfaceArbitrator.shared.registerDismisser(for: .shakeWheel) {
            radial.stopSession(immediate: true)
        }
        SurfaceArbitrator.shared.registerDismisser(for: .shakeWheelStudio) {
            if Self.studioController.isVisible { Self.studioController.close() }
        }
        SurfaceArbitrator.shared.registerDismisser(for: .settings) {
            if settings.isVisible { settings.close() }
        }
        SurfaceArbitrator.shared.registerDismisser(for: .menuBar) {
            if menuBar.isVisible { menuBar.hidePopover(restoreFocus: false, animated: false) }
        }
        panel.onVisibilityChanged = { visible in
            coord.setMainPanelVisible(visible)
            Self.syncQueuePill(coordinator: coord, panelController: panel)
        }
        panel.onSlotAllocationChanged = { timelineAllocated, sequenceAllocated in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                coord.isTimelineSlotAllocated = timelineAllocated
                coord.isSequenceSlotAllocated = sequenceAllocated
            }
        }
        panel.onPreviousAppChanged = { app in
            coord.syncForegroundApp(app)
        }
        coord.onAutoPasteRequested = {
            Self.triggerAutoPasteIfEnabled(coordinator: coord, panelController: panel, dismissPanel: false)
        }
        coord.start()
        NSApplication.shared.servicesProvider = serviceProvider

        let openSettingsAction: @MainActor (SettingsSection) -> Void = { section in
            Self.openSettingsWindow(
                section: section,
                coordinator: coord,
                panelController: panel,
                ghostController: ghost,
                settingsController: settings,
                radialController: radial,
                onShortcutsUpdated: { Self.registerGlobalShortcutsStatic(coordinator: coord, panelController: panel, ghostController: ghost, radialController: radial, settingsController: settings) }
            )
        }

        let presentStage: @MainActor () -> Void = {
            coord.prepareForReopen()
            panel.show(
                hideInScreenSharing: coord.effectiveHideInScreenSharing,
                activateOnShow: true,
                layoutSpec: makeLayoutSpec(),
                shouldDismissOnFocusLoss: { coord.shouldAutoDismissOnFocusLoss },
                onKeyDown: { event in Self.handleMainStageKeyDown(event, coordinator: coord, panelController: panel, onOpenRevolver: { Self.toggleGhostPasteHUDStatic(coordinator: coord, panelController: panel, ghostController: ghost, radialController: radial, onOpenSettings: openSettingsAction) }, onOpenSettings: openSettingsAction) }
            ) {
                Self.buildRootView(
                    coordinator: coord,
                    panelController: panel,
                    ghostController: ghost,
                    radialController: radial,
                    onOpenSettings: openSettingsAction
                )
            }
            Self.syncQueuePill(coordinator: coord, panelController: panel)
        }
        let relaunchWatcher = autoRelaunchWatcher
        relaunchWatcher.start()
        let resilience = resilienceManager
        resilience.start(
            onMemoryPressure: {
                coord.evictCachesForMemoryPressure()
            },
            onScreenParametersChanged: {
                if ghost.isVisible { ghost.hide(restoreFocus: false, animated: false) }
                inlineHook.dismissForActiveSurface()
                inlineHook.scheduleRefreshAfterSurfaceDismiss()
                finderCut.reclampForScreenParametersChanged()
                burnCopy.reclampForScreenParametersChanged()
                panel.reclampToVisibleScreensIfNeeded()
                radial.reclampForScreenParametersChanged()
                airClips.reclampToVisibleScreensIfNeeded()
                Self.studioController.reclampToVisibleScreensIfNeeded()
                settings.reclampToVisibleScreensIfNeeded()
                menuBar.reclampToVisibleScreensIfNeeded()
            },
            onSystemSleepOrLock: { vaporizeSecrets in
                if ghost.isVisible { ghost.hide(restoreFocus: false, animated: false) }
                if menuBar.isVisible { menuBar.hidePopover(restoreFocus: false, animated: false) }
                radial.stopSession(immediate: true)
                radial.syncExternalDragMonitoring(isSystemAsleep: true)
                inlineHook.handleSystemSleepOrLock()
                finderCut.handleSystemSleepOrLock()
                burnCopy.handleSystemSleepLockOrQuit()
                coord.handleSystemSleepOrLock(vaporizeSecrets: vaporizeSecrets)
            },
            onSystemWakeOrUnlock: {
                coord.handleSystemWakeOrUnlock()
                radial.syncExternalDragMonitoring(isSystemAsleep: false)
                inlineHook.refreshConfiguration()
                finderCut.refreshConfiguration()
            }
        )
        let isAnyPasteArcSurfaceVisible: @MainActor () -> Bool = {
            SurfaceArbitrator.shared.activeSurface != .none
                || panel.isVisible
                || ghost.isVisible
                || settings.isVisible
                || menuBar.isVisible
                || Self.studioController.isVisible
                || UpdateWindowController.shared.isVisible
                || NativeQuickLookController.shared.isVisible
        }
        inlineHook.start(
            modeProvider: { coord.revolverEnabled ? coord.inlineTextHookMode : .off },
            privacyExcludedProvider: { Set(coord.excludedBundleIDs) },
            hookMutedProvider: { Set(coord.inlineHookMutedBundleIDs) },
            clipCountProvider: { coord.recentUnfilteredItems.isEmpty ? coord.items.count : coord.recentUnfilteredItems.count },
            isSolidProvider: { coord.surfaceAppearance == .solid },
            hideInScreenSharingProvider: { coord.effectiveHideInScreenSharing },
            isAnySurfaceVisibleProvider: isAnyPasteArcSurfaceVisible,
            onTriggerRevolver: { targetApp, hookAnchor in
                Self.toggleGhostPasteHUDStatic(
                    coordinator: coord,
                    panelController: panel,
                    ghostController: ghost,
                    radialController: radial,
                    preferredTargetApp: targetApp,
                    preferredAnchorFrame: hookAnchor.textBoxFrame,
                    preferredAnchorIsTextBox: true,
                    preferredHookAnchor: hookAnchor,
                    onOpenSettings: openSettingsAction
                )
            },
            onMuteApp: { bundleID, appName in
                coord.muteInlineHook(forBundleID: bundleID, appName: appName)
            },
            onOpenSettings: {
                openSettingsAction(.revolver)
            },
            onAccessibilityBecameGranted: {
                coord.refreshAccessibilityStatus()
            }
        )
        finderCut.start(
            isEnabledProvider: { coord.finderCutEnabled },
            showHUDProvider: { coord.finderCutShowHUD },
            stickyMiniPillProvider: { coord.finderCutStickyMiniPill },
            hudPositionProvider: { coord.finderCutHUDPosition },
            hudSizeProvider: { coord.finderCutHUDSize },
            hapticEnabledProvider: { coord.finderCutHapticFeedback },
            soundEnabledProvider: { coord.soundFeedbackEnabled },
            cancelOnEscapeProvider: { coord.finderCutCancelOnEscape },
            skipHistoryProvider: { coord.finderCutSkipHistory },
            isSolidProvider: { coord.surfaceAppearance == .solid },
            fontScaleProvider: { coord.userFontScale },
            hideInScreenSharingProvider: { coord.effectiveHideInScreenSharing },
            isAnySurfaceVisibleProvider: isAnyPasteArcSurfaceVisible,
            isPasteSequenceHijackingProvider: {
                coord.pasteSequenceEnabled && coord.pasteAllSequenceTask != nil
            },
            onActiveCutStateChanged: { label, count in
                if count > 0 {
                    burnCopy.cancelWithoutWiping()
                }
                coord.activeFinderCutLabel = label
                coord.activeFinderCutCount = count
                menuBar.refreshStatusAppearance()
            },
            onAccessibilityBecameGranted: {
                coord.refreshAccessibilityStatus()
            }
        )
        burnCopy.configure(
            isEnabledProvider: { coord.burnCopyEnabled },
            timeoutSecondsProvider: { coord.burnCopyTimeoutSeconds },
            isSolidProvider: { coord.surfaceAppearance == .solid },
            fontScaleProvider: { coord.userFontScale },
            hideInScreenSharingProvider: { coord.effectiveHideInScreenSharing },
            isAnySurfaceVisibleProvider: isAnyPasteArcSurfaceVisible,
            soundEnabledProvider: { coord.soundFeedbackEnabled },
            onWillArm: {
                finderCut.cancelActiveCutFromUI()
            },
            onStateChanged: { isArmed, remainingSecs in
                let armedChanged = coord.isBurnCopyArmed != isArmed
                coord.isBurnCopyArmed = isArmed
                coord.burnCopyRemainingSeconds = remainingSecs
                if armedChanged {
                    menuBar.refreshStatusAppearance()
                }
            },
            onMissingAccessibility: {
                coord.notifyTransientFeedback("Burn Copy needs Accessibility permission")
            }
        )
        radial.startExternalDragMonitoring(
            extractClip: { dragPB in coord.makeExternalDraggedClip(from: dragPB) },
            configuration: { coord.radialWheelConfig },
            airClipConfig: { coord.airClipConfig },
            hideInScreenSharing: { coord.effectiveHideInScreenSharing },
            fontScale: { coord.userFontScale },
            onPrepareBasePayload: { item in coord.selectAndCopy(item, asPlainText: false) },
            onExecuteAsync: { item, action in
                let result = await coord.executeRadialMorphActionAsync(action, on: item)
                if action == .universalQueue {
                    Self.syncQueuePill(coordinator: coord, panelController: panel)
                }
                return result
            },
            onDropActivationResult: { result in
                Self.handleDropActivationFeedback(result, coordinator: coord)
            },
            onPinToAirOnDrop: { item, dropPoint, isExternal in
                if isExternal {
                    coord.saveExternalDraggedClipAndPinToAir(item, at: dropPoint)
                } else {
                    coord.pinToAir(item, at: dropPoint)
                }
            }
        ) {
            RadialMorphWheelView(
                session: radial.session,
                coordinator: coord
            )
        }
        let commitMenuBarClip: @MainActor (ClipItem, Bool) -> Void = { item, asPlain in
            let targetApp = menuBar.previousFrontmostApp
            menuBar.hidePopover(restoreFocus: false, animated: false)
            if !asPlain && item.sensitivity != .sensitiveSecret && TemplateEngine.hasAnyPlaceholder(in: item.plainTextPreview) {
                let customSpecs = TemplateEngine.customPlaceholderSpecs(in: item.plainTextPreview)
                if customSpecs.isEmpty {
                    let currentPB = PasteboardCoordinator.shared.readCurrentString() ?? ""
                    let rendered = TemplateEngine.render(template: item.plainTextPreview, values: [:], clipboardText: currentPB)
                    coord.recordUsage(for: item)
                    coord.copyCustomText(rendered, label: "Copied Dynamic Template")
                    if let targetApp { TargetAppTracker.shared.restoreFocus(to: targetApp) }
                    Self.triggerAutoPasteIfEnabled(coordinator: coord, panelController: panel, dismissPanel: false)
                } else {
                    coord.templateItemToFill = item
                    presentStage()
                }
                return
            }
            coord.dispatchDirectPaste(
                item,
                asPlainText: asPlain,
                applyDefaultPlainText: !asPlain,
                restoreFocusTo: targetApp
            )
        }
        menuBar.configure(
            enabled: coord.showInMenuBar,
            hideInScreenSharing: coord.effectiveHideInScreenSharing,
            statusStateProvider: {
                (
                    isPaused: coord.isCapturePaused,
                    queueCount: coord.pasteSequenceEnabled ? coord.pasteQueue.count : 0,
                    isRecording: coord.pasteSequenceEnabled && coord.pasteQueue.isRecording,
                    airCount: coord.activeAirClipCount,
                    activeCutCount: coord.activeFinderCutCount,
                    burnCopyArmed: coord.burnCopyEnabled && coord.isBurnCopyArmed,
                    revolverEnabled: coord.revolverEnabled,
                    airEnabled: coord.airClipConfig.isEnabled,
                    toggleShortcut: coord.shortcutConfig.bindings[.togglePanel]?.displayString
                )
            },
            onOpenMainStage: {
                menuBar.hidePopover(restoreFocus: false, animated: false)
                presentStage()
            },
            onOpenRevolver: {
                let prevApp = menuBar.previousFrontmostApp
                menuBar.hidePopover(restoreFocus: false, animated: false)
                Self.toggleGhostPasteHUDStatic(
                    coordinator: coord,
                    panelController: panel,
                    ghostController: ghost,
                    radialController: radial,
                    preferredTargetApp: prevApp,
                    onOpenSettings: openSettingsAction
                )
            },
            onPinLatestToAir: {
                menuBar.hidePopover(restoreFocus: false, animated: false)
                coord.pinLatestClipToAir()
            },
            onTogglePause: {
                coord.toggleCapturePauseQuick()
                menuBar.refreshStatusAppearance()
            },
            onPauseTimed: { duration in
                coord.pauseCapture(for: duration)
                menuBar.refreshStatusAppearance()
            },
            onPauseUntilAppSwitch: {
                coord.pauseCaptureUntilAppSwitch()
                menuBar.refreshStatusAppearance()
            },
            onClearClipboard: {
                coord.clearSystemClipboard()
            },
            onBurnNow: {
                burnCopy.burnImmediately(showBurnedHUD: true)
            },
            onOpenSettings: { section in
                menuBar.hidePopover(restoreFocus: false, animated: false)
                openSettingsAction(section)
            },
            onKeyEvent: { event in
                let clips = menuState.filteredClips(from: coord)
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if mods.contains(.command) {
                    let digitKeyMap: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5]
                    if let idx = digitKeyMap[event.keyCode], idx < clips.count {
                        commitMenuBarClip(clips[idx], mods.contains(.shift))
                        return true
                    }
                }
                switch event.keyCode {
                case 125:
                    menuState.moveSelection(by: 1, count: clips.count)
                    return true
                case 126:
                    menuState.moveSelection(by: -1, count: clips.count)
                    return true
                case 36, 76:
                    if !clips.isEmpty {
                        let clamped = min(max(menuState.selectedIndex, 0), clips.count - 1)
                        commitMenuBarClip(clips[clamped], mods.contains(.shift))
                        return true
                    }
                    return false
                default:
                    return false
                }
            },
            buildPopoverView: {
                menuState.reset()
                return AnyView(
                    MenuBarPopoverView(
                        coordinator: coord,
                        state: menuState,
                        onPasteClip: { item, asPlain in
                            commitMenuBarClip(item, asPlain)
                        },
                        onEnqueueClip: { item in
                            _ = coord.enqueueClipsIntoSequence([item], openDrawer: false)
                            Self.syncQueuePill(coordinator: coord, panelController: panel)
                        },
                        onPinClipToAir: { item in
                            menuBar.hidePopover(restoreFocus: false, animated: false)
                            coord.pinToAir(item, at: NSEvent.mouseLocation)
                        },
                        onOpenMainStage: {
                            menuBar.hidePopover(restoreFocus: false, animated: false)
                            presentStage()
                        },
                        onOpenRevolver: {
                            let prevApp = menuBar.previousFrontmostApp
                            menuBar.hidePopover(restoreFocus: false, animated: false)
                            Self.toggleGhostPasteHUDStatic(
                                coordinator: coord,
                                panelController: panel,
                                ghostController: ghost,
                                radialController: radial,
                                preferredTargetApp: prevApp,
                                onOpenSettings: openSettingsAction
                            )
                        },
                        onOpenSettings: { section in
                            menuBar.hidePopover(restoreFocus: false, animated: false)
                            openSettingsAction(section)
                        },
                        onDismiss: {
                            menuBar.hidePopover(restoreFocus: false, animated: false)
                        }
                    )
                )
            }
        )
        Self.presentMainStageHandler = presentStage
        appDelegate.onApplyDockPolicy = {
            coord.applyDockIconPolicy()
            coord.applyColorThemeMode()
        }
        appDelegate.onPresentMainStage = presentStage
        appDelegate.isMainStageVisible = { panel.isVisible }
        appDelegate.isAuxiliaryWindowVisible = { settings.isVisible || ghost.isVisible || menuBar.isVisible || Self.studioController.isVisible || UpdateWindowController.shared.isVisible || NativeQuickLookController.shared.isVisible }
        appDelegate.onRevealClipFromSpotlight = { clipID in
            presentStage()
            coord.revealClipFromSystem(id: clipID, sourceLabel: "Spotlight")
        }
        appDelegate.onOpenDeepLink = { link in
            switch link {
            case .openMainStage:
                presentStage()
            case .openRevolver:
                Self.toggleGhostPasteHUDStatic(coordinator: coord, panelController: panel, ghostController: ghost, radialController: radial, onOpenSettings: openSettingsAction)
            case .search(let query):
                presentStage()
                coord.searchText = query
                coord.triggerSearchFocus()
            case .pinLatestToAir:
                coord.pinLatestClipToAir()
            case .toggleAirGhost:
                coord.toggleAllAirClipsGhostMode()
            case .closeAllAirClips:
                coord.closeAllAirClips()
            case .pauseCapture(let minutes):
                coord.pauseCapture(for: TimeInterval(minutes * 60))
            case .resumeCapture:
                coord.resumeCapture()
            case .clearClipboard:
                coord.clearSystemClipboard()
            case .revealClip(let clipID):
                presentStage()
                coord.revealClipFromSystem(id: clipID, sourceLabel: "Link")
            case .activateLicense(let key):
                openSettingsAction(.general)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    switch LicenseManager.shared.activate(licenseKey: key) {
                    case .success(let payload):
                        let label = payload.licensee.isEmpty ? payload.keyID : payload.licensee
                        coord.notifyTransientFeedback("PasteArc Lifetime activated (\(label))")
                    case .failure(let error):
                        coord.notifyTransientFeedback(error.localizedDescription)
                    }
                }
            }
        }
        appDelegate.onWillTerminate = {
            menuBar.stop()
            airClips.stop()
            inlineHook.stop()
            finderCut.stop()
            burnCopy.stop()
            radial.stopExternalDragMonitoring()
            resilience.stop()
            relaunchWatcher.stop()
            coord.stop()
            AppCoordinator.cleanupMultiDragTempFiles(olderThanSeconds: 0)
        }
        PasteArcCommandRouter.shared.registerHandler { command in
            switch command {
            case .openMainStage:
                presentStage()
            case .openRevolver:
                Self.toggleGhostPasteHUDStatic(coordinator: coord, panelController: panel, ghostController: ghost, radialController: radial, onOpenSettings: openSettingsAction)
            case .openShakeStudio:
                panel.hide(restoreFocus: false)
                ghost.hide(restoreFocus: false)
                Self.studioController.show(coordinator: coord, initialCategory: coord.selectedItem.map(RadialWheelCategory.from(item:)) ?? .image)
            case .pauseCapture(let seconds):
                coord.pauseCapture(for: seconds)
            case .resumeCapture:
                coord.resumeCapture()
            case .pinLatestToAir:
                coord.pinLatestClipToAir()
            case .toggleAirGhost:
                coord.toggleAllAirClipsGhostMode()
            case .closeAllAirClips:
                coord.closeAllAirClips()
            case .clearClipboard:
                coord.clearSystemClipboard()
            case .saveText(let text, let pinToAir):
                coord.saveTextFromSystem(text, pinToAir: pinToAir, sourceName: "Shortcuts")
            }
        }
        let failedShortcuts = Self.registerGlobalShortcutsStatic(
            coordinator: coord,
            panelController: panel,
            ghostController: ghost,
            radialController: radial,
            settingsController: settings
        )
        if !failedShortcuts.isEmpty {
            let names = failedShortcuts.map(\.displayName).joined(separator: ", ")
            let isFullyStealth = !coord.showInDock && !coord.showInMenuBar
            let primaryFailed = failedShortcuts.contains(.togglePanel)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                coord.notifyTransientFeedback("Shortcut conflict (\(names)) — customize in Settings")
                if isFullyStealth && primaryFailed {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "PasteArc Shortcut Conflict"
                    alert.informativeText = "Another app is using PasteArc's main shortcut while the Dock icon is hidden. Customize the shortcut in Settings, or reopen PasteArc anytime from Spotlight."
                    alert.addButton(withTitle: "Open Shortcut Settings")
                    alert.addButton(withTitle: "OK")
                    if ModalPresentationHelper.runAlert(alert) == .alertFirstButtonReturn {
                        openSettingsAction(.shortcuts)
                    }
                }
            }
        }
    }

    var body: some Scene {
        Settings {
            EmptyView()
                .frame(width: 0, height: 0)
                .onAppear {
                    // Prevent macOS/SwiftUI from ever displaying a phantom empty Settings window
                    // (PasteArc uses its own native AppKit SettingsWindowController).
                    DispatchQueue.main.async {
                        for win in NSApp.windows where win.identifier?.rawValue.contains("SwiftUI_Settings") == true
                            || win.className.contains("SettingsWindow") {
                            win.orderOut(nil)
                            win.close()
                        }
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    Self.openSettingsWindow(
                        section: .general,
                        coordinator: coordinator,
                        panelController: panelController,
                        ghostController: ghostController,
                        settingsController: settingsController,
                        radialController: radialController,
                        onShortcutsUpdated: {
                            Self.registerGlobalShortcutsStatic(
                                coordinator: coordinator,
                                panelController: panelController,
                                ghostController: ghostController,
                                radialController: radialController,
                                settingsController: settingsController
                            )
                        }
                    )
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
