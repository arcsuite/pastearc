import SwiftUI
import CoreModels
import DesignSystem

/// Active drag source inside the Spatial Shake Wheel Studio (120Hz pure-geometry direct manipulation).
enum StudioDragSource: Equatable {
    case dock(RadialMorphAction)
    case wheelSlice(index: Int, action: RadialMorphAction)
    case subSlice(parentIndex: Int, subIndex: Int, action: RadialMorphAction)

    var action: RadialMorphAction {
        switch self {
        case .dock(let a), .wheelSlice(_, let a), .subSlice(_, _, let a):
            return a
        }
    }
}

/// Isolated 120Hz drag-cursor state so moving a dragged chip never triggers a full re-render of the wheel or dock.
@MainActor
@Observable
final class ShakeStudioDragCursorState {
    var location: CGPoint = .zero
    var isDraggingOutToDelete: Bool = false
}

/// Isolated spatial drag-session & magnetic insertion slot state.
/// Observed ONLY by the wheel, dock chips, and floating drag overlay — NEVER by the root backdrop or top header capsules.
@MainActor
@Observable
final class ShakeStudioDragState {
    var source: StudioDragSource? = nil
    var hoverInsertSlot: Int? = nil
    var hoverSubInsertSlot: Int? = nil
}

/// Isolated Thanos Snap burst state observed ONLY by the particle overlay leaf.
@MainActor
@Observable
final class ShakeStudioSnapBurstState {
    var trigger: Int = 0
    var location: CGPoint = .zero
    var tint: Color = ColorTokens.accent
}

/// Isolated high-frequency hover & 120Hz display-linked dwell state.
/// Observed ONLY by the wheel/hub/dwell overlays — NEVER by the backdrop, top capsules, or bottom Action Dock.
@MainActor
@Observable
final class ShakeStudioHoverState {
    // Edit Mode Hover
    var editHoveredIndex: Int? = nil
    var editHoveredSubIndex: Int? = nil

    // Live Test Mode Hover & Display-Linked Dwell (TimelineView(.animation) -> true 120Hz, 0 SwiftUI ticks/sec)
    var testHoveredIndex: Int? = nil
    var testHoveredSubIndex: Int? = nil
    var testIsHoveringCenterUndo: Bool = false

    var dwellStartTime: Date? = nil
    var dwellDuration: TimeInterval = 0.78
    var centerUndoStartTime: Date? = nil
    var centerUndoDuration: TimeInterval = 0.56

    func clearDwell() {
        dwellStartTime = nil
        centerUndoStartTime = nil
    }
}

/// O(1) polar-coordinate hit-test result for the Hero Shake Wheel (eliminates 6-12 stacked 640x640 Bezier hit-tests).
enum StudioWheelHitTarget: Equatable {
    case none
    case centerHub
    case level1(Int)
    case level2(parentIndex: Int, subIndex: Int)
}

/// Observable state container for the Spatial Shake Wheel Studio.
@MainActor
@Observable
final class ShakeWheelStudioState {
    var selectedCategory: RadialWheelCategory
    var isTestMode: Bool = false
    var wheelMorphRotation: Double = 0
    var wheelMorphScale: CGFloat = 1.0
    var isAppeared: Bool = false

    // Level-2 Sub-menu Lock (Edit Mode)
    var selectedParentIndex: Int? = nil

    // Isolated sub-stores so high-frequency interactions never invalidate the full-screen root view
    let drag = ShakeStudioDragState()
    let cursor = ShakeStudioDragCursorState()
    let hover = ShakeStudioHoverState()
    let snap = ShakeStudioSnapBurstState()
    var recentlyPlacedAction: RadialMorphAction? = nil

    // Live Test Mode Discrete Confirmation State (1:1 parity with real RadialMorphPanelController)
    var testConfirmedIndex: Int? = nil
    var testSubmenuParentIndex: Int? = nil
    var testConfirmedSubIndex: Int? = nil
    var testAppliedAction: RadialMorphAction? = nil
    var testDidUndoInHub: Bool = false
    @ObservationIgnored var testDwellTask: Task<Void, Never>? = nil

    init(initialCategory: RadialWheelCategory) {
        self.selectedCategory = initialCategory
    }
}

/// Harmonized pure geometric helpers for the Hero Spatial Shake Wheel (exact proportional parity with real RadialMorphWheelView).
enum ShakeWheelStudioGeometry {
    static let editableCategories: [RadialWheelCategory] = RadialWheelCategory.allCases
    static let wheelCanvasSize: CGFloat = 640
    static let innerRadius: CGFloat = 77
    static let outerRadius: CGFloat = 202
    static let subInnerRadius: CGFloat = 224
    static let subOuterRadius: CGFloat = 308
    static let subSliceSpanDeg: Double = 35.0
    static let sliceGapDeg: Double = 4.0
    static let subSliceGapDeg: Double = 2.6

    /// Computes magnetic angular gap-opening offset (in degrees) when dragging an action from the Dock over a Level-1 slot.
    static func magneticAngularOffset(
        forSliceIndex idx: Int,
        totalCount: Int,
        dragSource: StudioDragSource?,
        hoverInsertSlot: Int?
    ) -> Double {
        guard case .dock = dragSource, let slot = hoverInsertSlot, totalCount >= 2 else { return 0 }
        if idx == slot { return 6.5 }
        if idx == slot - 1 || (slot == 0 && idx == totalCount - 1) { return -6.5 }
        return 0
    }

    /// Computes magnetic angular gap-opening offset (in degrees) when dragging an action from the Dock over a Level-2 sub-menu slot.
    static func magneticSubAngularOffset(
        forSubIndex subIdx: Int,
        dragSource: StudioDragSource?,
        hoverSubInsertSlot: Int?
    ) -> Double {
        guard case .dock = dragSource, let slot = hoverSubInsertSlot else { return 0 }
        if subIdx >= slot { return 6.0 }
        return -6.0
    }
}
