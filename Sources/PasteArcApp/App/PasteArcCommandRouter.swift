import Foundation

/// Type-safe command enum replacing stringly-typed `NotificationCenter` `userInfo` dictionaries
/// between `AppIntents` / Shortcuts and the live `PasteArcApp` coordinator.
public enum PasteArcIntentCommand: Sendable {
    case openMainStage
    case openRevolver
    case openShakeStudio
    case pauseCapture(seconds: TimeInterval)
    case resumeCapture
    case pinLatestToAir
    case toggleAirGhost
    case closeAllAirClips
    case clearClipboard
    case saveText(text: String, pinToAir: Bool)
}

/// Single `@MainActor` command router for AppIntents and system triggers.
/// Buffers any early commands received before `PasteArcApp` finishes registering its handler.
@MainActor
public final class PasteArcCommandRouter {
    public static let shared = PasteArcCommandRouter()

    private var handler: (@MainActor (PasteArcIntentCommand) -> Void)?
    private var pendingCommands: [PasteArcIntentCommand] = []

    private init() {}

    public func registerHandler(_ handler: @escaping @MainActor (PasteArcIntentCommand) -> Void) {
        self.handler = handler
        guard !pendingCommands.isEmpty else { return }
        let queued = pendingCommands
        pendingCommands.removeAll()
        for command in queued {
            handler(command)
        }
    }

    public func dispatch(_ command: PasteArcIntentCommand) {
        if let handler {
            handler(command)
        } else {
            pendingCommands.append(command)
        }
    }
}
