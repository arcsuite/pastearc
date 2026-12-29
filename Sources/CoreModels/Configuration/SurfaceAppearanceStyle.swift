import Foundation

/// Surface appearance mode configurable in Settings.
/// Both modes adapt to the active `ColorThemeMode` (System, Light, or Dark).
public enum SurfaceAppearanceStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case liquidGlass
    case solid

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .liquidGlass: "Liquid Glass"
        case .solid: "Solid"
        }
    }

    public var symbolName: String {
        switch self {
        case .liquidGlass: "sparkles.rectangle.stack"
        case .solid: "rectangle.fill"
        }
    }
}

/// Application-wide color theme override configurable in Settings → Appearance.
/// Maps directly to `NSApp.appearance` (`nil`, `.aqua`, `.darkAqua`) for 0% CPU overhead.
public enum ColorThemeMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    public var symbolName: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }
}
