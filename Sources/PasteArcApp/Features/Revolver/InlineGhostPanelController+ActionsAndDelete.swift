import AppKit
import CoreGraphics
import SwiftUI
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices


/// Dedicated SRP extension for `InlineGhostPanelController` inline delete/undo lifecycle,
/// catalog item sync, and Revolver key-command dispatch.
@MainActor
extension InlineGhostPanelController {
    public func armDeleteConfirmation() {
        guard isVisible, !stateMachine.isStamping, session.dissolvingClipID == nil, let active = session.activeItem else { return }
        guard stateMachine.armDelete(clipID: active.id) else { return }
        session.pendingDeleteClipID = active.id
        HapticDetentEngine.scrubTick()
    }

    public func cancelPendingDelete() {
        guard session.pendingDeleteClipID != nil else { return }
        stateMachine.cancelDelete()
        session.pendingDeleteClipID = nil
        HapticDetentEngine.scrubTick()
    }

    public func confirmPendingDelete() {
        guard let targetID = session.pendingDeleteClipID,
              let item = session.items.first(where: { $0.id == targetID }) else { return }
        deleteItemNow(item)
    }

    public func syncItems(_ latest: [ClipItem]) {
        guard isVisible, !stateMachine.isStamping, !stateMachine.isSyncMuted else { return }
        let unfiltered = Array(latest.prefix(12))
        if unfiltered.isEmpty {
            hide(restoreFocus: true)
            return
        }
        allUnfilteredItems = unfiltered
        let updated: [ClipItem]
        if isPinnedFilterActive {
            let pinned = unfiltered.filter(\.isPinned)
            if pinned.isEmpty {
                isPinnedFilterActive = false
                updated = unfiltered
            } else {
                updated = pinned
            }
        } else {
            updated = unfiltered
        }
        let previousActiveID = session.activeItem?.id
        session.items = updated
        if let previousActiveID, let newIdx = updated.firstIndex(where: { $0.id == previousActiveID }) {
            session.activeIndex = newIdx
        } else {
            session.activeIndex = min(max(session.activeIndex, 0), updated.count - 1)
        }
        resizePanelForCurrentItemCountIfNeeded()
    }

    public func deleteItemNow(_ item: ClipItem) {
        guard isVisible, !stateMachine.isStamping,
              let idx = session.items.firstIndex(where: { $0.id == item.id }) else { return }
        stateMachine.cancelDelete()
        session.pendingDeleteClipID = nil
        HapticDetentEngine.deleteSnap()
        RevolverSoundEngine.shared.playSnapDissolve()

        if item.sensitivity != .sensitiveSecret {
            session.deletedUndoStack.append((item: item, index: idx))
            if session.deletedUndoStack.count > 12 {
                session.deletedUndoStack.removeFirst()
            }
        }
        let previousActive = session.activeIndex
        session.items.removeAll { $0.id == item.id }
        allUnfilteredItems.removeAll { $0.id == item.id }
        session.dissolvingClipID = nil
        session.dissolveStartedAt = nil

        stateMachine.beginMutationSyncGuard()
        deleteItemHandler?(item)
        stateMachine.endMutationSyncGuard()

        if session.items.isEmpty {
            if isVisible {
                hide(restoreFocus: true)
            }
        } else {
            let adjustedActive = (idx < previousActive) ? max(0, previousActive - 1) : previousActive
            session.activeIndex = min(adjustedActive, session.items.count - 1)
            session.scrollFraction = 0
            resizePanelForCurrentItemCountIfNeeded()
        }
    }

    public func undoLastRevolverDelete() {
        guard isVisible, !stateMachine.isStamping,
              let entry = session.deletedUndoStack.popLast() else { return }
        stateMachine.cancelDelete()
        session.pendingDeleteClipID = nil
        let insertIdx = min(entry.index, session.items.count)
        if !allUnfilteredItems.contains(where: { $0.id == entry.item.id }) {
            allUnfilteredItems.insert(entry.item, at: min(entry.index, allUnfilteredItems.count))
        }
        if !session.items.contains(where: { $0.id == entry.item.id }) {
            session.items.insert(entry.item, at: insertIdx)
        }
        session.activeIndex = session.items.firstIndex(where: { $0.id == entry.item.id }) ?? insertIdx
        session.scrollFraction = 0
        session.reassembleStartedAt = Date()
        session.reassemblingClipID = entry.item.id
        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()

        stateMachine.beginMutationSyncGuard()
        undoDeleteItemHandler?(entry.item)
        stateMachine.endMutationSyncGuard()
        resizePanelForCurrentItemCountIfNeeded()

        let restoredID = entry.item.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, self.session.reassemblingClipID == restoredID else { return }
            self.session.reassemblingClipID = nil
            self.session.reassembleStartedAt = nil
        }
    }

    var isContextMenuVisible: Bool {
        NSApp.windows.contains { win in
            win !== panel
                && win.isVisible
                && win.level.rawValue >= NSWindow.Level.popUpMenu.rawValue
        }
    }

    func executeRevolverCommand(_ command: RevolverKeyCommand) {
        guard isVisible, !stateMachine.isStamping, !isContextMenuVisible else { return }
        switch command {
        case .stepUp:
            stateMachine.cancelDelete()
            _ = session.step(by: -1)
        case .stepDown:
            stateMachine.cancelDelete()
            _ = session.step(by: 1)
        case .commit(let asPlainText):
            if session.pendingDeleteClipID != nil {
                confirmPendingDelete()
            } else {
                commitHandler?(asPlainText)
            }
        case .escape:
            if session.pendingDeleteClipID != nil {
                cancelPendingDelete()
            } else {
                hide(restoreFocus: true)
            }
        case .cycleForward:
            stateMachine.cancelDelete()
            session.cycleForward()
        case .openFullStage:
            let openFull = openFullStageHandler
            hide(restoreFocus: false)
            openFull?()
        case .pinToAir:
            guard let active = session.activeItem else { return }
            let pinHandler = pinToAirHandler
            let dropPoint = panel.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) }
            hide(restoreFocus: false)
            pinHandler?(active, dropPoint)
        case .togglePin:
            guard let active = session.activeItem, active.sensitivity != .sensitiveSecret else { return }
            HapticDetentEngine.scrubTick()
            if let idx = session.items.firstIndex(where: { $0.id == active.id }) {
                session.items[idx].isPinned.toggle()
            }
            if let idx = allUnfilteredItems.firstIndex(where: { $0.id == active.id }) {
                allUnfilteredItems[idx].isPinned.toggle()
            }
            if isPinnedFilterActive {
                let remainingPinned = allUnfilteredItems.filter(\.isPinned)
                if remainingPinned.isEmpty {
                    isPinnedFilterActive = false
                    session.items = allUnfilteredItems
                } else {
                    session.items = remainingPinned
                }
                session.activeIndex = min(max(session.activeIndex, 0), max(0, session.items.count - 1))
                resizePanelForCurrentItemCountIfNeeded()
            }
            stateMachine.beginMutationSyncGuard()
            togglePinHandler?(active)
            stateMachine.endMutationSyncGuard()
        case .togglePinnedFilter:
            let pinned = allUnfilteredItems.filter(\.isPinned)
            if !isPinnedFilterActive {
                guard !pinned.isEmpty else {
                    HapticDetentEngine.boundaryStop()
                    return
                }
                isPinnedFilterActive = true
                session.items = pinned
            } else {
                isPinnedFilterActive = false
                session.items = allUnfilteredItems
            }
            session.activeIndex = 0
            session.scrollFraction = 0
            HapticDetentEngine.scrubTick()
            resizePanelForCurrentItemCountIfNeeded()
        case .armDelete:
            armDeleteConfirmation()
        case .undoDelete:
            undoLastRevolverDelete()
        case .toggleQuickMorph:
            break
        case .quickJumpAndCommit(let targetIdx):
            if targetIdx < session.items.count {
                stateMachine.cancelDelete()
                session.jump(to: targetIdx)
                commitHandler?(false)
            }
        }
    }

}
