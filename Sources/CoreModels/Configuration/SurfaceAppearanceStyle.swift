import Foundation

/// Surface appearance mode configurable in Settings.
/// Both modes automatically adapt to macOS System Light & Dark Mode.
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
