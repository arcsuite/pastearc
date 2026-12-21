import Foundation

/// Strictly-local, privacy-safe `pastearc://` URL router for Apple Shortcuts ("Open URL"),
/// Spotlight, Terminal, Raycast, Alfred, and macOS automation tools.
public enum PasteArcDeepLink: Equatable, Sendable {
    case openMainStage
    case openRevolver
    case search(query: String)
    case pinLatestToAir
    case toggleAirGhost
    case closeAllAirClips
    case pauseCapture(minutes: Int)
    case resumeCapture
    case clearClipboard
    case revealClip(id: UUID)
    case activateLicense(key: String)

    public static func parse(_ url: URL) -> PasteArcDeepLink? {
        guard let scheme = url.scheme?.lowercased(), scheme == "pastearc" else {
            return nil
        }
        let host = (url.host ?? "").lowercased()
        let pathSegments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []

        switch host {
        case "", "open", "stage":
            return .openMainStage
        case "revolver", "ghost":
            return .openRevolver
        case "search":
            let q = queryItems.first(where: { $0.name == "q" || $0.name == "query" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .search(query: String(q.prefix(200)))
        case "pin-air", "pinair", "air":
            return .pinLatestToAir
        case "air-ghost", "airghost":
            return .toggleAirGhost
        case "air-close", "airclose":
            return .closeAllAirClips
        case "pause":
            let rawMins = queryItems.first(where: { $0.name == "minutes" || $0.name == "m" })?.value
            let parsed = rawMins.flatMap(Int.init) ?? 15
            if parsed <= 0 { return .resumeCapture }
            return .pauseCapture(minutes: min(max(parsed, 1), 480))
        case "resume":
            return .resumeCapture
        case "clear-clipboard", "clear":
            return .clearClipboard
        case "clip":
            let rawID = pathSegments.first
                ?? queryItems.first(where: { $0.name == "id" })?.value
            guard let rawID, let uuid = UUID(uuidString: rawID) else { return nil }
            return .revealClip(id: uuid)
        case "activate":
            let rawKey = (queryItems.first(where: { $0.name == "key" || $0.name == "k" })?.value
                ?? pathSegments.first)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawKey.isEmpty, rawKey.count <= 400 else { return nil }
            return .activateLicense(key: rawKey)
        default:
            return nil
        }
    }
}
