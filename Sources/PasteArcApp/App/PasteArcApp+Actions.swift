import AppKit
import SwiftUI
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices

extension PasteArcApp {
    @discardableResult
    static func registerGlobalShortcutsStatic(
        coordinator: AppCoordinator,
        panelController: FloatingPanelController,
        ghostController: InlineGhostPanelController,
        radialController: RadialMorphPanelController,
        settingsController: SettingsWindowController
    ) -> [ShortcutAction] {
        coordinator.shortcutManager.unregisterAll()
        var failed: [ShortcutAction] = []
        let bindings = coordinator.shortcutConfig.bindings
        let openSettings: @MainActor (SettingsSection) -> Void = { section in
            Self.openSettingsWindow(
                section: section,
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
        if let toggleCombo = bindings[.togglePanel] {
            if !coordinator.shortcutManager.register(action: .togglePanel, combo: toggleCombo, handler: {
                ghostController.hide(restoreFocus: false)
                if !panelController.isVisible {
                    coordinator.prepareForReopen()
                }
                panelController.toggle(
                    hideInScreenSharing: coordinator.hideInScreenSharing,
                    layoutSpec: StageLayoutSpec(viewMode: coordinator.viewMode, showTimeline: coordinator.showTimeMachine, showSequenceRail: coordinator.pasteSequenceEnabled && coordinator.pasteQueue.isDrawerExpanded),
                    shouldDismissOnFocusLoss: { coordinator.shouldAutoDismissOnFocusLoss },
                    onKeyDown: { event in Self.handleMainStageKeyDown(event, coordinator: coordinator, panelController: panelController, onOpenRevolver: { Self.toggleGhostPasteHUDStatic(coordinator: coordinator, panelController: panelController, ghostController: ghostController, radialController: radialController, onOpenSettings: openSettings) }, onOpenSettings: openSettings) }
                ) {
                    Self.buildRootView(coordinator: coordinator, panelController: panelController, ghostController: ghostController, radialController: radialController, onOpenSettings: openSettings)
                }
                Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
            }) {
                failed.append(.togglePanel)
            }
        }
        if coordinator.revolverEnabled, let ghostCombo = bindings[.inlineGhostPaste] {
            if !coordinator.shortcutManager.register(action: .inlineGhostPaste, combo: ghostCombo, handler: {
                Self.toggleGhostPasteHUDStatic(
                    coordinator: coordinator,
                    panelController: panelController,
                    ghostController: ghostController,
                    radialController: radialController,
                    onOpenSettings: openSettings
                )
            }) {
                failed.append(.inlineGhostPaste)
            }
        }
        if let plainCombo = bindings[.copyLatestPlainText] {
            if !coordinator.shortcutManager.register(action: .copyLatestPlainText, combo: plainCombo, handler: {
                if coordinator.copyLatestAsPlainText() {
                    Self.triggerAutoPasteIfEnabled(coordinator: coordinator, panelController: panelController, dismissPanel: false)
                }
            }) {
                failed.append(.copyLatestPlainText)
            }
        }
        if coordinator.pasteSequenceEnabled, let queueCombo = bindings[.copyNextQueued] {
            if !coordinator.shortcutManager.register(action: .copyNextQueued, combo: queueCombo, handler: {
                coordinator.dispatchNextQueuedItem()
                Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
            }) {
                failed.append(.copyNextQueued)
            }
        }
        if coordinator.pasteSequenceEnabled, let recordCombo = bindings[.toggleSequenceRecord] {
            if !coordinator.shortcutManager.register(action: .toggleSequenceRecord, combo: recordCombo, handler: {
                coordinator.pasteQueue.isRecording.toggle()
                if coordinator.pasteQueue.isRecording { coordinator.pasteQueue.isPaused = false }
                coordinator.notifyTransientFeedback(coordinator.pasteQueue.isRecording ? "Recording Paste Sequence" : "Stopped Recording Sequence")
                Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
            }) {
                failed.append(.toggleSequenceRecord)
            }
        }
        if coordinator.pasteSequenceEnabled, let skipCombo = bindings[.skipSequenceStep] {
            if !coordinator.shortcutManager.register(action: .skipSequenceStep, combo: skipCombo, handler: {
                guard !coordinator.pasteQueue.isEmpty else { return }
                coordinator.pasteQueue.skipNext()
                coordinator.notifyTransientFeedback("Skipped Sequence Step")
                Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
            }) {
                failed.append(.skipSequenceStep)
            }
        }
        if let pauseCombo = bindings[.toggleCapturePause] {
            if !coordinator.shortcutManager.register(action: .toggleCapturePause, combo: pauseCombo, handler: { coordinator.toggleCapturePauseQuick() }) {
                failed.append(.toggleCapturePause)
            }
        }
        if coordinator.airClipConfig.isEnabled, let pinAirCombo = bindings[.pinLatestToAir] {
            if !coordinator.shortcutManager.register(action: .pinLatestToAir, combo: pinAirCombo, handler: { coordinator.pinLatestClipToAir() }) {
                failed.append(.pinLatestToAir)
            }
        }
        if coordinator.airClipConfig.isEnabled, let ghostAirCombo = bindings[.toggleAirGhostMode] {
            if !coordinator.shortcutManager.register(action: .toggleAirGhostMode, combo: ghostAirCombo, handler: { coordinator.toggleAllAirClipsGhostMode() }) {
                failed.append(.toggleAirGhostMode)
            }
        }
        if coordinator.burnCopyEnabled, let burnCombo = bindings[.burnCopy] {
            if !coordinator.shortcutManager.register(action: .burnCopy, combo: burnCombo, handler: { coordinator.onTriggerBurnCopyRequested?() }) {
                failed.append(.burnCopy)
            }
        }
        return failed
    }

    static func toggleGhostPasteHUDStatic(
        coordinator: AppCoordinator,
        panelController: FloatingPanelController,
        ghostController: InlineGhostPanelController,
        radialController: RadialMorphPanelController,
        preferredTargetApp: NSRunningApplication? = nil,
        preferredAnchorFrame: NSRect? = nil,
        preferredAnchorIsTextBox: Bool = false,
        preferredHookAnchor: RevolverHookAnchor? = nil,
        onOpenSettings: @escaping @MainActor (SettingsSection) -> Void
    ) {
        guard coordinator.revolverEnabled else { return }
        let anchorFrame = preferredAnchorFrame ?? panelController.currentPanelFrame
        panelController.hide(restoreFocus: false)
        let revolverItems = coordinator.recentUnfilteredItems.isEmpty ? coordinator.items : coordinator.recentUnfilteredItems
        guard !revolverItems.isEmpty else {
            coordinator.notifyTransientFeedback("Clipboard is empty — copy something first")
            return
        }
        let openFull: @MainActor () -> Void = {
            coordinator.prepareForReopen()
            panelController.show(
                hideInScreenSharing: coordinator.hideInScreenSharing,
                layoutSpec: StageLayoutSpec(viewMode: coordinator.viewMode, showTimeline: coordinator.showTimeMachine, showSequenceRail: coordinator.pasteSequenceEnabled && coordinator.pasteQueue.isDrawerExpanded),
                shouldDismissOnFocusLoss: { coordinator.shouldAutoDismissOnFocusLoss },
                onKeyDown: { event in Self.handleMainStageKeyDown(event, coordinator: coordinator, panelController: panelController, onOpenRevolver: { Self.toggleGhostPasteHUDStatic(coordinator: coordinator, panelController: panelController, ghostController: ghostController, radialController: radialController, onOpenSettings: onOpenSettings) }, onOpenSettings: onOpenSettings) }
            ) {
                Self.buildRootView(coordinator: coordinator, panelController: panelController, ghostController: ghostController, radialController: radialController, onOpenSettings: onOpenSettings)
            }
            Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
            coordinator.triggerSearchFocus()
        }
        let handleRevolverStampFeedback: @MainActor (DirectStampCommitResult) -> Void = { res in
            switch res {
            case .blockedBySecureInput:
                coordinator.notifyTransientFeedback("Copied — Press ⌘V (macOS Secure Input active)")
            case .copiedToClipboard where coordinator.autoPasteEnabled && !AccessibilityPermissionHelper.isAccessibilityGranted:
                coordinator.notifyTransientFeedback("Copied — grant Accessibility for Direct Paste")
            default:
                break
            }
        }
        let handleRevolverCommit: @MainActor (Bool) -> Void = { asPlain in
            guard let active = ghostController.session.activeItem else {
                ghostController.hide(restoreFocus: true)
                return
            }
            Task { @MainActor in
                let prep = await coordinator.prepareRevolverCommit(for: active, asPlainText: asPlain)
                switch prep {
                case .cancelled:
                    ghostController.hide(restoreFocus: true)
                case .openTemplateFillOnMainStage(let tplItem):
                    ghostController.hide(restoreFocus: false)
                    coordinator.templateItemToFill = tplItem
                    openFull()
                case .readyToStamp(let item, let resolvedPlain, let overrideText):
                    ghostController.commitStamp(
                        asPlainText: resolvedPlain,
                        autoPasteEnabled: coordinator.autoPasteEnabled,
                        onResult: handleRevolverStampFeedback
                    ) { _, plain in
                        if let overrideText {
                            coordinator.recordUsage(for: item)
                            coordinator.copyCustomText(overrideText, label: "Copied Dynamic Template")
                        } else {
                            await coordinator.selectAndCopyAsync(item, asPlainText: plain, applyDefaultPlainText: true)
                        }
                    }
                }
            }
        }
        ghostController.toggle(
            items: revolverItems,
            hideInScreenSharing: coordinator.hideInScreenSharing,
            fallbackTargetApp: preferredTargetApp ?? panelController.previousFrontmostAppRef,
            fallbackAnchorFrame: anchorFrame,
            fallbackAnchorIsTextBox: preferredAnchorIsTextBox,
            hookAnchor: preferredHookAnchor,
            onOpenFullStage: openFull,
            onPinToAir: { item, dropPoint in
                coordinator.pinToAir(item, at: dropPoint)
            },
            onTogglePin: { coordinator.togglePin($0) },
            onDeleteItem: { coordinator.commitDeleteFromRevolver($0) },
            onUndoDeleteItem: { coordinator.commitRestoreFromRevolver($0) },
            onAutoCommit: handleRevolverCommit
        ) {
            InlineGhostPasteView(
                session: ghostController.session,
                coordinator: coordinator,
                onCommit: handleRevolverCommit,
                onConfirmDelete: {
                    ghostController.confirmPendingDelete()
                },
                onCancelDelete: {
                    ghostController.cancelPendingDelete()
                },
                onDeleteItem: { item in
                    ghostController.deleteItemNow(item)
                },
                onUndoDelete: {
                    ghostController.undoLastRevolverDelete()
                },
                onTogglePin: { item in
                    coordinator.togglePin(item)
                    if let idx = ghostController.session.items.firstIndex(where: { $0.id == item.id }) {
                        ghostController.session.items[idx].isPinned.toggle()
                    }
                },
                onPinToAir: { item in
                    ghostController.hide(restoreFocus: false)
                    coordinator.pinToAir(item, at: NSEvent.mouseLocation)
                }
            )
        }
    }

    /// Direct Distribution Auto-Paste: dismisses panel, restores target app focus via `TargetAppTracker`,
    /// awaits event-driven activation via `FocusHandoffEngine`, and fires layout-aware Cmd+V with app-adaptive timing.
    static func triggerAutoPasteIfEnabled(
        coordinator: AppCoordinator,
        panelController: FloatingPanelController,
        dismissPanel: Bool
    ) {
        let targetApp = TargetAppTracker.shared.resolvedTargetApp(fallback: panelController.previousFrontmostAppRef)
        let targetName = targetApp?.localizedName
        if dismissPanel {
            coordinator.resetTransientOverlays()
            panelController.hide(restoreFocus: true, animated: false)
        } else {
            TargetAppTracker.shared.restoreFocus(to: targetApp)
        }
        guard coordinator.autoPasteEnabled else {
            coordinator.notifyTransientFeedback("Copied — Press ⌘V")
            return
        }
        coordinator.refreshAccessibilityStatus()
        guard coordinator.isAccessibilityGranted else {
            coordinator.notifyTransientFeedback("Copied — Press ⌘V (Enable Accessibility for Auto-Paste)")
            return
        }
        Task { @MainActor in
            let pasteResult = await FocusHandoffEngine.waitAndTriggerPaste(
                for: targetApp,
                alreadyFrontmost: false
            )
            switch pasteResult {
            case .stampedDirectly:
                if let targetName, !targetName.isEmpty {
                    coordinator.notifyTransientFeedback("Pasted into \(targetName)")
                }
            case .blockedBySecureInput:
                coordinator.notifyTransientFeedback("Copied — Press ⌘V (macOS Secure Input active)")
            case .copiedToClipboard:
                coordinator.notifyTransientFeedback("Copied — Press ⌘V")
            }
        }
    }

    /// Delegates AppKit keyDown events for the main floating stage to `MainStageKeyRouter`.
    static func handleMainStageKeyDown(
        _ event: NSEvent,
        coordinator: AppCoordinator,
        panelController: FloatingPanelController,
        onOpenRevolver: (() -> Void)? = nil,
        onOpenSettings: @escaping @MainActor (SettingsSection) -> Void
    ) -> Bool {
        MainStageKeyRouter.handleKeyDown(
            event,
            coordinator: coordinator,
            panelController: panelController,
            onOpenRevolver: onOpenRevolver,
            onOpenSettings: onOpenSettings,
            onSyncQueuePill: { Self.syncQueuePill(coordinator: coordinator, panelController: panelController) },
            onTriggerAutoPaste: { dismiss in
                Self.triggerAutoPasteIfEnabled(coordinator: coordinator, panelController: panelController, dismissPanel: dismiss)
            }
        )
    }

    static func openSettingsWindow(
        section: SettingsSection,
        coordinator: AppCoordinator,
        panelController: FloatingPanelController,
        ghostController: InlineGhostPanelController,
        settingsController: SettingsWindowController,
        radialController: RadialMorphPanelController,
        onShortcutsUpdated: @escaping () -> [ShortcutAction]
    ) {
        coordinator.resetTransientOverlays()
        coordinator.selectedSettingsSection = section
        panelController.hide(restoreFocus: false)
        ghostController.hide(restoreFocus: false)
        settingsController.show(hideInScreenSharing: coordinator.hideInScreenSharing) {
            SettingsWindowView(
                coordinator: coordinator,
                onShortcutsUpdated: onShortcutsUpdated,
                onTestRadialWheel: { category in
                    Self.previewRadialWheelStatic(for: category, coordinator: coordinator, radialController: radialController)
                },
                onOpenShakeWheelStudio: { category in
                    panelController.hide(restoreFocus: false)
                    ghostController.hide(restoreFocus: false)
                    Self.studioController.show(coordinator: coordinator, initialCategory: category)
                },
                onReplayFeatureGuide: {
                    settingsController.close()
                    Self.presentMainStageHandler?()
                    coordinator.openFeatureGuide()
                }
            )
        }
    }

    static func previewRadialWheelStatic(
        for category: RadialWheelCategory,
        coordinator: AppCoordinator,
        radialController: RadialMorphPanelController
    ) {
        let sampleItem = coordinator.items.first(where: { RadialWheelCategory.from(item: $0) == category })
            ?? {
                switch category {
                case .pdfDocs:
                    return ClipItem(
                        contentHash: "preview-pdfDocs",
                        kind: .file,
                        title: "Sample.pdf",
                        plainTextPreview: "Sample.pdf",
                        fileURLStrings: ["file:///tmp/Sample.pdf"]
                    )
                case .media:
                    return ClipItem(
                        contentHash: "preview-media",
                        kind: .file,
                        title: "Sample.mp4",
                        plainTextPreview: "Sample.mp4",
                        fileURLStrings: ["file:///tmp/Sample.mp4"]
                    )
                case .file:
                    return ClipItem(
                        contentHash: "preview-file",
                        kind: .file,
                        title: "Sample.zip",
                        plainTextPreview: "Sample.zip",
                        fileURLStrings: ["file:///tmp/Sample.zip"]
                    )
                case .citation:
                    return ClipItem(
                        contentHash: "preview-citation",
                        kind: .plainText,
                        title: "pubmed-sample.nbib",
                        plainTextPreview: """
                        TY  - JOUR
                        TI  - Offline Bibliographic Workflows for Systematic Reviews
                        AU  - Smith, Jane A.
                        AU  - Doe, John B.
                        JO  - Journal of Medical Informatics
                        PY  - 2026
                        VL  - 42
                        IS  - 3
                        SP  - 118
                        EP  - 126
                        DO  - 10.1000/jmi.2026.042
                        ER  - 
                        """
                    )
                default:
                    return ClipItem(
                        contentHash: "preview-\(category.rawValue)",
                        kind: category.baseClipKind,
                        title: "Sample \(category.displayName)",
                        plainTextPreview: category == .color ? "#0A84FF" : "Sample \(category.displayName) Clip"
                    )
                }
            }()
        let actions = coordinator.radialWheelConfig.slices(for: category)

        radialController.showInteractivePreview(
            for: sampleItem,
            actions: actions,
            hideInScreenSharing: coordinator.hideInScreenSharing,
            onExecuteAsync: { item, action in
                await coordinator.executeRadialMorphActionAsync(action, on: item)
            }
        ) {
            RadialMorphWheelView(
                session: radialController.session,
                coordinator: coordinator,
                onSelectPreviewSlice: { idx in
                    radialController.triggerPreviewAction(at: idx)
                },
                onSelectPreviewSubAction: { subIdx in
                    radialController.triggerPreviewSubAction(at: subIdx)
                },
                onDismissPreview: {
                    radialController.stopSession(immediate: false)
                }
            )
        }
    }

    static func buildRootView(
        coordinator: AppCoordinator,
        panelController: FloatingPanelController,
        ghostController: InlineGhostPanelController,
        radialController: RadialMorphPanelController,
        onOpenSettings: @escaping @MainActor (SettingsSection) -> Void
    ) -> PasteArcRootView {
        PasteArcRootView(
            coordinator: coordinator,
            onDismiss: { panelController.hide(restoreFocus: true) },
            onCommitPaste: {
                Self.triggerAutoPasteIfEnabled(coordinator: coordinator, panelController: panelController, dismissPanel: true)
            },
            onPasteNextSequence: {
                panelController.hide(restoreFocus: true, animated: false)
                coordinator.dispatchNextQueuedItem()
                Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
            },
            onPasteAllSequence: {
                coordinator.pasteAllInSequence {
                    panelController.hide(restoreFocus: true)
                }
            },
            onPasteSequenceBundle: { format in
                coordinator.pasteSequenceBundle(format: format) {
                    panelController.hide(restoreFocus: true)
                }
            },
            onSyncQueuePill: {
                Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
            },
            onBeginDrag: { draggedItem in
                coordinator.beginInternalDrag(draggedItem)
                // Shake Wheel morphs a single item; never start it during multi-item drags
                // so onPrepareBasePayload cannot overwrite a multi-item drag with 1 clip.
                guard coordinator.resolvedDragItems(startingFrom: draggedItem).count <= 1 else { return }
                radialController.beginDragSession(
                    for: draggedItem,
                    configuration: coordinator.radialWheelConfig,
                    airClipConfig: coordinator.airClipConfig,
                    hideInScreenSharing: coordinator.hideInScreenSharing,
                    fontScale: coordinator.userFontScale,
                    dragPayloadSessionIDProvider: { coordinator.activeDragPayloadSessionID },
                    mainPanelFrameProvider: { panelController.currentPanelFrame },
                    onDragExitedMainPanel: {
                        panelController.hideForExternalDrag()
                    },
                    onWheelPresented: {
                        coordinator.didUseShakeWheelInCurrentDrag = true
                    },
                    wasInternalDropHandled: { coordinator.didHandleInternalDrop },
                    onDragEnded: {
                        coordinator.endInternalDrag()
                    },
                    onPrepareBasePayload: { item in
                        guard !(coordinator.requireTouchIDForSecrets && item.sensitivity == .sensitiveSecret) else { return }
                        coordinator.selectAndCopy(item, asPlainText: false)
                    },
                    onExecuteAsync: { item, action in
                        let result = await coordinator.executeRadialMorphActionAsync(action, on: item)
                        if action == .universalQueue {
                            Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
                        }
                        return result
                    },
                    onDropActivationResult: { result in
                        Self.handleDropActivationFeedback(result, coordinator: coordinator)
                    },
                    onPinToAirOnDrop: { item, dropPoint, isExternal in
                        if isExternal {
                            coordinator.saveExternalDraggedClipAndPinToAir(item, at: dropPoint)
                        } else {
                            coordinator.pinToAir(item, at: dropPoint)
                        }
                    }
                ) {
                    RadialMorphWheelView(
                        session: radialController.session,
                        coordinator: coordinator
                    )
                }
            },
            onOpenRevolver: {
                Self.toggleGhostPasteHUDStatic(
                    coordinator: coordinator,
                    panelController: panelController,
                    ghostController: ghostController,
                    radialController: radialController,
                    onOpenSettings: onOpenSettings
                )
            },
            onOpenShakeWheelStudio: {
                panelController.hide(restoreFocus: false)
                ghostController.hide(restoreFocus: false)
                Self.studioController.show(
                    coordinator: coordinator,
                    initialCategory: coordinator.selectedItem.map(RadialWheelCategory.from(item:)) ?? .image
                )
            },
            onOpenSettings: onOpenSettings
        )
    }

    static func handleDropActivationFeedback(
        _ result: DropActivationResult,
        coordinator: AppCoordinator
    ) {
        switch result {
        case .missingAccessibilityPermission:
            coordinator.notifyTransientFeedback("Morphed & Copied — Grant Accessibility for Auto-Paste")
        case .blockedBySecureInput:
            coordinator.notifyTransientFeedback("Morphed & Copied — Press ⌘V (macOS Secure Input active)")
        case .pastedIntoTarget, .delegatedToNativeDrop, .targetUnavailable:
            break
        }
    }

    static func syncQueuePill(
        coordinator: AppCoordinator,
        panelController: FloatingPanelController
    ) {
        let shouldShowFloatingPill = coordinator.pasteSequenceEnabled && (!coordinator.pasteQueue.isEmpty || coordinator.pasteQueue.isRecording || coordinator.pasteQueue.justCompleted) && !panelController.isVisible
        panelController.updateQueuePill(
            visible: shouldShowFloatingPill,
            hideInScreenSharing: coordinator.hideInScreenSharing,
            position: coordinator.pasteQueue.hudPosition,
            density: coordinator.pasteQueue.hudDensity
        ) {
            PasteQueuePillView(
                queue: coordinator.pasteQueue,
                fontScale: coordinator.userFontScale,
                directAutoPasteReady: coordinator.autoPasteEnabled && coordinator.isAccessibilityGranted,
                onPasteNext: {
                    coordinator.dispatchNextQueuedItem()
                    Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
                },
                onPasteAll: {
                    coordinator.pasteAllInSequence {
                        panelController.restorePreviousAppFocus()
                    }
                    Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
                },
                onOpenDrawer: {
                    coordinator.pasteQueue.isDrawerExpanded = true
                    Self.presentMainStageHandler?()
                },
                onClear: {
                    coordinator.pasteQueue.clear()
                    Self.syncQueuePill(coordinator: coordinator, panelController: panelController)
                }
            )
        }
    }
}
