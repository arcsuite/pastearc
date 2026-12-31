import AppKit
import AppCore

/// Centralized modal presentation helper ensuring every `NSAlert`, `NSOpenPanel`, and `NSSavePanel`
/// floats cleanly above PasteArc's `.statusBar` and `.popUpMenu` floating panels across all Spaces and Full-Screen apps.
@MainActor
enum ModalPresentationHelper {
    /// Minimum floor strictly above `.statusBar` (25); dynamically elevated above Revolver (`.popUpMenu`) when visible.
    static var modalLevel: NSWindow.Level {
        PasteArcWindowRegistry.shared.elevatedAuxiliaryLevel()
    }

    private static func elevate(_ window: NSWindow) {
        PasteArcWindowRegistry.shared.elevateAuxiliaryWindow(
            window,
            role: .transientOverlay,
            activateApp: true
        )
    }

    static func runAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.layout()
        elevate(alert.window)
        return alert.runModal()
    }

    static func runSavePanel(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        elevate(panel)
        return panel.runModal()
    }

    static func runOpenPanel(_ panel: NSOpenPanel) -> NSApplication.ModalResponse {
        elevate(panel)
        return panel.runModal()
    }

    static func beginSavePanel(
        _ panel: NSSavePanel,
        completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void
    ) {
        elevate(panel)
        panel.begin { response in
            Task { @MainActor in
                completion(response)
            }
        }
    }
}
