import Foundation
import Observation
import AppCore
import CoreModels
import PlatformServices

/// Deterministic state machine for internal & external drag sessions, replacing loose boolean
/// race-condition flags (`didHandleInternalDrop`, `recentlyDraggedItems`, `didUseShakeWheelInCurrentDrag`).
@MainActor
@Observable
public final class DragSessionState {
    public enum Phase: Equatable {
        case idle
        case dragging(items: [ClipItem])
        case recentlyEnded(items: [ClipItem], endedAt: TimeInterval)
        case consumedInternally
    }

    public static let recentDropGraceWindowSeconds: TimeInterval = 0.65

    public private(set) var phase: Phase = .idle
    @ObservationIgnored public var didUseShakeWheel: Bool = false
    @ObservationIgnored public var payloadSessionID: UUID?

    public init() {}

    public var activeItems: [ClipItem] {
        get {
            if case .dragging(let items) = phase { return items }
            return []
        }
        set {
            if newValue.isEmpty {
                if case .dragging = phase {
                    phase = .idle
                }
            } else {
                phase = .dragging(items: newValue)
            }
        }
    }

    public var didHandleInternalDrop: Bool {
        if case .consumedInternally = phase { return true }
        return false
    }

    public func begin(items: [ClipItem]) {
        payloadSessionID = nil
        didUseShakeWheel = false
        phase = items.isEmpty ? .idle : .dragging(items: items)
    }

    public func end(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if case .dragging(let items) = phase, !items.isEmpty {
            phase = .recentlyEnded(items: items, endedAt: now)
        }
        DynamicDragPayloadRegistry.shared.markSessionInactive(payloadSessionID)
        payloadSessionID = nil
    }

    public func peekForInternalDrop(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [ClipItem] {
        switch phase {
        case .dragging(let items):
            return items
        case .recentlyEnded(let items, let endedAt):
            return (now - endedAt) < Self.recentDropGraceWindowSeconds ? items : []
        case .idle, .consumedInternally:
            return []
        }
    }

    public func consumeInternalDrop(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [ClipItem] {
        let items = peekForInternalDrop(now: now)
        guard !items.isEmpty else { return [] }
        phase = .consumedInternally
        return items
    }
}

/// Deterministic state machine for Quick Edit presentation, allowing temporary Split List elevation
/// without mutating or suppressing persistence of the user's preferred `ClipboardViewMode`.
@MainActor
@Observable
public final class QuickEditSessionState {
    public enum Phase: Equatable {
        case inactive
        case editing(clipID: UUID, elevatesToSplitList: Bool)
    }

    public private(set) var phase: Phase = .inactive

    public init() {}

    public var editingClipID: UUID? {
        if case .editing(let clipID, _) = phase { return clipID }
        return nil
    }

    public var isElevatingToSplitList: Bool {
        if case .editing(_, let elevates) = phase { return elevates }
        return false
    }

    public func begin(clipID: UUID, currentPreferredViewMode: ClipboardViewMode) {
        phase = .editing(clipID: clipID, elevatesToSplitList: currentPreferredViewMode != .splitList)
    }

    public func clearSplitListElevation() {
        if case .editing(let clipID, true) = phase {
            phase = .editing(clipID: clipID, elevatesToSplitList: false)
        }
    }

    public func end() {
        phase = .inactive
    }
}
