import Foundation

/// Three switchable modular presentation layouts for PasteArc's clipboard stage.
public enum ClipboardViewMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case horizontalGrid
    case compactList
    case splitList

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .horizontalGrid: "Horizontal Cards"
        case .compactList: "Compact List"
        case .splitList: "List + Preview"
        }
    }

    public var symbolName: String {
        switch self {
        case .horizontalGrid: "rectangle.split.3x1"
        case .compactList: "list.bullet"
        case .splitList: "sidebar.squares.left"
        }
    }
}
