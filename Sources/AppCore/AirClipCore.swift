import Foundation
import Observation
import CoreModels

/// Isolated `@Observable` runtime state for a single floating **Pin to Air** card.
/// Decoupled from AppKit (`NSPanel`) so business logic and state transitions are 100% testable in `AppCoreTests`.
@MainActor
@Observable
public final class AirClipInstance: Identifiable {
    public let id: UUID
    public let item: ClipItem
    public let pinnedAt: Date
    public let imageData: Data?
    public let fullText: String

    /// User-controlled opacity in interactive mode (0.20 ... 1.0).
    public var opacity: Double
    /// When true, mouse clicks and typing pass straight through to windows underneath.
    public var isGhostMode: Bool = false
    /// When true, the card folds into a compact floating pill chip.
    public var isCollapsed: Bool = false
    /// Temporarily true while the user holds Option (`⌥`) to interact with a Ghost card.
    public var isOptionPeekActive: Bool = false
    /// True for ~0.85s after scrolling opacity so a whisper-quiet percentage capsule appears.
    public var showOpacityHUD: Bool = false
    /// True briefly when the user copies directly from the floating card.
    public var showCopiedPulse: Bool = false
    /// True briefly when pinning an already-floating clip pulses the existing card to locate it.
    public var attentionPulseCount: Int = 0
    /// True while dragging near a screen edge or with dismiss-level velocity to preview toss-to-dismiss.
    public var isNearDismissEdge: Bool = false

    @ObservationIgnored private var opacityHUDTask: Task<Void, Never>?
    @ObservationIgnored private var copiedPulseTask: Task<Void, Never>?

    public init(
        id: UUID = UUID(),
        item: ClipItem,
        fullText: String? = nil,
        imageData: Data? = nil,
        initialOpacity: Double = 0.94,
        pinnedAt: Date = Date()
    ) {
        self.id = id
        self.item = item
        self.fullText = fullText ?? item.plainTextPreview
        self.imageData = imageData
        self.opacity = AirClipConfiguration.clampOpacity(initialOpacity)
        self.pinnedAt = pinnedAt
    }

    /// Resolved window alpha honoring Ghost Mode dimming and temporary Option-peek interaction.
    public func resolvedAlpha(ghostModeOpacity: Double) -> Double {
        if isGhostMode {
            let ghostAlpha = min(opacity, AirClipConfiguration.clampGhostOpacity(ghostModeOpacity))
            return isOptionPeekActive ? min(1.0, max(ghostAlpha + 0.22, 0.78)) : ghostAlpha
        }
        return opacity
    }

    /// True when the floating `NSPanel` should ignore mouse events completely.
    public var shouldIgnoreMouseEvents: Bool {
        isGhostMode && !isOptionPeekActive
    }

    public func flashOpacityHUD() {
        showOpacityHUD = true
        opacityHUDTask?.cancel()
        opacityHUDTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled else { return }
            self?.showOpacityHUD = false
        }
    }

    public func flashCopiedPulse() {
        showCopiedPulse = true
        copiedPulseTask?.cancel()
        copiedPulseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            self?.showCopiedPulse = false
        }
    }

    public func cancelTasks() {
        opacityHUDTask?.cancel()
        opacityHUDTask = nil
        copiedPulseTask?.cancel()
        copiedPulseTask = nil
    }
}

/// Pure, AppKit-free orchestrator for all active **Pin to Air** floating clips.
/// Guarantees deduplication, bounded concurrency, deterministic ghost toggling, and zero idle CPU.
@MainActor
@Observable
public final class AirClipManagerCore {
    public private(set) var clips: [AirClipInstance] = []

    public init() {}

    public var activeCount: Int { clips.count }

    public var hasGhostClips: Bool {
        clips.contains(where: \.isGhostMode)
    }

    public var allInGhostMode: Bool {
        !clips.isEmpty && clips.allSatisfy(\.isGhostMode)
    }

    /// Pins a clipboard item to Air. If the same `ClipItem.id` is already floating,
    /// returns the existing instance and triggers an attention pulse rather than duplicating.
    /// Evicts the oldest clip if `maxConcurrentClips` would be exceeded.
    @discardableResult
    public func pin(
        item: ClipItem,
        fullText: String? = nil,
        imageData: Data? = nil,
        config: AirClipConfiguration
    ) -> (instance: AirClipInstance, isNew: Bool, evictedID: UUID?) {
        if let existing = clips.first(where: { $0.item.id == item.id }) {
            existing.attentionPulseCount += 1
            if existing.isCollapsed {
                existing.isCollapsed = false
            }
            return (existing, false, nil)
        }

        var evictedID: UUID?
        let cap = max(1, config.maxConcurrentClips)
        if clips.count >= cap, let oldest = clips.first {
            oldest.cancelTasks()
            evictedID = oldest.id
            clips.removeFirst()
        }

        let instance = AirClipInstance(
            item: item,
            fullText: fullText,
            imageData: imageData,
            initialOpacity: config.defaultOpacity
        )
        clips.append(instance)
        return (instance, true, evictedID)
    }

    @discardableResult
    public func unpin(id: UUID) -> AirClipInstance? {
        guard let idx = clips.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = clips.remove(at: idx)
        removed.cancelTasks()
        return removed
    }

    @discardableResult
    public func unpinAll() -> [UUID] {
        let ids = clips.map(\.id)
        for clip in clips {
            clip.cancelTasks()
        }
        clips.removeAll()
        return ids
    }

    public func instance(for id: UUID) -> AirClipInstance? {
        clips.first(where: { $0.id == id })
    }

    public func setOpacity(id: UUID, value: Double, showHUD: Bool = true) {
        guard let clip = instance(for: id) else { return }
        let clamped = AirClipConfiguration.clampOpacity(value)
        guard abs(clip.opacity - clamped) > 0.001 else {
            if showHUD { clip.flashOpacityHUD() }
            return
        }
        clip.opacity = clamped
        if showHUD {
            clip.flashOpacityHUD()
        }
    }

    public func adjustOpacity(id: UUID, delta: Double) {
        guard let clip = instance(for: id) else { return }
        setOpacity(id: id, value: clip.opacity + delta, showHUD: true)
    }

    @discardableResult
    public func toggleGhost(id: UUID) -> Bool {
        guard let clip = instance(for: id) else { return false }
        clip.isGhostMode.toggle()
        if !clip.isGhostMode {
            clip.isOptionPeekActive = false
        }
        return clip.isGhostMode
    }

    /// Toggles Ghost Click-Through across ALL floating Air Clips.
    /// If any clip is interactive, turns ALL into Ghost; if all are already Ghost, restores ALL to interactive.
    @discardableResult
    public func toggleAllGhost() -> Bool {
        guard !clips.isEmpty else { return false }
        let targetGhost = !allInGhostMode
        for clip in clips {
            clip.isGhostMode = targetGhost
            if !targetGhost {
                clip.isOptionPeekActive = false
            }
        }
        return targetGhost
    }

    @discardableResult
    public func toggleCollapse(id: UUID) -> Bool {
        guard let clip = instance(for: id) else { return false }
        clip.isCollapsed.toggle()
        return clip.isCollapsed
    }

    @discardableResult
    public func setOptionPeek(_ active: Bool) -> Bool {
        var changed = false
        for clip in clips where clip.isGhostMode {
            if clip.isOptionPeekActive != active {
                clip.isOptionPeekActive = active
                changed = true
            }
        }
        return changed
    }
}
