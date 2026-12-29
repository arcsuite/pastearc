import Carbon.HIToolbox
import Foundation
import CoreModels

/// 100% Mac App Store App Sandbox compliant global shortcut manager using Carbon RegisterEventHotKey.
/// Requires ZERO Accessibility or Input Monitoring permissions.
@MainActor
public final class GlobalShortcutManager {
    private static let signature: OSType = 0x50415243 // 'PARC'

    private final class CarbonHotKeyStorage: @unchecked Sendable {
        private let lock = NSLock()
        private var eventHandlerRef: EventHandlerRef?
        private var hotKeyRefs: [ShortcutAction: EventHotKeyRef] = [:]

        func setEventHandler(_ ref: EventHandlerRef?) {
            lock.lock()
            eventHandlerRef = ref
            lock.unlock()
        }

        func setHotKey(_ ref: EventHotKeyRef, for action: ShortcutAction) {
            lock.lock()
            let existing = hotKeyRefs.updateValue(ref, forKey: action)
            lock.unlock()
            if let existing { UnregisterEventHotKey(existing) }
        }

        func removeHotKey(for action: ShortcutAction) {
            lock.lock()
            let existing = hotKeyRefs.removeValue(forKey: action)
            lock.unlock()
            if let existing { UnregisterEventHotKey(existing) }
        }

        func allActions() -> [ShortcutAction] {
            lock.lock()
            let actions = Array(hotKeyRefs.keys)
            lock.unlock()
            return actions
        }

        private struct TeardownPayload: @unchecked Sendable {
            let refs: [EventHotKeyRef]
            let handler: EventHandlerRef?
        }

        deinit {
            lock.lock()
            let payload = TeardownPayload(refs: Array(hotKeyRefs.values), handler: eventHandlerRef)
            hotKeyRefs.removeAll()
            eventHandlerRef = nil
            lock.unlock()
            guard !payload.refs.isEmpty || payload.handler != nil else { return }
            let unregisterAll: @Sendable () -> Void = {
                for ref in payload.refs {
                    UnregisterEventHotKey(ref)
                }
                if let handler = payload.handler {
                    RemoveEventHandler(handler)
                }
            }
            if Thread.isMainThread {
                unregisterAll()
            } else {
                DispatchQueue.main.async(execute: unregisterAll)
            }
        }
    }

    private let carbonStorage = CarbonHotKeyStorage()
    private var actionHandlers: [UInt32: @MainActor () -> Void] = [:]
    private var registeredCombos: [ShortcutAction: KeyCombo] = [:]
    private var isSuspended: Bool = false

    public init() {
        installHandler()
    }

    /// Temporarily unregisters all Carbon hotkeys (e.g. while recording a new shortcut in Settings)
    /// so pressing an existing PasteArc shortcut reaches the recorder instead of being swallowed by Carbon.
    public func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        if suspended {
            for action in carbonStorage.allActions() {
                carbonStorage.removeHotKey(for: action)
            }
        } else {
            for (action, combo) in registeredCombos {
                _ = registerCarbonHotKey(action: action, combo: combo)
            }
        }
    }

    @discardableResult
    private func registerCarbonHotKey(action: ShortcutAction, combo: KeyCombo) -> Bool {
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.carbonSignatureID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let registeredRef = ref else {
            return false
        }
        carbonStorage.setHotKey(registeredRef, for: action)
        return true
    }

    @discardableResult
    public func register(
        action: ShortcutAction,
        combo: KeyCombo,
        handler: @escaping @MainActor () -> Void
    ) -> Bool {
        unregister(action: action)
        guard combo.isValidGlobalHotkey, !combo.isRestrictedOnModernMacOS else {
            return false
        }

        registeredCombos[action] = combo
        actionHandlers[action.carbonSignatureID] = handler

        if isSuspended {
            return true
        }

        guard registerCarbonHotKey(action: action, combo: combo) else {
            registeredCombos.removeValue(forKey: action)
            actionHandlers.removeValue(forKey: action.carbonSignatureID)
            return false
        }
        return true
    }

    public func unregister(action: ShortcutAction) {
        carbonStorage.removeHotKey(for: action)
        registeredCombos.removeValue(forKey: action)
        actionHandlers.removeValue(forKey: action.carbonSignatureID)
    }

    public func unregisterAll() {
        let actions = Set(carbonStorage.allActions()).union(registeredCombos.keys)
        for action in actions {
            unregister(action: action)
        }
    }

    private func installHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        var handlerRef: EventHandlerRef?

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData in
                guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == GlobalShortcutManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }

                let manager = Unmanaged<GlobalShortcutManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                Task { @MainActor in
                    manager.dispatch(id: id)
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPointer,
            &handlerRef
        )
        carbonStorage.setEventHandler(handlerRef)
    }

    private func dispatch(id: UInt32) {
        guard !isSuspended else { return }
        actionHandlers[id]?()
    }
}

/// Detects conflicts against live macOS system hotkeys (`CopySymbolicHotKeys`) and universally reserved app shortcuts
/// without requiring Accessibility or Input Monitoring permissions.
public enum SystemShortcutConflictDetector {
    /// Returns a human-readable conflict label (e.g. "Spotlight Search" or "Quit App"), or `nil` if free.
    public static func conflictDescription(for combo: KeyCombo) -> String? {
        // 1. Check universally reserved Command-only AppKit/macOS shortcuts
        let cmdOnly = combo.modifiers == KeyCombo.cmdFlag
        if cmdOnly {
            switch combo.keyCode {
            case 12: return "Quit App (⌘Q)"
            case 4:  return "Hide App (⌘H)"
            case 48: return "App Switcher (⌘Tab)"
            case 49: return "Spotlight Search (⌘Space)"
            case 43: return "Settings (⌘,)"
            default: break
            }
        }

        // 2. Inspect live macOS Symbolic Hotkeys via Carbon (reads enabled system shortcuts directly)
        var unmanagedArray: Unmanaged<CFArray>?
        let status = CopySymbolicHotKeys(&unmanagedArray)
        guard status == noErr,
              let cfArray = unmanagedArray?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }

        let targetMods = combo.modifiers & (KeyCombo.cmdFlag | KeyCombo.shiftFlag | KeyCombo.optionFlag | KeyCombo.controlFlag)

        for entry in cfArray {
            guard let enabled = entry[kHISymbolicHotKeyEnabled as String] as? Bool, enabled,
                  let hkID = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let rawMods = entry[kHISymbolicHotKeyModifiers as String] as? Int else {
                continue
            }

            let entryMods = UInt32(rawMods) & (KeyCombo.cmdFlag | KeyCombo.shiftFlag | KeyCombo.optionFlag | KeyCombo.controlFlag)
            if UInt32(hkID) == combo.keyCode && entryMods == targetMods {
                return friendlySystemName(for: combo)
            }
        }
        return nil
    }

    private static func friendlySystemName(for combo: KeyCombo) -> String {
        let ctrlSpace = (combo.modifiers == KeyCombo.controlFlag && combo.keyCode == 49)
        let ctrlOptSpace = (combo.modifiers == (KeyCombo.controlFlag | KeyCombo.optionFlag) && combo.keyCode == 49)
        let cmdSpace = (combo.modifiers == KeyCombo.cmdFlag && combo.keyCode == 49)
        let cmdOptSpace = (combo.modifiers == (KeyCombo.cmdFlag | KeyCombo.optionFlag) && combo.keyCode == 49)
        let cmdShift345 = (combo.modifiers == (KeyCombo.cmdFlag | KeyCombo.shiftFlag) && (combo.keyCode == 20 || combo.keyCode == 21 || combo.keyCode == 23))

        if cmdSpace { return "Spotlight Search" }
        if cmdOptSpace { return "Finder Search" }
        if ctrlSpace || ctrlOptSpace { return "Input Source Switch (EN/FA)" }
        if cmdShift345 { return "macOS Screenshot" }
        return "macOS System Shortcut"
    }
}
