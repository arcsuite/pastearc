import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AppCore
import CoreModels
import ContentIntelligence
import DesignSystem
import PasteDispatch
import StorageEngine
import PlatformServices

private enum StageScrollAnchor {
    static let origin = "pastearc-stage-scroll-origin"
}

@MainActor
@Observable
final class StageEntranceState {
    var topDockVisible: Bool = true
    var mainStageVisible: Bool = true
    var isConfirmingEmptyTrash: Bool = false
    var isContentDropTargeted: Bool = false
    let newSnippetDraft = NewSnippetDraftState()
    let onboardingState = InteractiveOnboardingState()
}

/// Center-Stage Modular Floating Spatial Canvas:
/// 1) Top detached floating dock (Modular Search Bar + detached Pause, Timeline & Close pills)
/// 2) Main Clipboard Module (`Liquid Glass` or `Solid`) with 3 switchable views + ScrollViewReader auto-scroll
/// 3) Detached enriched Time Machine drawer smoothly gliding open below the clipboard module.
struct PasteArcRootView: View {
    @Bindable var coordinator: AppCoordinator
    @Environment(\.colorSchemeContrast) var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Namespace private var selectionNamespace
    @Namespace var viewSwitcherNamespace
    @State var entrance = StageEntranceState()
    var onDismiss: () -> Void
    var onCommitPaste: () -> Void = {}
    var onPasteNextSequence: () -> Void = {}
    var onPasteAllSequence: () -> Void = {}
    var onPasteSequenceBundle: (SequenceBundleFormat) -> Void = { _ in }
    var onSyncQueuePill: () -> Void
    var onBeginDrag: (ClipItem) -> Void = { _ in }
    var onOpenRevolver: () -> Void = {}
    var onOpenShakeWheelStudio: () -> Void = {}
    var onOpenSettings: (SettingsSection) -> Void = { _ in }

    var isSolid: Bool {
        coordinator.surfaceAppearance == .solid
    }

    var isDirectAutoPasteActive: Bool {
        coordinator.autoPasteEnabled && coordinator.isAccessibilityGranted
    }

    private var baseAmbientMode: AmbientActivityMode {
        if coordinator.isCapturePaused {
            return .paused
        }
        if !coordinator.ocrInProgressIDs.isEmpty {
            return .ocrScanning
        }
        if coordinator.showTimeMachine || coordinator.timeMachineMinutesBack > 0 {
            return .scrubbingTimeline
        }
        if !coordinator.searchText.isEmpty {
            return .searching
        }
        if let active = coordinator.selectedItem {
            if active.sensitivity == .sensitiveSecret {
                return .selectionHint(red: 1.0, green: 0.62, blue: 0.04)
            }
            if (active.kind == .color || (active.kind == .plainText && active.plainTextPreview.count <= 48)),
               let c = coordinator.analyzer.detectColor(in: active.plainTextPreview) {
                return .selectionHint(red: c.red, green: c.green, blue: c.blue)
            }
            switch active.kind {
            case .code: return .selectionHint(red: 0.35, green: 0.34, blue: 0.84)
            case .url: return .selectionHint(red: 0.19, green: 0.69, blue: 0.78)
            case .image: return .selectionHint(red: 0.69, green: 0.32, blue: 0.87)
            case .file:
                if let rgb = FileVisualMetadataCache.shared.summary(for: active)?.primary.accentRGB {
                    return .selectionHint(red: rgb.r, green: rgb.g, blue: rgb.b)
                }
                return .selectionHint(red: 1.0, green: 0.58, blue: 0.0)
            case .richText, .plainText, .color: break
            }
        }
        return .idle
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { geo in
                let sequenceExtraW: CGFloat = coordinator.isSequenceSlotAllocated ? FloatingPanelController.sequenceRailExtraWidth : 0
                let timelineExtraH: CGFloat = coordinator.isTimelineSlotAllocated ? FloatingPanelController.timelineSlotExtraHeight : 0
                let mainColumnWidth = max(320, geo.size.width - sequenceExtraW)
                let mainStageHeight = max(200, geo.size.height - 54 - timelineExtraH)

                ZStack(alignment: .topLeading) {
                    // Main Column: Top Dock + Main Clipboard Stage + Reserved Timeline Slot
                    // Width & Height stay 100% locked during both appear and disappear of Sequence & Timeline!
                    VStack(spacing: 10) {
                        SpotlightCommandBarView(
                            coordinator: coordinator,
                            onDismiss: onDismiss,
                            onOpenRevolver: onOpenRevolver,
                            onOpenShakeWheelStudio: onOpenShakeWheelStudio,
                            onOpenSettings: onOpenSettings,
                            onSyncQueuePill: onSyncQueuePill
                        )
                        .frame(width: mainColumnWidth, height: 44)
                        .opacity(entrance.topDockVisible ? 1.0 : 0.0)
                        .offset(y: entrance.topDockVisible || reduceMotion ? 0 : -8)
                        .scaleEffect(entrance.topDockVisible || reduceMotion ? 1.0 : 0.985)

                        ZStack(alignment: .bottom) {
                            LiquidStageContainer(cornerRadius: 20, isSolid: isSolid) {
                                VStack(spacing: 0) {
                                    let isModalOverlay = coordinator.showFeatureGuide || coordinator.showNewSnippetSheet || coordinator.showShortcutsSheet
                                    if !isModalOverlay {
                                        unifiedFilterStrip

                                        VStack(spacing: 0) {
                                            stageStatusBanners
                                        }
                                        .clipped()
                                        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.dismissAccessibilityBanner)
                                        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.pasteQueue.burstSuggestedItems.isEmpty)

                                        hairlineHorizontal
                                    }

                                    mainContentArea
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .overlay(alignment: .top) {
                                            if entrance.isContentDropTargeted,
                                               coordinator.activeDraggedItem != nil,
                                               (coordinator.selectedPinboardID != nil || coordinator.showPinnedOnly),
                                               !coordinator.showRecentlyDeleted {
                                                ZStack(alignment: .top) {
                                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                        .strokeBorder(ColorTokens.accent.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                                                        .padding(6)
                                                    HStack(spacing: 6) {
                                                        Image(systemName: "plus.circle.fill")
                                                            .font(.system(size: 11, weight: .semibold))
                                                            .foregroundStyle(ColorTokens.accent)
                                                        Text("Drop to copy into \(coordinator.activeCollectionName)")
                                                            .font(.system(size: 11 * coordinator.userFontScale, weight: .semibold))
                                                            .foregroundStyle(ColorTokens.primaryText)
                                                    }
                                                    .padding(.horizontal, 12)
                                                    .padding(.vertical, 5)
                                                    .background {
                                                        if isSolid {
                                                            Color(nsColor: .windowBackgroundColor)
                                                        } else {
                                                            Rectangle().fill(.ultraThinMaterial)
                                                        }
                                                    }
                                                    .clipShape(Capsule())
                                                    .overlay(Capsule().strokeBorder(ColorTokens.accent.opacity(0.45), lineWidth: 0.8))
                                                    .shadow(color: Color.black.opacity(0.14), radius: 8, y: 2)
                                                    .padding(.top, 12)
                                                }
                                                .allowsHitTesting(false)
                                                .transition(.opacity)
                                            }
                                        }
                                        .onDrop(of: AppCoordinator.internalDropTypes, isTargeted: Binding(
                                            get: { entrance.isContentDropTargeted },
                                            set: { entrance.isContentDropTargeted = $0 }
                                        )) { _ in
                                            entrance.isContentDropTargeted = false
                                            let dragged = coordinator.consumeInternalDropItems()
                                            guard !dragged.isEmpty, !coordinator.showRecentlyDeleted else { return false }
                                            if let boardID = coordinator.selectedPinboardID,
                                               let board = coordinator.pinboards.first(where: { $0.id == boardID }) {
                                                let isCopy = NSEvent.modifierFlags.contains(.option)
                                                coordinator.dropItemsOntoPinboard(dragged, board: board, duplicateIfAlreadyAssigned: isCopy)
                                                return true
                                            }
                                            if coordinator.showPinnedOnly {
                                                coordinator.pinDraggedItems(dragged)
                                                return true
                                            }
                                            return false
                                        }

                                    hairlineHorizontal

                                    Group {
                                        if coordinator.isMultiSelectMode || !coordinator.selectedClipIDs.isEmpty {
                                            MultiSelectActionBar(
                                                selectedCount: coordinator.selectedClipIDs.count,
                                                totalVisibleCount: coordinator.visualDisplayedItems.count,
                                                fontScale: coordinator.userFontScale,
                                                isInTrash: coordinator.showRecentlyDeleted,
                                                isAutoPasteReady: isDirectAutoPasteActive,
                                                canMergeText: coordinator.selectedClipsAllTextCompatible,
                                                pasteSequenceEnabled: coordinator.pasteSequenceEnabled,
                                                pinboards: coordinator.pinboards,
                                                dragItemsProvider: { coordinator.orderedSelectedClips() },
                                                materializedDragURLsProvider: { coordinator.materializedURLsForMultiDrag(clips: coordinator.orderedSelectedClips()) },
                                                onToggleSelectAll: { coordinator.toggleSelectAllDisplayedClips() },
                                                onPinSelected: { coordinator.pinSelectedClips() },
                                                onAssignSelectedPinboard: { boardID in coordinator.assignSelectedClips(to: boardID) },
                                                onCommitSelected: {
                                                    let shouldSinglePaste = coordinator.commitSelectedClips(
                                                        triggerAutoPaste: true,
                                                        restoreTargetFocus: onDismiss
                                                    )
                                                    if shouldSinglePaste {
                                                        onCommitPaste()
                                                    }
                                                },
                                                onMerge: { style, reverseOrder, saveAsNewClip in
                                                    coordinator.mergeSelectedClips(
                                                        style: style,
                                                        reverseOrder: reverseOrder,
                                                        saveAsNewClip: saveAsNewClip,
                                                        triggerAutoPaste: !saveAsNewClip,
                                                        onReadyToAutoPaste: onCommitPaste
                                                    )
                                                },
                                                onEnqueueSelected: {
                                                    coordinator.enqueueSelectedClips()
                                                    onSyncQueuePill()
                                                },
                                                onRestoreSelected: { coordinator.restoreSelectedClips() },
                                                onDeleteSelected: { coordinator.confirmAndDeleteSelectedClips() },
                                                onClearSelection: { coordinator.clearMultiSelection() }
                                            )
                                            .transition(.asymmetric(
                                                insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96)),
                                                removal: .opacity.combined(with: .scale(scale: 0.98))
                                            ))
                                        } else {
                                            minimalFooterBar
                                                .transition(.asymmetric(
                                                    insertion: .opacity.combined(with: .scale(scale: 0.98)),
                                                    removal: .opacity
                                                ))
                                        }
                                    }
                                    .frame(height: 36)
                                    .clipped()
                                    .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.isMultiSelectMode)
                                    .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.selectedClipIDs.isEmpty)
                                }
                            }
                            .overlay(
                                IsolatedAmbientRimOverlay(
                                    feedbackStore: coordinator.feedbackStore,
                                    baseMode: baseAmbientMode,
                                    cornerRadius: 20,
                                    isWindowVisible: coordinator.isMainPanelVisible
                                )
                            )
                            .frame(width: mainColumnWidth, height: mainStageHeight)
                            .opacity(entrance.mainStageVisible ? 1.0 : 0.0)
                            .offset(y: entrance.mainStageVisible || reduceMotion ? 0 : 8)
                            .scaleEffect(entrance.mainStageVisible || reduceMotion ? 1.0 : 0.978)

                            // Isolated Toast observer: toast show/dismiss re-renders ONLY this leaf view, never PasteArcRootView.
                            IsolatedStageToastOverlay(
                                feedbackStore: coordinator.feedbackStore,
                                fontScale: coordinator.userFontScale,
                                showShortcutHints: coordinator.showShortcutHints,
                                hasUndo: coordinator.canUndoAction,
                                onUndo: { coordinator.undoLastAction() }
                            )
                            .zIndex(15)
                        }
                        .frame(width: mainColumnWidth, height: mainStageHeight)

                        if coordinator.isTimelineSlotAllocated || coordinator.showTimeMachine {
                            let slotH = FloatingPanelController.timelineSlotExtraHeight - 10
                            ZStack(alignment: .top) {
                                Color.clear
                                    .frame(width: mainColumnWidth, height: slotH)
                                if coordinator.showTimeMachine {
                                    TimelineScrubberView(
                                        minutesBack: $coordinator.timeMachineMinutesBack,
                                        useSevenDayRange: $coordinator.timelineUseSevenDayRange,
                                        activityDates24h: coordinator.timelineActivityDates,
                                        matchingClipCount: coordinator.displayedItems.count,
                                        isSolid: isSolid,
                                        fontScale: coordinator.userFontScale,
                                        isWindowVisible: coordinator.isMainPanelVisible,
                                        onResetLive: {
                                            coordinator.timeMachineMinutesBack = 0
                                        }
                                    )
                                    .frame(width: mainColumnWidth)
                                    .transition(.asymmetric(
                                        insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .top)),
                                        removal: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .top))
                                    ))
                                }
                            }
                            .frame(width: mainColumnWidth, height: slotH, alignment: .top)
                            .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: coordinator.showTimeMachine)
                        }
                    }
                    .frame(width: mainColumnWidth, height: geo.size.height, alignment: .top)

                    // Right Reserved Paste Sequence Companion Slot (flush top-to-bottom from Search Bar to Stage Bottom, zero layout shift)
                    if coordinator.pasteSequenceEnabled && (coordinator.isSequenceSlotAllocated || coordinator.pasteQueue.isDrawerExpanded) {
                        let sequenceRailHeight = mainStageHeight + 54
                        ZStack(alignment: .leading) {
                            Color.clear
                                .frame(width: 308, height: sequenceRailHeight)
                            if coordinator.pasteQueue.isDrawerExpanded {
                                PasteSequenceDrawerView(
                                    coordinator: coordinator,
                                    isSolid: isSolid,
                                    fontScale: coordinator.userFontScale,
                                    nextShortcutHint: coordinator.shortcutConfig.bindings[.copyNextQueued]?.displayString ?? "⌃⇧V",
                                    onPasteNext: {
                                        onPasteNextSequence()
                                    },
                                    onPasteAll: {
                                        onPasteAllSequence()
                                        onSyncQueuePill()
                                    },
                                    onPasteBundle: { fmt in
                                        onPasteSequenceBundle(fmt)
                                        onSyncQueuePill()
                                    },
                                    onSyncHUD: {
                                        onSyncQueuePill()
                                    },
                                    onClear: {
                                        coordinator.pasteQueue.clear(closeDrawer: false)
                                        onSyncQueuePill()
                                    },
                                    onClose: {
                                        coordinator.pasteQueue.isDrawerExpanded = false
                                    }
                                )
                                .frame(width: 308, height: sequenceRailHeight)
                                .transition(.asymmetric(
                                    insertion: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .leading)),
                                    removal: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .leading))
                                ))
                            }
                        }
                        .frame(width: 308, height: sequenceRailHeight)
                        .offset(x: mainColumnWidth + 10, y: 0)
                        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: coordinator.pasteQueue.isDrawerExpanded)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(EdgeInsets(top: 18, leading: 18, bottom: 20, trailing: 18))

            // Full-Size Image Zoom Lightbox Overlay with Symmetrical Fluid Spatial Bloom
            ZStack {
                if let lightboxItem = coordinator.lightboxImageItem,
                   let fullImg = coordinator.fullImage(for: lightboxItem) ?? coordinator.thumbnail(for: lightboxItem, maxPixelSize: 1600) {
                    imageLightboxOverlay(item: lightboxItem, image: fullImg)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.lightboxImageItem?.id)
            .zIndex(20)
        }
        .background(Color.clear)
        .environment(\.pasteArcIsSolidSurface, isSolid)
        .onAppear {
            coordinator.refreshActiveContext()
            entrance.topDockVisible = true
            entrance.mainStageVisible = true
        }
        // Zero root-level .animation() storms: every transition is scoped strictly to its leaf container.
        // Keyboard shortcuts are handled exclusively by MainStageKeyRouter (Single Source of Truth).
    }

    var hairlineHorizontal: some View {
        Rectangle()
            .fill(ColorTokens.hairlineBorder)
            .frame(height: 0.5)
    }


    @ViewBuilder
    private var mainContentArea: some View {
        if coordinator.showShortcutsSheet {
            ShortcutsCheatSheetOverlay(
                fontScale: coordinator.userFontScale,
                isSolid: isSolid,
                burnCopyEnabled: coordinator.burnCopyEnabled,
                airClipEnabled: coordinator.airClipConfig.isEnabled,
                pasteSequenceEnabled: coordinator.pasteSequenceEnabled,
                revolverEnabled: coordinator.revolverEnabled,
                onClose: { coordinator.showShortcutsSheet = false }
            )
            .transition(.opacity.combined(with: .scale(scale: 0.985)))
        } else if coordinator.showNewSnippetSheet {
            newSnippetEditorView
                .transition(.opacity.combined(with: .scale(scale: 0.985)))
        } else if coordinator.showFeatureGuide {
            OnboardingView(
                coordinator: coordinator,
                state: entrance.onboardingState,
                onOpenRevolver: onOpenRevolver,
                onOpenShakeWheelSettings: { onOpenShakeWheelStudio() },
                onComplete: { coordinator.completeFeatureGuide() }
            )
            .transition(.opacity.combined(with: .scale(scale: 0.985)))
        } else if let templateItem = coordinator.templateItemToFill {
            TemplateFillView(
                item: templateItem,
                placeholders: TemplateEngine.customPlaceholders(in: templateItem.plainTextPreview),
                fontScale: coordinator.userFontScale,
                showScrollbars: coordinator.showScrollbars,
                onCopyFilled: { rendered in
                    coordinator.copyCustomText(rendered, label: "Pasted Filled Template")
                    coordinator.templateItemToFill = nil
                    onCommitPaste()
                },
                onCancel: { coordinator.templateItemToFill = nil }
            )
            .padding(18)
            .transition(.opacity.combined(with: .scale(scale: 0.985)))
        } else if let inspected = coordinator.inspectedItem {
            ContentLensInspectorView(
                item: inspected,
                report: coordinator.inspect(inspected),
                thumbnail: coordinator.thumbnail(for: inspected, maxPixelSize: 640),
                colorDNA: coordinator.extractColorDNA(for: inspected),
                fontScale: coordinator.userFontScale,
                showScrollbars: coordinator.showScrollbars,
                isEditingInline: $coordinator.isEditingInsideInspector,
                isOCRInProgress: coordinator.ocrInProgressIDs.contains(inspected.id),
                onCopyPrimary: {
                    if coordinator.handleSmartSelect(inspected, asPlainText: false) {
                        coordinator.inspectedItem = nil
                        onCommitPaste()
                    }
                },
                onSaveInlineEdit: { newTitle, newText, copyAfter in
                    coordinator.updateClipContent(inspected, newTitle: newTitle, newText: newText)
                    if copyAfter {
                        coordinator.copyCustomText(newText, label: "Saved & Copied")
                        coordinator.inspectedItem = nil
                        onCommitPaste()
                    }
                },
                onQuickLook: {
                    coordinator.previewWithQuickLook(inspected)
                },
                onShare: {
                    coordinator.shareClip(inspected)
                },
                onOpenLightbox: {
                    coordinator.lightboxImageItem = inspected
                },
                onRemoveBackground: {
                    coordinator.removeBackgroundAndCopy(inspected)
                },
                onScanQR: {
                    coordinator.scanQRAndCopy(inspected)
                },
                onCopyQRCode: {
                    coordinator.copyQRCodePNG(for: inspected.plainTextPreview)
                },
                onAddCalendarEvent: { date, title in
                    coordinator.addDetectedDateToCalendar(date: date, title: title, notes: inspected.plainTextPreview)
                },
                isSpeaking: coordinator.speechController.isSpeaking(inspected.id),
                onToggleSpeak: {
                    coordinator.toggleSpeakClip(inspected)
                },
                onFixSpelling: {
                    coordinator.fixSpellingAndCopy(inspected)
                },
                onRunOCR: {
                    coordinator.runOCRNow(for: inspected)
                },
                onGhostType: {
                    coordinator.inspectedItem = nil
                    onDismiss()
                    coordinator.ghostType(inspected)
                },
                onSaveColorClip: { color in
                    coordinator.saveColorToClipboard(color, sourceImage: inspected)
                },
                onSaveAllPaletteClips: {
                    let dna = coordinator.extractColorDNA(for: inspected)
                    coordinator.savePaletteToClipboard(dna, sourceImage: inspected)
                },
                airClipEnabled: coordinator.airClipConfig.isEnabled,
                onPinToAir: {
                    coordinator.inspectedItem = nil
                    onDismiss()
                    coordinator.pinToAir(inspected, at: nil)
                },
                onCopyPlain: {
                    _ = coordinator.copyProtectedAware(inspected, asPlainText: true, triggerAutoPaste: false)
                },
                onApplyTransform: { transform in
                    coordinator.copyTransformed(inspected, using: transform)
                },
                onCopyCustom: { text, label in
                    coordinator.copyCustomText(text, label: label)
                },
                onSaveImageAs: {
                    coordinator.saveImageAs(inspected)
                },
                onEstimateSquish: { quality, crop, format, scale in
                    await coordinator.estimateSquishedSizeAsync(for: inspected, quality: quality, crop: crop, format: format, scaleFactor: scale)
                },
                onCopySquished: { quality, crop, format, scale in
                    coordinator.copySquishedImage(for: inspected, quality: quality, crop: crop, format: format, scaleFactor: scale)
                },
                onClose: { coordinator.inspectedItem = nil }
            )
            .transition(.opacity.combined(with: .scale(scale: 0.985)))
        } else if coordinator.displayedItems.isEmpty {
            emptyStateView
                .transition(.opacity)
        } else {
            Group {
                switch coordinator.viewMode {
                case .splitList:
                    GeometryReader { geo in
                        let listWidth = min(max(geo.size.width * 0.36, 220), 340)
                        HStack(spacing: 0) {
                            verticalGroupedList(compactOverride: nil)
                                .frame(width: listWidth)

                            Rectangle()
                                .fill(ColorTokens.hairlineBorder)
                                .frame(width: 0.5)

                        if let active = coordinator.selectedItem {
                            SpotlightLivePreviewPane(
                                item: active,
                                report: coordinator.inspect(active),
                                thumbnail: coordinator.thumbnail(for: active, maxPixelSize: 640),
                                extractedPalette: coordinator.extractPalette(for: active),
                                fontScale: coordinator.userFontScale,
                                showScrollbars: coordinator.showScrollbars,
                                isEditing: coordinator.editingClipID == active.id,
                                isOCRInProgress: coordinator.ocrInProgressIDs.contains(active.id),
                                isTransformInProgress: coordinator.transformInProgressIDs.contains(active.id),
                                isDirectAutoPasteActive: isDirectAutoPasteActive,
                                isDefaultPlainText: coordinator.defaultPlainTextPaste,
                                showShortcutHints: coordinator.showShortcutHints,
                                isInTrash: coordinator.showRecentlyDeleted,
                                requireTouchIDForSecrets: coordinator.requireTouchIDForSecrets,
                                onRestore: { coordinator.restore(active) },
                                onDelete: { coordinator.confirmAndDelete(active) },
                                onToggleEdit: {
                                    if coordinator.editingClipID == active.id {
                                        coordinator.endQuickEdit()
                                    } else {
                                        coordinator.beginQuickEdit(for: active)
                                    }
                                },
                                onSaveEdit: { newTitle, newText, copyAfter in
                                    coordinator.updateClipContent(active, newTitle: newTitle, newText: newText)
                                    if copyAfter {
                                        coordinator.copyCustomText(newText, label: "Saved & Copied")
                                        onCommitPaste()
                                    }
                                },
                                onFilterBySourceApp: { appName in
                                    coordinator.sourceAppFilter = (coordinator.sourceAppFilter == appName) ? nil : appName
                                },
                                onOpenURL: {
                                    coordinator.openURLIfValid(active)
                                },
                                onCopyCleanedURL: {
                                    coordinator.copyCleanedURL(active)
                                    onCommitPaste()
                                },
                                onSaveImageAs: {
                                    coordinator.saveImageAs(active)
                                },
                                onOpenLightbox: {
                                    coordinator.lightboxImageItem = active
                                },
                                onRunOCR: {
                                    coordinator.runOCRNow(for: active)
                                },
                                onOpenInspector: {
                                    coordinator.inspectedItem = active
                                },
                                onRemoveBackground: {
                                    coordinator.removeBackgroundAndCopy(active)
                                },
                                onScanQR: {
                                    coordinator.scanQRAndCopy(active)
                                },
                                onQuickLook: {
                                    coordinator.previewWithQuickLook(active)
                                },
                                onShare: {
                                    coordinator.shareClip(active)
                                },
                                onCopyFormatted: {
                                    if coordinator.handleSmartSelect(active, asPlainText: false) { onCommitPaste() }
                                },
                                onCopyPlain: {
                                    if coordinator.handleAlternateFormatSelect(active) {
                                        onCommitPaste()
                                    }
                                },
                                onGhostType: {
                                    onDismiss()
                                    coordinator.ghostType(active)
                                },
                                onTogglePin: { coordinator.togglePin(active) },
                                airClipEnabled: coordinator.airClipConfig.isEnabled,
                                pasteSequenceEnabled: coordinator.pasteSequenceEnabled,
                                onPinToAir: {
                                    onDismiss()
                                    coordinator.pinToAir(active, at: nil)
                                },
                                onEnqueue: {
                                    _ = coordinator.enqueueClipsIntoSequence([active])
                                    onSyncQueuePill()
                                },
                                onApplyTransform: { transform in
                                    coordinator.copyTransformed(active, using: transform)
                                    onCommitPaste()
                                },
                                onCopyCustom: { text, label in
                                    coordinator.copyCustomText(text, label: label)
                                },
                                onEstimateSquish: { quality, crop, format, scale in
                                    await coordinator.estimateSquishedSizeAsync(for: active, quality: quality, crop: crop, format: format, scaleFactor: scale)
                                },
                                onCopySquished: { quality, crop, format, scale in
                                    coordinator.copySquishedImage(for: active, quality: quality, crop: crop, format: format, scaleFactor: scale)
                                }
                            )
                            .id(active.id)
                            .transition(.opacity)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        }
                    }

                case .horizontalGrid:
                    GeometryReader { geo in
                        let cardHeight = min(max(geo.size.height - 34, 188), 276)
                        let cardWidth = min(max(geo.size.width * 0.28, 240), 276)
                        let groups = coordinator.groupedDisplayedItems
                        let groupOffsets = Self.groupStartOffsets(for: groups)
                        let highlightNeedle = Self.resolvedHighlightNeedle(from: coordinator.searchText)
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 0) {
                                    Color.clear
                                        .frame(width: 1, height: 1)
                                        .id(StageScrollAnchor.origin)
                                    LazyHStack(alignment: .center, spacing: 12) {
                                        ForEach(Array(groups.enumerated()), id: \.element.title) { groupIdx, group in
                                            let baseOffset = groupOffsets[groupIdx]
                                            if !group.title.isEmpty {
                                                VStack(spacing: 6) {
                                                    Text(group.title.uppercased())
                                                        .font(.system(size: 9.5 * coordinator.userFontScale, weight: .bold, design: .rounded))
                                                        .foregroundStyle(ColorTokens.secondaryText)
                                                        .multilineTextAlignment(.center)
                                                        .padding(.horizontal, 8)
                                                        .padding(.vertical, 4)
                                                        .background(Color.primary.opacity(0.06))
                                                        .clipShape(Capsule())
                                                    Rectangle()
                                                        .fill(ColorTokens.hairlineBorder)
                                                        .frame(width: 1)
                                                        .frame(maxHeight: .infinity)
                                                }
                                                .frame(height: cardHeight - 16)
                                                .padding(.leading, 4)
                                            }
                                            ForEach(Array(group.items.enumerated()), id: \.element.id) { idx, item in
                                                makeCard(
                                                    for: item,
                                                    index: baseOffset + idx,
                                                    presentation: .horizontalGridCard,
                                                    highlightNeedle: highlightNeedle,
                                                    horizontalCardHeight: cardHeight,
                                                    horizontalCardWidth: cardWidth
                                                )
                                                .id(item.id)
                                            }
                                        }
                                        if coordinator.canLoadMore {
                                            Button("Load More…") {
                                                coordinator.loadMoreItems()
                                            }
                                            .nativeGlassCapsuleButton()
                                            .padding(.horizontal, 12)
                                        }
                                    }
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 16)
                                }
                                .background(
                                    HorizontalScrollWheelBridge(
                                        enableMousePan: false,
                                        showScrollbar: coordinator.showScrollbars,
                                        translateVerticalTrackpadToHorizontal: false
                                    )
                                )
                            }
                            .clipped()
                            .onAppear {
                                Task { @MainActor in
                                    await Task.yield()
                                    if coordinator.selectedIndex > 0, let id = coordinator.selectedItem?.id {
                                        proxy.scrollTo(id, anchor: .center)
                                    } else {
                                        proxy.scrollTo(StageScrollAnchor.origin, anchor: .leading)
                                    }
                                }
                            }
                            .onChange(of: coordinator.selectionStore.scrollResetRequest) { _, req in
                                Task { @MainActor in
                                    await Task.yield()
                                    if req.animated && !reduceMotion {
                                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                            proxy.scrollTo(StageScrollAnchor.origin, anchor: .leading)
                                        }
                                    } else {
                                        proxy.scrollTo(StageScrollAnchor.origin, anchor: .leading)
                                    }
                                }
                            }
                            .onChange(of: coordinator.selectionStore.scrollRevealRequest) { _, req in
                                guard let req else { return }
                                let performScroll = {
                                    if req.index == 0 {
                                        proxy.scrollTo(StageScrollAnchor.origin, anchor: .leading)
                                    } else {
                                        proxy.scrollTo(req.clipID, anchor: .center)
                                    }
                                }
                                if req.animated && !reduceMotion {
                                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                        performScroll()
                                    }
                                } else {
                                    performScroll()
                                }
                            }
                        }
                    }

                case .compactList:
                    verticalGroupedList(compactOverride: true)
                }
            }
            .id(coordinator.viewMode)
            .transition(.opacity.combined(with: .scale(scale: 0.985)))
        }
    }

    private static func groupStartOffsets(for groups: [(title: String, items: [ClipItem])]) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(groups.count)
        var running = 0
        for group in groups {
            offsets.append(running)
            running += group.items.count
        }
        return offsets
    }

    private static func resolvedHighlightNeedle(from query: String) -> String {
        guard !query.isEmpty else { return "" }
        let (_, remaining) = SearchTextNormalizer.extractLanguageFilter(from: query)
        return remaining.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func verticalGroupedList(compactOverride: Bool?) -> some View {
        let compact = compactOverride ?? coordinator.isCompactDensity
        let groups = coordinator.groupedDisplayedItems
        let groupOffsets = Self.groupStartOffsets(for: groups)
        let highlightNeedle = Self.resolvedHighlightNeedle(from: coordinator.searchText)
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .id(StageScrollAnchor.origin)
                    LazyVStack(alignment: .leading, spacing: compact ? 2 : 3) {
                        ForEach(Array(groups.enumerated()), id: \.element.title) { groupIdx, group in
                            let baseOffset = groupOffsets[groupIdx]
                            if !group.title.isEmpty {
                                Text(group.title.uppercased())
                                    .font(.system(size: 10.5 * coordinator.userFontScale, weight: .semibold))
                                    .foregroundStyle(ColorTokens.secondaryText)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 8)
                                    .padding(.bottom, 2)
                            }
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { idx, item in
                                makeCard(
                                    for: item,
                                    index: baseOffset + idx,
                                    presentation: .spotlightRow,
                                    highlightNeedle: highlightNeedle,
                                    compactOverride: compact
                                )
                                .id(item.id)
                            }
                        }

                        if coordinator.canLoadMore {
                            Button("Load More Clips…") {
                                coordinator.loadMoreItems()
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 16)
                }
                .background(ScrollViewPanBridge(axis: .vertical, enableMousePan: false, showScrollbar: coordinator.showScrollbars))
            }
            .clipped()
            .onAppear {
                Task { @MainActor in
                    await Task.yield()
                    if coordinator.selectedIndex > 0, let id = coordinator.selectedItem?.id {
                        proxy.scrollTo(id, anchor: .center)
                    } else {
                        proxy.scrollTo(StageScrollAnchor.origin, anchor: .top)
                    }
                }
            }
            .onChange(of: coordinator.selectionStore.scrollResetRequest) { _, req in
                Task { @MainActor in
                    await Task.yield()
                    if req.animated && !reduceMotion {
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            proxy.scrollTo(StageScrollAnchor.origin, anchor: .top)
                        }
                    } else {
                        proxy.scrollTo(StageScrollAnchor.origin, anchor: .top)
                    }
                }
            }
            .onChange(of: coordinator.selectionStore.scrollRevealRequest) { _, req in
                guard let req else { return }
                let performScroll = {
                    if req.index == 0 {
                        proxy.scrollTo(StageScrollAnchor.origin, anchor: .top)
                    } else {
                        proxy.scrollTo(req.clipID, anchor: .center)
                    }
                }
                if req.animated && !reduceMotion {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        performScroll()
                    }
                } else {
                    performScroll()
                }
            }
        }
    }

    private func makeCard(
        for item: ClipItem,
        index: Int,
        presentation: ClipCardPresentation,
        highlightNeedle: String,
        compactOverride: Bool? = nil,
        horizontalCardHeight: CGFloat = 224,
        horizontalCardWidth: CGFloat = 264
    ) -> some View {
        ClipCardView(
            item: item,
            quickIndex: index < 9 ? (index + 1) : nil,
            isSelected: index == coordinator.selectedIndex,
            isMultiSelected: coordinator.selectedClipIDs.contains(item.id),
            showMultiSelectCheckbox: coordinator.isMultiSelectMode,
            isCompactDensity: compactOverride ?? coordinator.isCompactDensity,
            singleClickToCopy: coordinator.singleClickToCopy,
            showShortcutHints: coordinator.showShortcutHints,
            isOCRInProgress: coordinator.ocrInProgressIDs.contains(item.id),
            searchHighlightQuery: highlightNeedle,
            presentation: presentation,
            horizontalCardHeight: horizontalCardHeight,
            horizontalCardWidth: horizontalCardWidth,
            isDissolving: coordinator.dissolvingClipIDs.contains(item.id),
            isReassembling: coordinator.reassemblingClipIDs.contains(item.id),
            snapStartedAt: coordinator.dissolvingClipStartDates[item.id] ?? coordinator.reassemblingClipStartDates[item.id],
            actionShimmerTrigger: coordinator.lastActionShimmerClipID == item.id ? coordinator.lastActionShimmerTrigger : 0,
            fontScale: coordinator.userFontScale,
            selectionNamespace: selectionNamespace,
            thumbnail: coordinator.thumbnail(for: item),
            dragFileURL: coordinator.dragFileURL(for: item),
            detectedColor: (item.kind == .color || (item.kind == .plainText && item.plainTextPreview.count <= 48)) ? coordinator.analyzer.detectColor(in: item.plainTextPreview) : nil,
            pinboards: coordinator.pinboards,
            isInTrash: coordinator.showRecentlyDeleted,
            isAutoPasteReady: isDirectAutoPasteActive,
            isDefaultPlainText: coordinator.defaultPlainTextPaste,
            isWindowVisible: coordinator.isMainPanelVisible,
            airClipEnabled: coordinator.airClipConfig.isEnabled,
            pasteSequenceEnabled: coordinator.pasteSequenceEnabled,
            selectedCount: coordinator.selectedClipIDs.count,
            canMergeSelectedText: coordinator.selectedClipsAllTextCompatible,
            onSelect: {
                if coordinator.airClipConfig.isEnabled,
                   coordinator.airClipConfig.dragHoldKey.matchesTap(flags: NSEvent.modifierFlags) {
                    if coordinator.showRecentlyDeleted {
                        coordinator.notifyTransientFeedback("Restore from Trash before pinning to air")
                        return
                    }
                    onDismiss()
                    coordinator.pinToAir(item, at: NSEvent.mouseLocation)
                    return
                }
                if coordinator.isMultiSelectMode {
                    coordinator.toggleMultiSelect(item)
                    coordinator.selectClip(at: index)
                } else {
                    coordinator.selectClip(at: index)
                }
            },
            onCopy: { useAlternateFormat in
                coordinator.selectClip(at: index)
                let didDispatch = useAlternateFormat
                    ? coordinator.handleAlternateFormatSelect(item)
                    : coordinator.handleSmartSelect(item, asPlainText: false)
                if didDispatch {
                    onCommitPaste()
                }
            },
            onCopyKeepOpen: {
                coordinator.selectClip(at: index)
                coordinator.copyProtectedAware(item, asPlainText: false, applyDefaultPlainText: true, triggerAutoPaste: false)
            },
            onQuickEdit: {
                coordinator.beginQuickEdit(for: item)
            },
            onOpenURL: {
                coordinator.openURLIfValid(item)
            },
            onCopyCleanURL: {
                coordinator.copyCleanedURL(item)
                onCommitPaste()
            },
            onSaveImageAs: {
                coordinator.saveImageAs(item)
            },
            onRunOCR: {
                coordinator.runOCRNow(for: item)
            },
            onApplyTransform: { transform in
                coordinator.copyTransformed(item, using: transform)
                onCommitPaste()
            },
            onCopyCustom: { text, label in
                coordinator.copyCustomText(text, label: label)
                onCommitPaste()
            },
            onCopyCustomKeepOpen: { text, label in
                coordinator.copyCustomText(text, label: label)
            },
            onFilterByApp: { appName in
                coordinator.sourceAppFilter = (coordinator.sourceAppFilter == appName) ? nil : appName
            },
            onGhostType: {
                onDismiss()
                coordinator.ghostType(item)
            },
            onSendToSystemFind: {
                coordinator.sendToSystemFindPasteboard(item)
            },
            onCopyTextStyle: {
                coordinator.copyTextStyleToFontPasteboard(item)
            },
            onToggleMultiSelect: {
                coordinator.toggleMultiSelect(item)
            },
            onCommandToggleMultiSelect: {
                coordinator.toggleMultiSelect(item, includeCurrentFocusIfStarting: true)
                coordinator.selectClip(at: index)
            },
            onShiftSelectRange: {
                coordinator.selectMultiSelectRange(to: index)
            },
            onCommitSelected: {
                let shouldSinglePaste = coordinator.commitSelectedClips(
                    triggerAutoPaste: true,
                    restoreTargetFocus: onDismiss
                )
                if shouldSinglePaste {
                    onCommitPaste()
                }
            },
            onMergeSelected: { style, reverseOrder, saveAsNewClip in
                coordinator.mergeSelectedClips(
                    style: style,
                    reverseOrder: reverseOrder,
                    saveAsNewClip: saveAsNewClip,
                    triggerAutoPaste: !saveAsNewClip,
                    onReadyToAutoPaste: onCommitPaste
                )
            },
            onPinSelected: {
                coordinator.pinSelectedClips()
            },
            onAssignSelectedPinboard: { boardID in
                coordinator.assignSelectedClips(to: boardID)
            },
            onEnqueueSelected: {
                coordinator.enqueueSelectedClips()
                onSyncQueuePill()
            },
            onDeleteSelected: {
                coordinator.confirmAndDeleteSelectedClips()
            },
            onRestoreSelected: {
                coordinator.restoreSelectedClips()
            },
            onClearSelection: {
                coordinator.clearMultiSelection()
            },
            onInspect: {
                coordinator.selectedIndex = index
                coordinator.inspectedItem = item
            },
            onQuickLook: {
                coordinator.selectedIndex = index
                coordinator.previewWithQuickLook(item)
            },
            onShare: {
                coordinator.selectedIndex = index
                coordinator.shareClip(item)
            },
            isSpeaking: coordinator.speechController.isSpeaking(item.id),
            onSpeak: {
                coordinator.toggleSpeakClip(item)
            },
            onTogglePin: { coordinator.togglePin(item) },
            onPinToAir: {
                onDismiss()
                coordinator.pinToAir(item, at: nil)
            },
            tearOffDragEnabled: coordinator.airClipConfig.isEnabled && coordinator.airClipConfig.tearOffDragEnabled,
            onTearOffToAir: { screenPoint in
                guard !coordinator.didHandleInternalDrop, !coordinator.didUseShakeWheelInCurrentDrag else { return }
                coordinator.pinToAir(item, at: screenPoint)
            },
            onEnqueue: {
                _ = coordinator.enqueueClipsIntoSequence([item])
                onSyncQueuePill()
            },
            onAssignPinboard: { boardID in
                coordinator.assign(item, to: boardID)
            },
            onCreateQuickPinboard: {
                coordinator.createQuickPinboardAndAssign(item)
            },
            onMarkAsSecret: { coordinator.markClipAsSecret(item) },
            onDelete: { coordinator.confirmAndDelete(item) },
            onRestore: { coordinator.restore(item) },
            onDragStart: { onBeginDrag(item) },
            dragProvider: { coordinator.makeDragItemProvider(for: item) },
            dragPasteboardItemsProvider: { coordinator.makeDragPasteboardItems(for: item) },
            dragCountProvider: { coordinator.resolvedDragItems(startingFrom: item).count }
        )
    }

}

/// Leaf observer for `TransientFeedbackStore` capture pulses so capture tint ticks never re-evaluate `PasteArcRootView.body`.
private struct IsolatedAmbientRimOverlay: View {
    let feedbackStore: TransientFeedbackStore
    let baseMode: AmbientActivityMode
    let cornerRadius: CGFloat
    let isWindowVisible: Bool

    private var resolvedMode: AmbientActivityMode {
        if let tint = feedbackStore.lastCaptureTint {
            return .capturePulse(red: tint.r, green: tint.g, blue: tint.b)
        }
        return baseMode
    }

    var body: some View {
        AmbientActivityRimOverlay(
            mode: resolvedMode,
            cornerRadius: cornerRadius,
            pulseTrigger: feedbackStore.ambientPulseTrigger,
            isWindowVisible: isWindowVisible
        )
    }
}

/// Leaf observer for `TransientFeedbackStore.toastBanner` so toasts never invalidate the main clipboard stage.
private struct IsolatedStageToastOverlay: View {
    let feedbackStore: TransientFeedbackStore
    let fontScale: CGFloat
    let showShortcutHints: Bool
    let hasUndo: Bool
    let onUndo: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let feedback = feedbackStore.toastBanner {
                FloatingGlassToast(
                    message: feedback,
                    fontScale: fontScale,
                    actionTitle: hasUndo ? "Undo" : nil,
                    actionSymbol: hasUndo ? "arrow.uturn.backward" : nil,
                    actionShortcut: (hasUndo && showShortcutHints) ? "⌘Z" : nil,
                    onAction: hasUndo ? onUndo : nil
                )
                .padding(.bottom, 46)
                .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.94)))
            }
        }
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: feedbackStore.toastBanner)
    }
}
