import Foundation
import Observation

/// Canonical floating/modal surfaces owned by PasteArc.
/// Only one primary surface may own focus or active presentation at any given moment.
public enum ActiveSurface: Equatable, Hashable, Sendable {
    case none
    case mainStage
    case revolver
    case shakeWheel
    case shakeWheelStudio
    case settings
    case menuBar
}

/// Deterministic presentation state machine governing surface mutual exclusion across PasteArc.
/// Ensures opening one surface cleanly dismisses conflicting surfaces without focus races or
/// uninvited Main Stage popups.
@MainActor
@Observable
public final class SurfaceArbitrator {
    public static let shared = SurfaceArbitrator()

    public private(set) var activeSurface: ActiveSurface = .none {
        didSet {
            if activeSurface != oldValue {
                onActiveSurfaceChanged?(activeSurface)
            }
        }
    }

    /// Optional observer invoked whenever `activeSurface` transitions (e.g., to auto-dismiss the Inline Text-Box Hook).
    @ObservationIgnored public var onActiveSurfaceChanged: ((ActiveSurface) -> Void)?

    private var dismissers: [ActiveSurface: @MainActor () -> Void] = [:]

    public init() {}

    /// Registers a surface's non-focus-stealing dismissal handler so conflicting surfaces
    /// can be dismissed cleanly before a new surface takes ownership.
    public func registerDismisser(
        for surface: ActiveSurface,
        handler: @escaping @MainActor () -> Void
    ) {
        guard surface != .none else { return }
        dismissers[surface] = handler
    }

    /// Declares intent to present `next`. Cleanly dismisses any conflicting active surface
    /// before assigning `activeSurface = next`.
    public func willPresent(_ next: ActiveSurface) {
        guard next != .none else {
            dismissAll()
            return
        }
        let conflicting = conflictingSurfaces(whenPresenting: next)
        for surface in conflicting {
            if activeSurface == surface {
                activeSurface = .none
            }
            dismissers[surface]?()
        }
        activeSurface = next
    }

    /// Reports that `surface` has finished dismissing. Clears `activeSurface` if it was the owner.
    public func didDismiss(_ surface: ActiveSurface) {
        if activeSurface == surface {
            activeSurface = .none
        }
    }

    /// Dismisses whichever surface is currently active (single authoritative Escape/reset hook).
    public func dismissActiveSurface() {
        let current = activeSurface
        guard current != .none else { return }
        activeSurface = .none
        dismissers[current]?()
    }

    /// Dismisses all registered surfaces (e.g. before display disconnect, sleep, or app quit).
    public func dismissAll() {
        activeSurface = .none
        for (_, dismiss) in dismissers {
            dismiss()
        }
    }

    /// Pure transition table defining which surfaces must yield when `next` is presented.
    public nonisolated func conflictingSurfaces(whenPresenting next: ActiveSurface) -> [ActiveSurface] {
        switch next {
        case .none:
            return [.mainStage, .revolver, .shakeWheel, .shakeWheelStudio, .settings, .menuBar]
        case .mainStage:
            return [.revolver, .shakeWheel, .shakeWheelStudio, .menuBar]
        case .revolver:
            return [.mainStage, .shakeWheel, .shakeWheelStudio, .menuBar]
        case .shakeWheel:
            return [.revolver, .menuBar]
        case .shakeWheelStudio:
            return [.mainStage, .revolver, .shakeWheel, .settings, .menuBar]
        case .settings:
            return [.mainStage, .revolver, .shakeWheel, .shakeWheelStudio, .menuBar]
        case .menuBar:
            return [.mainStage, .revolver, .shakeWheel, .shakeWheelStudio]
        }
    }
}
