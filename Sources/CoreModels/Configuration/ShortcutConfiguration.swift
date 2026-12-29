import Foundation

/// Global actions that users can bind to custom macOS-safe hotkeys.
public enum ShortcutAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case togglePanel
    case inlineGhostPaste
    case pinLatestToAir
    case toggleAirGhostMode
    case copyLatestPlainText
    case copyNextQueued
    case toggleSequenceRecord
    case skipSequenceStep
    case toggleCapturePause
    case burnCopy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .togglePanel: "Open / Hide PasteArc"
        case .inlineGhostPaste: "Revolver (Cursor Quick Paste)"
        case .pinLatestToAir: "Pin Latest Clip to Air"
        case .toggleAirGhostMode: "Toggle Air Clips Ghost Mode"
        case .copyLatestPlainText: "Copy Latest as Plain Text"
        case .copyNextQueued: "Paste Next in Paste Sequence"
        case .toggleSequenceRecord: "Record Paste Sequence (Auto-Add ⌘C)"
        case .skipSequenceStep: "Skip Next Step in Paste Sequence"
        case .toggleCapturePause: "Pause / Resume Capture"
        case .burnCopy: "Burn Copy (One-Time Paste)"
        }
    }

    public var carbonSignatureID: UInt32 {
        switch self {
        case .togglePanel: 1
        case .copyLatestPlainText: 2
        case .copyNextQueued: 3
        case .toggleCapturePause: 4
        case .inlineGhostPaste: 5
        case .toggleSequenceRecord: 6
        case .skipSequenceStep: 7
        case .pinLatestToAir: 8
        case .toggleAirGhostMode: 9
        case .burnCopy: 10
        }
    }
}

/// Platform-independent key combination using macOS virtual key codes and Carbon modifier bits.
public struct KeyCombo: Equatable, Hashable, Codable, Sendable {
    public static let cmdFlag: UInt32 = 1 << 8       // cmdKey
    public static let shiftFlag: UInt32 = 1 << 9     // shiftKey
    public static let optionFlag: UInt32 = 1 << 11   // optionKey
    public static let controlFlag: UInt32 = 1 << 12  // controlKey

    public let keyCode: UInt32
    public let modifiers: UInt32
    public let keyLabel: String

    public init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel.uppercased()
    }

    /// macOS 15+ Sequoia/Tahoe blocks Option+Shift-only hotkeys in RegisterEventHotKey (-9868).
    public var isRestrictedOnModernMacOS: Bool {
        let hasOption = (modifiers & Self.optionFlag) != 0
        let hasShift = (modifiers & Self.shiftFlag) != 0
        let hasCmdOrCtrl = (modifiers & (Self.cmdFlag | Self.controlFlag)) != 0
        return hasOption && hasShift && !hasCmdOrCtrl
    }

    public var isFunctionKey: Bool {
        // Carbon virtual key codes for F1–F19
        switch keyCode {
        case 122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
             103, 111, 105, 107, 113, 106, 64, 79, 80:
            return true
        default:
            return false
        }
    }

    public var hasRequiredModifier: Bool {
        (modifiers & (Self.cmdFlag | Self.controlFlag | Self.optionFlag)) != 0
    }

    /// Valid global hotkey: either has a primary modifier (⌘, ⌃, ⌥) or is a dedicated Function key (F1–F19).
    public var isValidGlobalHotkey: Bool {
        hasRequiredModifier || isFunctionKey
    }

    public var displayString: String {
        var glyphs = ""
        if (modifiers & Self.controlFlag) != 0 { glyphs += "⌃" }
        if (modifiers & Self.optionFlag) != 0 { glyphs += "⌥" }
        if (modifiers & Self.shiftFlag) != 0 { glyphs += "⇧" }
        if (modifiers & Self.cmdFlag) != 0 { glyphs += "⌘" }
        return glyphs + keyLabel
    }

    /// Ergonomic, conflict-free defaults.
    public static func defaultCombo(for action: ShortcutAction) -> KeyCombo {
        switch action {
        case .togglePanel:
            // ⇧⌘V (kVK_ANSI_V = 9)
            KeyCombo(keyCode: 9, modifiers: cmdFlag | shiftFlag, keyLabel: "V")
        case .inlineGhostPaste:
            // ⌃⌥V (kVK_ANSI_V = 9) — conflict-free with Finder Move (⌥⌘V) and Paste & Match Style (⌥⇧⌘V)
            KeyCombo(keyCode: 9, modifiers: controlFlag | optionFlag, keyLabel: "V")
        case .pinLatestToAir:
            // ⌥⌘A (kVK_ANSI_A = 0) — tear off latest clipboard clip into Air
            KeyCombo(keyCode: 0, modifiers: optionFlag | cmdFlag, keyLabel: "A")
        case .toggleAirGhostMode:
            // ⌃⌥⌘G (kVK_ANSI_G = 5) — instant global Ghost Click-Through toggle
            KeyCombo(keyCode: 5, modifiers: controlFlag | optionFlag | cmdFlag, keyLabel: "G")
        case .copyLatestPlainText:
            // ⌃⌥⌘V
            KeyCombo(keyCode: 9, modifiers: controlFlag | optionFlag | cmdFlag, keyLabel: "V")
        case .copyNextQueued:
            // ⌃⇧⌘V
            KeyCombo(keyCode: 9, modifiers: controlFlag | shiftFlag | cmdFlag, keyLabel: "V")
        case .toggleSequenceRecord:
            // ⌃⌥⌘R (kVK_ANSI_R = 15)
            KeyCombo(keyCode: 15, modifiers: controlFlag | optionFlag | cmdFlag, keyLabel: "R")
        case .skipSequenceStep:
            // ⌃⌥⌘S (kVK_ANSI_S = 1)
            KeyCombo(keyCode: 1, modifiers: controlFlag | optionFlag | cmdFlag, keyLabel: "S")
        case .toggleCapturePause:
            // ⌃⌥⌘P (kVK_ANSI_P = 35)
            KeyCombo(keyCode: 35, modifiers: controlFlag | optionFlag | cmdFlag, keyLabel: "P")
        case .burnCopy:
            // ⌃⌥⌘C (kVK_ANSI_C = 8) — One-time zero-trace copy & paste
            KeyCombo(keyCode: 8, modifiers: controlFlag | optionFlag | cmdFlag, keyLabel: "C")
        }
    }
}

/// Persisted user shortcut map with conflict detection.
public struct ShortcutConfiguration: Equatable, Codable, Sendable {
    public var bindings: [ShortcutAction: KeyCombo]

    public init(bindings: [ShortcutAction: KeyCombo]? = nil) {
        if let bindings {
            self.bindings = bindings
        } else {
            var defaults: [ShortcutAction: KeyCombo] = [:]
            for action in ShortcutAction.allCases {
                defaults[action] = KeyCombo.defaultCombo(for: action)
            }
            self.bindings = defaults
        }
    }

    public func conflictingAction(for combo: KeyCombo, excluding action: ShortcutAction) -> ShortcutAction? {
        bindings.first { $0.key != action && $0.value == combo }?.key
    }
}
