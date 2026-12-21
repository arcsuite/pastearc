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
        case .layout: "Switch between Liquid Glass and Solid surfaces, default views, and window density."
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
}
