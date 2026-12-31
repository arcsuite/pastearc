import AppKit
import AppCore

/// Centralized modal presentation helper ensuring every `NSAlert`, `NSOpenPanel`, and `NSSavePanel`
/// floats cleanly above PasteArc's `.statusBar` and `.popUpMenu` floating panels across all Spaces and Full-Screen apps.
@MainActor
enum ModalPresentationHelper {
    /// Synced with `AppCoordinator.effectiveHideInScreenSharing` so system alerts and file panels
    /// respect PasteArc's Privacy Shield during screen sharing & recording.
    static var hideInScreenSharing: Bool = false

    /// Minimum floor strictly above `.statusBar` (25); dynamically elevated above Revolver (`.popUpMenu`) when visible.
    static var modalLevel: NSWindow.Level {
        PasteArcWindowRegistry.shared.elevatedAuxiliaryLevel()
    }

    private static func elevate(_ window: NSWindow) {
        window.appearance = NSApp.appearance
        PasteArcWindowRegistry.shared.elevateAuxiliaryWindow(
            window,
            role: .transientOverlay,
            hideInScreenSharing: hideInScreenSharing,
            activateApp: true
        )
    }

    /// Enforces macOS HIG keyboard safety on every alert:
    /// - Destructive buttons (`hasDestructiveAction == true`) never bind Return (`\r`) so reflex Enter cannot erase/reset data.
    /// - Any `"Cancel"` button always responds to Escape (`\u{1b}`).
    static func applySafetyKeyEquivalents(to alert: NSAlert) {
        for button in alert.buttons {
            if button.hasDestructiveAction && button.keyEquivalent == "\r" {
                button.keyEquivalent = ""
            }
            if button.title == "Cancel" && button.keyEquivalent.isEmpty {
                button.keyEquivalent = "\u{1b}"
            }
        }
    }

    static func runAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        applySafetyKeyEquivalents(to: alert)
        alert.layout()
        let alertWindow = alert.window
        elevate(alertWindow)
        // AppKit internally resets `alert.window.level` when `runModal()` starts; re-elevate on the
        // first modal runloop turn so the alert stays strictly above `.statusBar` / `.popUpMenu` panels.
        DispatchQueue.main.async { [weak alertWindow] in
            guard let alertWindow, alertWindow.isVisible else { return }
            elevate(alertWindow)
        }
        defer { PasteArcWindowRegistry.shared.unregister(alertWindow) }
        return alert.runModal()
    }

    static func runSavePanel(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        elevate(panel)
        DispatchQueue.main.async { [weak panel] in
            guard let panel, panel.isVisible else { return }
            elevate(panel)
        }
        defer { PasteArcWindowRegistry.shared.unregister(panel) }
        return panel.runModal()
    }

    static func runOpenPanel(_ panel: NSOpenPanel) -> NSApplication.ModalResponse {
        elevate(panel)
        DispatchQueue.main.async { [weak panel] in
            guard let panel, panel.isVisible else { return }
            elevate(panel)
        }
        defer { PasteArcWindowRegistry.shared.unregister(panel) }
        return panel.runModal()
    }

    static func beginSavePanel(
        _ panel: NSSavePanel,
        completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void
    ) {
        elevate(panel)
        panel.begin { [weak panel] response in
            Task { @MainActor in
                if let panel {
                    PasteArcWindowRegistry.shared.unregister(panel)
                }
                completion(response)
            }
        }
    }
}
