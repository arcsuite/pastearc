import AppKit
import Foundation

/// Semantic role for PasteArc-owned AppKit windows.
/// Replaces raw `NSApp.windows` scans so ambient floating widgets (Air Clips, Sequence Pill, HUDs)
/// never block Shake Wheel drops, Drag-to-Air, or Main Stage outside-click dismissal.
public enum PasteArcWindowRole: Sendable, Equatable {
    /// Primary interactive windows that accept internal drops or user input (Main Stage, Settings, Shake Wheel Studio).
    case interactiveStage
    /// Ephemeral interaction overlays (Revolver, Shake Wheel, Inline Text Hook).
    case transientOverlay
    /// Always-on-top ambient floating widgets (Air Clips, Sequence Mini-HUD Pill, FinderCut / BurnCopy HUDs).
    case ambientFloating
}

/// Lightweight `@MainActor` registry tracking PasteArc window roles with weak references.
@MainActor
public final class PasteArcWindowRegistry {
    public static let shared = PasteArcWindowRegistry()

    private struct Entry {
        weak var window: NSWindow?
        var role: PasteArcWindowRole
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    private init() {}

    public func register(_ window: NSWindow, role: PasteArcWindowRole) {
        pruneDeallocated()
        entries[ObjectIdentifier(window)] = Entry(window: window, role: role)
    }

    public func unregister(_ window: NSWindow) {
        entries.removeValue(forKey: ObjectIdentifier(window))
    }

    public func role(for window: NSWindow) -> PasteArcWindowRole? {
        entries[ObjectIdentifier(window)]?.role
    }

    /// Returns `true` ONLY when `point` (AppKit screen coordinates) lands inside a visible,
    /// interactive PasteArc stage window (such as Main Stage, Settings, or Shake Wheel Studio).
    /// Ambient floating widgets (Air Clips — normal or Ghost — and Sequence Pill) NEVER block drops.
    public func isPointInsideInteractiveDropBlocker(_ point: NSPoint) -> Bool {
        pruneDeallocated()
        for entry in entries.values {
            guard entry.role == .interactiveStage,
                  let win = entry.window,
                  win.isVisible,
                  win.alphaValue > 0.01,
                  !win.ignoresMouseEvents,
                  win.frame.contains(point) else {
                continue
            }
            return true
        }
        return false
    }

    /// Returns `true` when `point` lands inside any visible, mouse-interactive PasteArc window
    /// (explicitly skipping Ghost / click-through windows with `ignoresMouseEvents == true`).
    public func isPointInsideInteractiveOwnedWindow(_ point: NSPoint) -> Bool {
        NSApp.windows.contains { win in
            win.isVisible
                && win.alphaValue > 0.01
                && !win.ignoresMouseEvents
                && win.frame.contains(point)
        }
    }

    /// Returns the topmost visible, mouse-interactive PasteArc window containing `point`
    /// (never returning click-through HUDs such as FinderCut or Ghost Air Clips).
    public func interactiveWindow(containing point: NSPoint) -> NSWindow? {
        pruneDeallocated()
        let candidates = entries.values.compactMap { entry -> NSWindow? in
            guard let win = entry.window,
                  win.isVisible,
                  win.alphaValue > 0.01,
                  !win.ignoresMouseEvents,
                  win.contentView != nil,
                  win.frame.contains(point) else {
                return nil
            }
            return win
        }
        return candidates.max(by: { $0.level.rawValue < $1.level.rawValue })
    }

    /// Returns the highest window level among currently visible interactive PasteArc surfaces
    /// (ignoring `.screenSaver`-level full-screen radial canvases), with a floor of `.statusBar`.
    public func highestVisibleInteractiveLevel() -> NSWindow.Level {
        pruneDeallocated()
        var highest = NSWindow.Level.statusBar.rawValue
        for entry in entries.values {
            guard let win = entry.window,
                  win.isVisible,
                  win.alphaValue > 0.01,
                  win.level.rawValue < NSWindow.Level.screenSaver.rawValue else {
                continue
            }
            if win.level.rawValue > highest {
                highest = win.level.rawValue
            }
        }
        return NSWindow.Level(rawValue: highest)
    }

    /// Computes a guaranteed-above-PasteArc window level for auxiliary/system windows
    /// (`QLPreviewPanel`, `NSAlert`, `NSOpenPanel`, `NSSavePanel`, `UpdateWindowController`)
    /// so they never sink behind Main Stage (`.statusBar`), Menu Bar (`.statusBar`), or Revolver (`.popUpMenu`).
    public func elevatedAuxiliaryLevel(
        minimum: NSWindow.Level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
    ) -> NSWindow.Level {
        let dynamicAbove = highestVisibleInteractiveLevel().rawValue + 2
        return NSWindow.Level(rawValue: max(minimum.rawValue, dynamicAbove))
    }

    /// Elevates an auxiliary or system window cleanly above all visible PasteArc floating surfaces,
    /// joins all Spaces / Full-Screen Spaces, registers it, and optionally applies Screen Sharing protection.
    @discardableResult
    public func elevateAuxiliaryWindow(
        _ window: NSWindow,
        role: PasteArcWindowRole = .transientOverlay,
        hideInScreenSharing: Bool? = nil,
        activateApp: Bool = true
    ) -> NSWindow.Level {
        let targetLevel = elevatedAuxiliaryLevel()
        window.level = targetLevel
        window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
        if let hide = hideInScreenSharing {
            window.sharingType = hide ? .none : .readOnly
        }
        register(window, role: role)
        if activateApp {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.orderFrontRegardless()
        return targetLevel
    }

    private func pruneDeallocated() {
        entries = entries.filter { $0.value.window != nil }
    }
}
