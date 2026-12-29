import AppKit
import CoreModels
import PasteDispatch
import PlatformServices

/// Dedicated AppKit keyDown router for PasteArc's main floating stage.
/// Handles search focus, view switching, quick-copy (`⌘1–9`), Paste Sequence navigation,
/// arrow selection, Return/Shift-Return/Option-Return, and layered Escape dismissal.
@MainActor
enum MainStageKeyRouter {
    static func handleKeyDown(
        _ event: NSEvent,
        coordinator: AppCoordinator,
        panelController: FloatingPanelController,
        onOpenRevolver: (() -> Void)? = nil,
        onOpenSettings: @escaping @MainActor (SettingsSection) -> Void,
        onSyncQueuePill: @escaping @MainActor () -> Void,
        onTriggerAutoPaste: @escaping @MainActor (Bool) -> Void
    ) -> Bool {
        // B1: Respect active macOS IME composition (Persian/CJK/Emoji) so marked text is never hijacked
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.hasMarkedText() {
            return false
        }

        guard coordinator.editingClipID == nil,
              coordinator.templateItemToFill == nil,
              !coordinator.showNewSnippetSheet,
              !coordinator.pasteQueue.isEditingInlineText,
              !coordinator.isEditingInsideInspector else {
            if event.keyCode == 53 {
                if coordinator.isEditingInsideInspector {
                    coordinator.isEditingInsideInspector = false
                    return true
                }
                coordinator.editingClipID = nil
                coordinator.templateItemToFill = nil
                coordinator.showNewSnippetSheet = false
                coordinator.pasteQueue.isEditingInlineText = false
                return true
            }
            return false
        }
        // Preserve 100% native macOS text editing & arrow navigation inside Sequence custom delimiter field
        if coordinator.pasteQueue.isDrawerExpanded,
           coordinator.pasteQueue.delimiter == .custom,
           NSApp.keyWindow?.firstResponder is NSTextView,
           event.keyCode != 53 {
            return false
        }

        if coordinator.lightboxImageItem != nil {
            if event.keyCode == 53 || event.keyCode == 49 {
                coordinator.lightboxImageItem = nil
                return true
            }
            return true
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Modal isolation for Keyboard Shortcuts Cheat Sheet (⌘/ or Esc dismisses cleanly)
        if coordinator.showShortcutsSheet {
            if event.keyCode == 53 || (flags.contains(.command) && event.keyCode == 44) {
                coordinator.showShortcutsSheet = false
                return true
            }
            return true
        }

        // B3: Full modal isolation + arrow/Return/Esc navigation while Feature Guide is open
        if coordinator.showFeatureGuide {
            switch event.keyCode {
            case 53: // Esc -> complete & dismiss guide
                coordinator.completeFeatureGuide()
                return true
            case 123: // Left Arrow -> previous guide step
                if coordinator.featureGuideStep > 0 {
                    coordinator.featureGuideStep -= 1
                    HapticDetentEngine.scrubTick()
                }
                return true
            case 124: // Right Arrow -> next guide step
                if coordinator.featureGuideStep < OnboardingView.totalSteps - 1 {
                    coordinator.featureGuideStep += 1
                    HapticDetentEngine.scrubTick()
                }
                return true
            case 36, 76: // Return / Enter -> advance or finish guide
                if coordinator.featureGuideStep < OnboardingView.totalSteps - 1 {
                    coordinator.featureGuideStep += 1
                    HapticDetentEngine.scrubTick()
                } else {
                    coordinator.completeFeatureGuide()
                }
                return true
            default:
                break
            }
            if flags.contains(.command) {
                switch event.keyCode {
                case 43: // Cmd + , (Settings)
                    onOpenSettings(.general)
                    return true
                case 3, 40: // Cmd + F / Cmd + K -> close guide first, then focus search
                    coordinator.completeFeatureGuide()
                    coordinator.triggerSearchFocus()
                    return true
                default:
                    return true
                }
            }
            return true
        }

        let isInspectorOpen = (coordinator.inspectedItem != nil)
        let isSearchFieldFocused = (NSApp.keyWindow?.firstResponder is NSTextView)
        let isEditingSearchText = isSearchFieldFocused && !coordinator.searchText.isEmpty

        // Command-modified shortcuts (Single Authoritative Router — zero duplicate SwiftUI onKeyPress)
        if flags.contains(.command) {
            switch event.keyCode {
            case 3, 40: // Cmd + F or Cmd + K (Focus Search — dismiss Content Lens first if open)
                if isInspectorOpen {
                    coordinator.inspectedItem = nil
                    coordinator.isEditingInsideInspector = false
                }
                coordinator.triggerSearchFocus()
                return true

            case 42: // Cmd + \ (Toggle Split Preview vs. previous non-split view)
                guard !isInspectorOpen else { return true }
                coordinator.viewMode = (coordinator.viewMode == .splitList) ? coordinator.lastNonSplitViewMode : .splitList
                return true
            case 35: // Cmd + P (Pin / Unpin) or Shift + Cmd + P (Pin to Air)
                if flags.contains(.shift) {
                    guard coordinator.airClipConfig.isEnabled else {
                        coordinator.notifyTransientFeedback("Pin to Air is disabled in Settings")
                        return true
                    }
                    guard let item = (coordinator.inspectedItem ?? coordinator.selectedItem) else { return isInspectorOpen }
                    if coordinator.showRecentlyDeleted {
                        coordinator.notifyTransientFeedback("Restore from Trash before pinning to air")
                        return true
                    }
                    coordinator.inspectedItem = nil
                    coordinator.isEditingInsideInspector = false
                    panelController.hide(restoreFocus: true)
                    coordinator.pinToAir(item, at: nil)
                    return true
                }
                guard !isInspectorOpen else { return true }
                if coordinator.showRecentlyDeleted {
                    coordinator.notifyTransientFeedback("Restore from Trash before pinning")
                    return true
                }
                if coordinator.selectedClipIDs.count > 1 {
                    coordinator.pinSelectedClips()
                    return true
                }
                guard let item = coordinator.selectedItem else { return false }
                coordinator.togglePin(item)
                return true
            case 14: // Cmd + E (Quick Edit: toggles inline edit inside Content Lens, or Quick Edit on stage)
                if let inspected = coordinator.inspectedItem {
                    if coordinator.showRecentlyDeleted {
                        coordinator.notifyTransientFeedback("Restore from Trash before editing")
                        return true
                    }
                    if inspected.sensitivity != .sensitiveSecret && inspected.kind != .image && inspected.kind != .file {
                        coordinator.isEditingInsideInspector.toggle()
                        return true
                    }
                    return true
                }
                guard let item = coordinator.selectedItem else { return false }
                if coordinator.showRecentlyDeleted {
                    coordinator.notifyTransientFeedback("Restore from Trash before editing")
                    return true
                }
                if item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file {
                    if coordinator.editingClipID == item.id {
                        coordinator.endQuickEdit()
                    } else {
                        coordinator.beginQuickEdit(for: item)
                    }
                    return true
                }
            case 44: // Cmd + / (Toggle Keyboard Shortcuts Cheat Sheet)
                coordinator.showShortcutsSheet.toggle()
                return true
            case 51: // Cmd + Delete (Delete selected clip(s); confirms permanent delete in Trash)
                guard !isInspectorOpen, !isEditingSearchText else { return isInspectorOpen }
                if !coordinator.selectedClipIDs.isEmpty {
                    coordinator.confirmAndDeleteSelectedClips()
                    return true
                }
                if let item = coordinator.selectedItem {
                    coordinator.confirmAndDelete(item)
                    return true
                }
            case 1 where flags.contains(.shift): // Cmd + Shift + S (Toggle Paste Sequence Studio)
                guard coordinator.pasteSequenceEnabled else { return true }
                coordinator.pasteQueue.isDrawerExpanded.toggle()
                return true
            case 45: // Cmd + N (New Manual Snippet)
                guard !isInspectorOpen else { return true }
                coordinator.showNewSnippetSheet = true
                return true
            case 8: // Cmd + C (Copy selected clip(s) without closing unless text is selected in an NSTextView)
                let hasSelectedText = (NSApp.keyWindow?.firstResponder as? NSTextView).map { $0.selectedRange().length > 0 } ?? false
                if !hasSelectedText, !isInspectorOpen, !coordinator.showRecentlyDeleted, coordinator.selectedClipIDs.count > 1 {
                    coordinator.commitSelectedClips(triggerAutoPaste: false)
                    return true
                }
                if !hasSelectedText, let item = (coordinator.inspectedItem ?? coordinator.selectedItem) {
                    if flags.contains(.shift) {
                        let altPlain = coordinator.secondaryFormatAsPlainText(for: item)
                        coordinator.copyProtectedAware(item, asPlainText: altPlain, applyDefaultPlainText: false, triggerAutoPaste: false)
                    } else {
                        coordinator.copyProtectedAware(item, asPlainText: false, applyDefaultPlainText: true, triggerAutoPaste: false)
                    }
                    return true
                }
            case 9 where flags.contains(.option): // Only match if Revolver is explicitly bound to ⌥⌘V
                if coordinator.revolverEnabled,
                   let combo = coordinator.shortcutConfig.bindings[.inlineGhostPaste],
                   combo.keyCode == 9,
                   combo.modifiers == (KeyCombo.optionFlag | KeyCombo.cmdFlag),
                   let onOpenRevolver {
                    onOpenRevolver()
                    return true
                }
            case 17: // Cmd + T (Toggle Timeline)
                guard !isInspectorOpen else { return true }
                coordinator.showTimeMachine.toggle()
                return true
            case 37: // Cmd + L (Pin / Keep Window Open)
                coordinator.isWindowPinned.toggle()
                coordinator.notifyTransientFeedback(coordinator.isWindowPinned ? "Window Pinned Open" : "Auto-Hide Restored")
                return true
            case 0: // Cmd + A (Select All visible clips; pass through inside Content Lens or when editing search text)
                guard !isInspectorOpen else { return false }
                if !isEditingSearchText && !coordinator.visualDisplayedItems.isEmpty {
                    coordinator.selectAllDisplayed()
                    return true
                }
            case 31: // Cmd + O (Open selected URL in browser)
                if let item = (coordinator.inspectedItem ?? coordinator.selectedItem), item.kind == .url {
                    coordinator.openURLIfValid(item)
                    return true
                }
            case 33: // Cmd + [ (Previous Collection Tab)
                guard !isInspectorOpen else { return true }
                coordinator.cycleCollectionTab(forward: false)
                return true
            case 30: // Cmd + ] (Next Collection Tab)
                guard !isInspectorOpen else { return true }
                coordinator.cycleCollectionTab(forward: true)
                return true
            case 6: // Cmd + Z (Undo Delete / Pinboard Delete — pass through to NSTextView when editing search text)
                if !isInspectorOpen, !isEditingSearchText, coordinator.canUndoAction {
                    coordinator.undoLastAction()
                    return true
                }
            case 34: // Cmd + I (Content Lens Inspector; blocked in Trash)
                if coordinator.inspectedItem != nil {
                    coordinator.inspectedItem = nil
                    coordinator.isEditingInsideInspector = false
                    return true
                }
                if coordinator.showRecentlyDeleted {
                    coordinator.notifyTransientFeedback("Restore from Trash before inspecting")
                    return true
                }
                if let item = coordinator.selectedItem {
                    coordinator.inspectedItem = item
                    return true
                }
            case 43: // Cmd + , (Settings)
                onOpenSettings(.general)
                return true
            case 18, 19, 20, 21, 23, 22, 26, 28, 25: // Cmd + 1..9 (Clipboard quick-paste; Option+Cmd+1..9 jumps to Sequence step)
                guard !isInspectorOpen else { return true }
                let map: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8]
                if let idx = map[event.keyCode] {
                    if flags.contains(.option), coordinator.pasteSequenceEnabled, coordinator.pasteQueue.isDrawerExpanded, idx < coordinator.pasteQueue.count {
                        coordinator.pasteQueue.jumpToStep(at: idx)
                        coordinator.dispatchNextQueuedItem()
                        panelController.hide(restoreFocus: true)
                        onSyncQueuePill()
                        return true
                    }
                    if coordinator.showRecentlyDeleted {
                        if idx < coordinator.visualDisplayedItems.count {
                            coordinator.selectClip(at: idx)
                            coordinator.notifyTransientFeedback("In Trash — press Return to restore")
                        }
                        return true
                    }
                    let asPlain = flags.contains(.shift)
                    if coordinator.quickCopyAtIndex(idx, asPlainText: asPlain) {
                        onTriggerAutoPaste(true)
                    }
                    return true
                }
            default:
                break
            }
        }

        let actionFlags = flags.intersection([.command, .shift, .option, .control])

        // Control + 1..9: 1-Key Collection Switching (⌃1 All, ⌃2 Pinned, ⌃3–⌃9 Pinboards)
        if actionFlags == .control, !isInspectorOpen {
            let map: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8]
            if let idx = map[event.keyCode] {
                if idx == 0 {
                    coordinator.selectCollection(pinnedOnly: false, recentlyDeleted: false, pinboardID: nil)
                    return true
                } else if idx == 1 {
                    coordinator.selectCollection(pinnedOnly: true, recentlyDeleted: false, pinboardID: nil)
                    return true
                } else {
                    let boardIndex = idx - 2
                    if boardIndex < coordinator.pinboards.count {
                        let board = coordinator.pinboards[boardIndex]
                        coordinator.selectCollection(pinnedOnly: false, recentlyDeleted: false, pinboardID: board.id)
                        return true
                    }
                }
            }
        }

        switch event.keyCode {
        case 126: // Up Arrow (in Horizontal Cards: return focus to search bar when outside it; in vertical views: move up)
            guard !isInspectorOpen else { return false }
            if coordinator.viewMode == .horizontalGrid {
                if !isSearchFieldFocused, actionFlags.isEmpty {
                    coordinator.triggerSearchFocus()
                    return true
                }
                return !isSearchFieldFocused
            }
            if actionFlags == .shift {
                coordinator.extendSelection(by: -1)
                return true
            }
            guard actionFlags.isEmpty else { return false }
            coordinator.moveSelection(by: -1)
            return true
        case 125: // Down Arrow (in Horizontal Cards: exit search field to browse cards with Left/Right; in vertical views: move down)
            guard !isInspectorOpen else { return false }
            if coordinator.viewMode == .horizontalGrid {
                if isSearchFieldFocused, actionFlags.isEmpty, !coordinator.visualDisplayedItems.isEmpty {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    return true
                }
                return !isSearchFieldFocused
            }
            if actionFlags == .shift {
                coordinator.extendSelection(by: 1)
                return true
            }
            guard actionFlags.isEmpty else { return false }
            coordinator.moveSelection(by: 1)
            return true
        case 123: // Left Arrow: Option+Left scrubs Timeline or cycles prev Pinboard; Shift+Left extends range in Horizontal; plain Left moves prev
            guard !isInspectorOpen else { return false }
            if actionFlags == .option, !isEditingSearchText {
                if coordinator.showTimeMachine {
                    let maxSpan: Double = coordinator.timelineUseSevenDayRange ? 10_080 : 1_440
                    let step: Double = coordinator.timelineUseSevenDayRange ? 60 : 15
                    coordinator.timeMachineMinutesBack = min(maxSpan, coordinator.timeMachineMinutesBack + step)
                    HapticDetentEngine.scrubTick()
                } else {
                    coordinator.cycleCollectionTab(forward: false)
                }
                return true
            }
            guard !isEditingSearchText else {
                return false
            }
            if coordinator.viewMode == .horizontalGrid {
                if actionFlags == .shift {
                    coordinator.extendSelection(by: -1)
                    return true
                }
                guard actionFlags.isEmpty else { return false }
                coordinator.moveSelection(by: -1)
                return true
            }
            guard actionFlags.isEmpty else { return false }
            coordinator.cycleCollectionTab(forward: false)
            return true
        case 124: // Right Arrow: Option+Right scrubs Timeline or cycles next Pinboard; Shift+Right extends range in Horizontal; plain Right moves next
            guard !isInspectorOpen else { return false }
            if actionFlags == .option, !isEditingSearchText {
                if coordinator.showTimeMachine {
                    let step: Double = coordinator.timelineUseSevenDayRange ? 60 : 15
                    coordinator.timeMachineMinutesBack = max(0, coordinator.timeMachineMinutesBack - step)
                    HapticDetentEngine.scrubTick()
                } else {
                    coordinator.cycleCollectionTab(forward: true)
                }
                return true
            }
            guard !isEditingSearchText else {
                return false
            }
            if coordinator.viewMode == .horizontalGrid {
                if actionFlags == .shift {
                    coordinator.extendSelection(by: 1)
                    return true
                }
                guard actionFlags.isEmpty else { return false }
                coordinator.moveSelection(by: 1)
                return true
            }
            guard actionFlags.isEmpty else { return false }
            coordinator.cycleCollectionTab(forward: true)
            return true
        case 116: // Page Up
            guard !isInspectorOpen, !isEditingSearchText, actionFlags.isEmpty else { return false }
            coordinator.moveSelection(by: -5)
            return true
        case 121: // Page Down
            guard !isInspectorOpen, !isEditingSearchText, actionFlags.isEmpty else { return false }
            coordinator.moveSelection(by: 5)
            return true
        case 115: // Home
            guard !isInspectorOpen, !isEditingSearchText, actionFlags.isEmpty else { return false }
            coordinator.moveSelection(by: -max(coordinator.visualDisplayedItems.count, 1))
            return true
        case 119: // End
            guard !isInspectorOpen, !isEditingSearchText, actionFlags.isEmpty else { return false }
            coordinator.moveSelection(by: max(coordinator.visualDisplayedItems.count, 1))
            return true
        case 36, 76: // Return / Keypad Enter
            // B3: When Content Lens is open, act directly on inspectedItem and dismiss on commit
            if let inspected = coordinator.inspectedItem {
                if flags.contains(.control), inspected.sensitivity != .sensitiveSecret, inspected.kind != .image, inspected.kind != .file {
                    coordinator.inspectedItem = nil
                    coordinator.isEditingInsideInspector = false
                    panelController.hide(restoreFocus: true, animated: false)
                    coordinator.ghostType(inspected)
                    return true
                }
                let alternateFormat = flags.contains(.shift)
                let keepOpen = flags.contains(.option)
                let didDispatch = alternateFormat
                    ? coordinator.handleAlternateFormatSelect(inspected)
                    : coordinator.handleSmartSelect(inspected, asPlainText: false)
                if didDispatch, !keepOpen {
                    coordinator.inspectedItem = nil
                    coordinator.isEditingInsideInspector = false
                    onTriggerAutoPaste(true)
                }
                return true
            }
            // B4: When multiple clips are selected, Return dispatches the batch cleanly by content type
            if coordinator.selectedClipIDs.count > 1 {
                if coordinator.showRecentlyDeleted {
                    coordinator.restoreSelectedClips()
                    return true
                }
                let shouldSinglePaste = coordinator.commitSelectedClips(
                    triggerAutoPaste: true,
                    restoreTargetFocus: { panelController.hide(restoreFocus: true, animated: false) }
                )
                if shouldSinglePaste {
                    onTriggerAutoPaste(true)
                }
                return true
            }
            guard let item = coordinator.selectedItem else { return false }
            if coordinator.showRecentlyDeleted {
                coordinator.restore(item)
                return true
            }
            if flags.contains(.control), item.sensitivity != .sensitiveSecret, item.kind != .image, item.kind != .file {
                panelController.hide(restoreFocus: true, animated: false)
                coordinator.ghostType(item)
                return true
            }
            let alternateFormat = flags.contains(.shift)
            let keepOpen = flags.contains(.option)
            let didDispatch = alternateFormat
                ? coordinator.handleAlternateFormatSelect(item)
                : coordinator.handleSmartSelect(item, asPlainText: false)
            if didDispatch, !keepOpen {
                onTriggerAutoPaste(true)
            }
            return true
        case 49: // Space -> Native macOS Quick Look (when not typing in search)
            guard coordinator.searchText.isEmpty,
                  !(NSApp.keyWindow?.firstResponder is NSTextView),
                  let item = (coordinator.inspectedItem ?? coordinator.selectedItem) else {
                return false
            }
            coordinator.previewWithQuickLook(item)
            return true
        case 53: // Layered Escape
            if NativeQuickLookController.shared.isVisible {
                NativeQuickLookController.shared.close()
            } else if coordinator.showShortcutsSheet {
                coordinator.showShortcutsSheet = false
            } else if coordinator.showFeatureGuide {
                coordinator.completeFeatureGuide()
            } else if coordinator.inspectedItem != nil {
                coordinator.inspectedItem = nil
                coordinator.isEditingInsideInspector = false
            } else if coordinator.isMultiSelectMode || !coordinator.selectedClipIDs.isEmpty {
                coordinator.clearMultiSelection()
            } else if !coordinator.searchText.isEmpty || coordinator.sourceAppFilter != nil || coordinator.selectedSmartPinboard != nil {
                coordinator.updateFilter { state in
                    state.searchText = ""
                    state.sourceAppFilter = nil
                    state.selectedSmartPinboard = nil
                }
            } else if coordinator.showTimeMachine {
                coordinator.showTimeMachine = false
                coordinator.timeMachineMinutesBack = 0
            } else {
                panelController.hide(restoreFocus: true)
            }
            return true
        default:
            return false
        }
    }
}
