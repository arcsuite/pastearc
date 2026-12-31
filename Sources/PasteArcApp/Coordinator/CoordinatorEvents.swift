import AppKit
import Foundation
import CoreModels

/// Typed, domain-grouped event callbacks owned by `AppCoordinator` under a single
/// `@ObservationIgnored` storage property.
///
/// Consolidates the coordinator's 28 cross-subsystem event hooks into 4 cohesive namespaces
/// (`catalog`, `stage`, `airClips`, `tools`) so wiring changes never trigger SwiftUI
/// `@Observable` invalidations across views.
@MainActor
public struct CoordinatorEvents {
    public struct Catalog {
        public var onMutated: (() -> Void)?
        public var onInitialLoaded: (() -> Void)?
        public var onCaptureStatusChanged: (() -> Void)?
        public init() {}
    }

    public struct Stage {
        public var onScreenSharingChanged: ((Bool) -> Void)?
        public var onAutoPasteRequested: (() -> Void)?
        public var onResetWindowPosition: (() -> Void)?
        public var onFocusSearchRequested: (() -> Void)?
        public var onLayoutContextChanged: (() -> Void)?
        public var onSequenceStateChanged: (() -> Void)?
        public var onMenuBarVisibilityChanged: ((Bool) -> Void)?
        public var onDisplayEnvironmentChanged: (() -> Void)?
        public var onDockTransition: ((@escaping () -> Void) -> Void)?
        public var onIdleMemoryTrim: (() -> Void)?
        public init() {}
    }

    public struct AirClips {
        public var onConfigChanged: ((AirClipConfiguration) -> Void)?
        public var onPinRequested: ((ClipItem, String?, Data?, NSPoint?) -> Void)?
        public var onToggleAllGhostRequested: (() -> Void)?
        public var onCloseAllRequested: (() -> Void)?
        public var onDismissForClipID: ((UUID) -> Void)?
        public init() {}
    }

    public struct Tools {
        public var onFinderCutConfigChanged: (() -> Void)?
        public var onCancelFinderCutRequested: (() -> Void)?
        public var onPreviewFinderCutHUDRequested: (() -> Void)?
        public var onBurnCopyConfigChanged: (() -> Void)?
        public var onTriggerBurnCopyRequested: (() -> Void)?
        public var onBurnCopyNowRequested: (() -> Void)?
        public var onInlineHookConfigChanged: (() -> Void)?
        public var onRevolverEnabledChanged: ((Bool) -> Void)?
        public var onPasteSequenceEnabledChanged: ((Bool) -> Void)?
        public var onRadialWheelConfigChanged: (() -> Void)?
        public init() {}
    }

    public var catalog = Catalog()
    public var stage = Stage()
    public var airClips = AirClips()
    public var tools = Tools()

    public init() {}
}
