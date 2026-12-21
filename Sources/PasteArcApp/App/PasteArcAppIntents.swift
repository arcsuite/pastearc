import AppIntents
import Foundation
import CoreModels
import StorageEngine


/// Lightweight MainActor bridge connecting `AppIntents` with the live `AppCoordinator` (or offline SQLite fallback).
@MainActor
enum PasteArcIntentBridge {
    static weak var coordinator: AppCoordinator?

    static func fetchLatestNonSensitiveClip() async -> ClipItem? {
        if let live = coordinator?.recentUnfilteredItems.first(where: { $0.sensitivity != .sensitiveSecret }) {
            return live
        }
        return await loadFromLocalStore(query: ClipQuery(limit: 20))
            .first(where: { $0.sensitivity != .sensitiveSecret })
    }

    static func searchNonSensitiveClips(query: String) async -> [ClipItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if let coordinator {
            let liveMatches = await coordinator.searchAllActiveClips(query: trimmed, limit: 20)
            return Array(liveMatches.filter { $0.sensitivity != .sensitiveSecret }.prefix(10))
        }
        let fetched = await loadFromLocalStore(query: ClipQuery(searchText: trimmed, limit: 20))
        return Array(fetched.filter { $0.sensitivity != .sensitiveSecret }.prefix(10))
    }

    static func fetchPinnedNonSensitiveClips() async -> [ClipItem] {
        if let coordinator {
            return await coordinator.fetchPinnedNonSensitiveForSystem(limit: 20)
        }
        let fetched = await loadFromLocalStore(query: ClipQuery(pinnedOnly: true, limit: 20))
        return fetched.filter { $0.sensitivity != .sensitiveSecret }
    }

    /// Resolves full UTF-8 text from the live or local blob store (capped at 100 KB for Shortcuts safety).
    static func resolveClipTexts(_ clips: [ClipItem]) -> [String] {
        if let coordinator {
            return clips.map { coordinator.resolveNonSensitiveTextForSystem($0, maxBytes: 102_400) }
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let blobsDir = appSupport
            .appendingPathComponent("PasteArc", isDirectory: true)
            .appendingPathComponent("blobs", isDirectory: true)
        let blobStore = try? ContentAddressedBlobStore(rootDirectory: blobsDir)
        return clips.map { clip in
            guard clip.sensitivity != .sensitiveSecret else { return "" }
            if let ref = clip.blobReference, clip.kind != .image && clip.kind != .file,
               let url = blobStore?.safeBlobURL(for: ref),
               let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               data.count <= 102_400,
               let full = String(data: data, encoding: .utf8),
               !full.isEmpty {
                return full
            }
            return clip.plainTextPreview
        }
    }

    static func resolveClipText(_ clip: ClipItem) -> String {
        resolveClipTexts([clip]).first ?? ""
    }

    private static func loadFromLocalStore(query: ClipQuery) async -> [ClipItem] {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dbURL = appSupport
            .appendingPathComponent("PasteArc", isDirectory: true)
            .appendingPathComponent("pastearc.sqlite", isDirectory: false)
        guard FileManager.default.fileExists(atPath: dbURL.path),
              let store = try? SQLiteFTS5ClipStore(databaseURL: dbURL),
              let results = try? await store.fetch(matching: query) else {
            return []
        }
        return results
    }
}

// MARK: - UI & Capture Control Intents

struct OpenPasteArcIntent: AppIntent {
    static let title: LocalizedStringResource = "Open PasteArc"
    static let description = IntentDescription("Opens PasteArc's floating clipboard stage.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        PasteArcCommandRouter.shared.dispatch(.openMainStage)
        return .result()
    }
}

struct OpenRevolverIntent: AppIntent {
    static let title: LocalizedStringResource = "Open PasteArc Revolver"
    static let description = IntentDescription("Opens PasteArc's floating Revolver HUD at the cursor.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        PasteArcCommandRouter.shared.dispatch(.openRevolver)
        return .result()
    }
}

struct OpenShakeWheelStudioIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Shake Wheel Studio"
    static let description = IntentDescription("Opens PasteArc's spatial Shake Wheel Studio to customize radial slices.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        PasteArcCommandRouter.shared.dispatch(.openShakeStudio)
        return .result()
    }
}

struct PauseClipboardCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Clipboard Capture"
    static let description = IntentDescription("Temporarily pauses or resumes PasteArc clipboard capture.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Minutes (0 to Resume)", default: 15)
    var minutes: Int

    @MainActor
    func perform() async throws -> some IntentResult {
        if minutes <= 0 {
            PasteArcCommandRouter.shared.dispatch(.resumeCapture)
        } else {
            let clamped = min(max(minutes, 1), 480)
            PasteArcCommandRouter.shared.dispatch(.pauseCapture(seconds: TimeInterval(clamped * 60)))
        }
        return .result()
    }
}

struct PinLatestClipToAirIntent: AppIntent {
    static let title: LocalizedStringResource = "Pin Latest Clip to Air"
    static let description = IntentDescription("Floats your most recent PasteArc clip on screen as a borderless Air Clip.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        PasteArcCommandRouter.shared.dispatch(.pinLatestToAir)
        return .result()
    }
}

struct ToggleAirGhostModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Ghost Mode on Air Clips"
    static let description = IntentDescription("Toggles Ghost Click-Through mode across all floating Air Clips.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        PasteArcCommandRouter.shared.dispatch(.toggleAirGhost)
        return .result()
    }
}

struct CloseAllAirClipsIntent: AppIntent {
    static let title: LocalizedStringResource = "Close All Air Clips"
    static let description = IntentDescription("Dismisses all floating Air Clips currently on screen without deleting them from history.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        PasteArcCommandRouter.shared.dispatch(.closeAllAirClips)
        return .result()
    }
}

struct ClearClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Clear System Clipboard"
    static let description = IntentDescription("Immediately clears the current macOS system clipboard.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        PasteArcCommandRouter.shared.dispatch(.clearClipboard)
        return .result()
    }
}

struct SaveClipToPasteArcIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Text to PasteArc"
    static let description = IntentDescription("Saves text offline into PasteArc clipboard history and optionally floats it as an Air Clip.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Text")
    var text: String

    @Parameter(title: "Pin to Air", default: false)
    var pinToAir: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        PasteArcCommandRouter.shared.dispatch(.saveText(text: trimmed, pinToAir: pinToAir))
        return .result()
    }
}

// MARK: - Offline Clipboard Data Intents

/// Apple Shortcuts / Spotlight Action: Returns the most recent non-sensitive clipboard item from PasteArc.
struct GetLatestClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Latest Clip"
    static let description = IntentDescription("Returns the most recent non-sensitive clip saved in PasteArc.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let clip = await PasteArcIntentBridge.fetchLatestNonSensitiveClip()
        let resolved = await MainActor.run { clip.map(PasteArcIntentBridge.resolveClipText) ?? "" }
        return .result(value: resolved)
    }
}

/// Apple Shortcuts / Spotlight Action: Searches non-sensitive PasteArc history offline.
struct SearchPasteArcClipsIntent: AppIntent {
    static let title: LocalizedStringResource = "Search PasteArc Clips"
    static let description = IntentDescription("Searches your offline PasteArc clipboard history and returns matching clips.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Query")
    var query: String

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let clips = await PasteArcIntentBridge.searchNonSensitiveClips(query: query)
        let values = await MainActor.run { PasteArcIntentBridge.resolveClipTexts(clips) }
        return .result(value: values)
    }
}

/// Apple Shortcuts / Spotlight Action: Returns all pinned non-sensitive clips from PasteArc.
struct GetPinnedClipsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Pinned Clips"
    static let description = IntentDescription("Returns your pinned non-sensitive clips from PasteArc.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let clips = await PasteArcIntentBridge.fetchPinnedNonSensitiveClips()
        let values = await MainActor.run { PasteArcIntentBridge.resolveClipTexts(clips) }
        return .result(value: values)
    }
}

/// Exposes PasteArc's top 10 native actions to Apple Shortcuts and Spotlight (within Apple's 10-shortcut limit).
struct PasteArcShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenPasteArcIntent(),
            phrases: [
                "Open \(.applicationName)",
                "Show \(.applicationName) clipboard"
            ],
            shortTitle: "Open PasteArc",
            systemImageName: "clipboard"
        )
        AppShortcut(
            intent: GetLatestClipIntent(),
            phrases: [
                "Get latest clip in \(.applicationName)",
                "Latest clipboard item from \(.applicationName)"
            ],
            shortTitle: "Get Latest Clip",
            systemImageName: "doc.on.clipboard"
        )
        AppShortcut(
            intent: SearchPasteArcClipsIntent(),
            phrases: [
                "Search clips in \(.applicationName)",
                "Find clipboard item in \(.applicationName)"
            ],
            shortTitle: "Search Clips",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: GetPinnedClipsIntent(),
            phrases: [
                "Get pinned clips in \(.applicationName)",
                "Show pinned items in \(.applicationName)"
            ],
            shortTitle: "Get Pinned Clips",
            systemImageName: "pin.fill"
        )
        AppShortcut(
            intent: OpenRevolverIntent(),
            phrases: [
                "Open \(.applicationName) Revolver"
            ],
            shortTitle: "Open Revolver",
            systemImageName: "dial.medium"
        )
        AppShortcut(
            intent: PauseClipboardCaptureIntent(),
            phrases: [
                "Pause \(.applicationName) capture"
            ],
            shortTitle: "Pause Capture",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: PinLatestClipToAirIntent(),
            phrases: [
                "Pin latest clip to air in \(.applicationName)",
                "Float latest clip in \(.applicationName)"
            ],
            shortTitle: "Pin Latest to Air",
            systemImageName: "pin.circle"
        )
        AppShortcut(
            intent: ToggleAirGhostModeIntent(),
            phrases: [
                "Toggle ghost mode in \(.applicationName)",
                "Ghost mode air clips in \(.applicationName)"
            ],
            shortTitle: "Toggle Air Ghost",
            systemImageName: "eye.slash"
        )
        AppShortcut(
            intent: CloseAllAirClipsIntent(),
            phrases: [
                "Close all air clips in \(.applicationName)",
                "Clear floating clips in \(.applicationName)"
            ],
            shortTitle: "Close Air Clips",
            systemImageName: "xmark.circle"
        )
        AppShortcut(
            intent: ClearClipboardIntent(),
            phrases: [
                "Clear clipboard with \(.applicationName)"
            ],
            shortTitle: "Clear Clipboard",
            systemImageName: "xmark.bin"
        )
    }
}
