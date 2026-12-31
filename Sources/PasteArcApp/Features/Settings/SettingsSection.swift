import SwiftUI

/// Logical sidebar groups to keep Settings scannable with minimal cognitive load.
public enum SettingsSectionGroup: String, CaseIterable, Identifiable, Sendable {
    case essentials = "Essentials"
    case workflow = "Workflow"
    case protection = "Protection & Data"
    case system = "System"

    public var id: String { rawValue }

    public var sections: [SettingsSection] {
        switch self {
        case .essentials: [.general, .layout]
        case .workflow: [.revolver, .shakeWheel, .airClips, .finderCut, .shortcuts]
        case .protection: [.privacy, .storage, .backup]
        case .system: [.accessibility]
        }
    }
}

/// Canonical Settings sections — case names preserved for full compatibility across PasteArc.
public enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general = "General"
    case layout = "Appearance & Layout"
    case revolver = "Revolver"
    case shakeWheel = "Shake Wheel"
    case airClips = "Pin to Air"
    case finderCut = "Finder Cut"
    case shortcuts = "Shortcuts"
    case privacy = "Privacy Shield"
    case storage = "Storage & Resources"
    case backup = "Encrypted Backup"
    case accessibility = "Accessibility"

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .general: "General"
        case .layout: "Appearance"
        case .revolver: "Revolver"
        case .shakeWheel: "Shake Wheel"
        case .airClips: "Pin to Air"
        case .finderCut: "Finder Cut"
        case .shortcuts: "Shortcuts"
        case .privacy: "Privacy"
        case .storage: "Storage"
        case .backup: "Backup"
        case .accessibility: "Accessibility"
        }
    }

    public var subtitle: String {
        switch self {
        case .general: "Direct paste, Paste Sequence, startup visibility, smart rules, and sensory feedback."
        case .layout: "Switch between Liquid Glass and Solid surfaces, theme mode, scrollbars, and window density."
        case .revolver: "Configure the 3D quick-paste cylinder and Sticky Text-Box Hook."
        case .shakeWheel: "Configure the Shake-to-Morph radial wheel and launch the spatial Studio."
        case .airClips: "Float borderless clips on screen with scroll opacity and Ghost click-through."
        case .finderCut: "Windows-style ⌘X cut and ⌘V move for files natively inside Finder."
        case .shortcuts: "Customize global hotkeys and review in-app keyboard navigation."
        case .privacy: "Protect secrets, screen sharing visibility, biometrics, and ignored apps."
        case .storage: "Inspect local disk usage, history retention, and deduplication maintenance."
        case .backup: "Export or restore your offline AES-256-GCM encrypted clipboard archive."
        case .accessibility: "Typography scaling, bilingual script rendering, and offline diagnostics."
        }
    }

    public var symbolName: String {
        switch self {
        case .general: "gearshape.fill"
        case .layout: "sparkles.rectangle.stack.fill"
        case .revolver: "dial.medium.fill"
        case .shakeWheel: "circle.hexagongrid.fill"
        case .airClips: "macwindow.on.rectangle"
        case .finderCut: "scissors"
        case .shortcuts: "command"
        case .privacy: "lock.shield.fill"
        case .storage: "internaldrive.fill"
        case .backup: "key.fill"
        case .accessibility: "accessibility"
        }
    }

    public var badgeColor: Color {
        switch self {
        case .general: Color(nsColor: .systemGray)
        case .layout: Color(nsColor: .systemBlue)
        case .revolver: Color(nsColor: .systemCyan)
        case .shakeWheel: Color(nsColor: .systemPurple)
        case .airClips: Color(nsColor: .systemMint)
        case .finderCut: Color(nsColor: .systemOrange)
        case .shortcuts: Color(nsColor: .systemIndigo)
        case .privacy: Color(nsColor: .systemGreen)
        case .storage: Color(nsColor: .systemOrange)
        case .backup: Color(nsColor: .systemTeal)
        case .accessibility: Color(nsColor: .systemBlue)
        }
    }

    /// Rich keyword index enabling instant Settings sidebar search across all 11 sections.
    public var searchKeywords: [String] {
        switch self {
        case .general:
            return ["auto-paste", "paste", "plain text", "single click", "login", "startup", "dock", "menu bar", "sequence", "form-fill", "sound", "volume", "haptics", "pause", "ocr", "screenshots", "rules", "smart", "pinboards", "open source", "github", "homebrew", "gpl", "update", "guide"]
        case .layout:
            return ["liquid glass", "solid", "theme", "appearance", "density", "compact", "split", "horizontal", "grid", "pin window", "scrollbars", "frame", "window position"]
        case .revolver:
            return ["cylinder", "quick paste", "cursor", "hook", "button", "notch", "text box", "caret", "icons", "mute"]
        case .shakeWheel:
            return ["radial", "morph", "gesture", "drag", "wheel", "studio", "sensitivity", "option"]
        case .airClips:
            return ["floating", "tear-off", "ghost", "click-through", "opacity", "pin to air", "sticky", "toss", "flick", "double click"]
        case .finderCut:
            return ["finder", "cut", "move", "cmd+x", "files", "windows", "capsule", "hud", "escape", "mini-pill"]
        case .shortcuts:
            return ["hotkey", "keybinding", "keyboard", "command", "shortcut", "shortcut hints", "keycap", "cheat sheet"]
        case .privacy:
            return ["secret", "password", "vault", "touch id", "biometric", "screen sharing", "spotlight", "burn copy", "one-time", "self-destruct", "safe mode", "adobe", "excel", "universal clipboard", "handoff", "ignore", "excluded apps", "ram", "expiry", "policy"]
        case .storage:
            return ["disk", "quota", "retention", "sqlite", "trash", "maintenance", "folder", "move", "prune", "missing files", "erase", "reset", "uninstall"]
        case .backup:
            return ["export", "import", "restore", "aes", "encrypted", "passphrase", "keychain", "archive"]
        case .accessibility:
            return ["font", "scale", "text size", "bilingual", "persian", "rtl", "voiceover", "reduce motion", "contrast", "diagnostics", "logs"]
        }
    }

    public func matches(query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        if rawValue.lowercased().contains(needle) || shortTitle.lowercased().contains(needle) || subtitle.lowercased().contains(needle) {
            return true
        }
        return searchKeywords.contains { $0.contains(needle) }
    }
}
