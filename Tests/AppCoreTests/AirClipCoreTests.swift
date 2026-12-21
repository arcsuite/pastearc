import Foundation
import Testing
@testable import AppCore
@testable import CoreModels

@Suite("Pin to Air (AirClipManagerCore)")
@MainActor
struct AirClipCoreTests {

    private func makeClip(_ text: String, id: UUID = UUID()) -> ClipItem {
        ClipItem(
            id: id,
            contentHash: "hash-\(id.uuidString)",
            kind: .plainText,
            plainTextPreview: text,
            payloadByteSize: text.utf8.count
        )
    }

    @Test("Pinning creates new instance and deduplicates same clip")
    func pinAndDeduplicate() {
        let core = AirClipManagerCore()
        let config = AirClipConfiguration()
        let clip = makeClip("Hello Air Clip")

        let first = core.pin(item: clip, fullText: "Hello Air Clip", config: config)
        #expect(first.isNew)
        #expect(first.evictedID == nil)
        #expect(core.activeCount == 1)

        // Pinning the same clip again reuses the existing instance and bumps attentionPulseCount
        let second = core.pin(item: clip, fullText: "Hello Air Clip", config: config)
        #expect(!second.isNew)
        #expect(second.instance.id == first.instance.id)
        #expect(second.instance.attentionPulseCount == 1)
        #expect(core.activeCount == 1)
    }

    @Test("Enforces maxConcurrentClips by evicting oldest clip")
    func capacityEviction() {
        let core = AirClipManagerCore()
        let config = AirClipConfiguration()

        var ids: [UUID] = []
        for idx in 0..<AirClipConfiguration.maxConcurrentClips {
            let outcome = core.pin(item: makeClip("Clip \(idx)"), config: config)
            #expect(outcome.evictedID == nil)
            ids.append(outcome.instance.id)
        }
        #expect(core.activeCount == AirClipConfiguration.maxConcurrentClips)

        let overflow = core.pin(item: makeClip("Overflow Clip"), config: config)
        #expect(overflow.isNew)
        #expect(overflow.evictedID == ids.first)
        #expect(core.activeCount == AirClipConfiguration.maxConcurrentClips)
        #expect(core.instance(for: ids[0]) == nil)
    }

    @Test("Scroll opacity adjusts and clamps cleanly within bounds")
    func opacityClamping() {
        let core = AirClipManagerCore()
        let config = AirClipConfiguration(defaultOpacity: 0.90)
        let outcome = core.pin(item: makeClip("Opacity Test"), config: config)
        let id = outcome.instance.id

        core.adjustOpacity(id: id, delta: 0.5)
        #expect(outcome.instance.opacity == AirClipConfiguration.maxOpacity)

        core.adjustOpacity(id: id, delta: -2.0)
        #expect(outcome.instance.opacity == AirClipConfiguration.minOpacity)
        #expect(outcome.instance.showOpacityHUD)
    }

    @Test("Ghost Mode click-through and Option-peek override")
    func ghostModeAndOptionPeek() {
        let core = AirClipManagerCore()
        let config = AirClipConfiguration(defaultOpacity: 0.94, ghostModeOpacity: 0.42)
        let outcome = core.pin(item: makeClip("Ghost Reference"), config: config)
        let instance = outcome.instance

        #expect(!core.hasGhostClips)
        #expect(!instance.shouldIgnoreMouseEvents)
        #expect(instance.resolvedAlpha(ghostModeOpacity: config.ghostModeOpacity) == 0.94)

        let turnedOn = core.toggleGhost(id: instance.id)
        #expect(turnedOn)
        #expect(core.hasGhostClips)
        #expect(instance.shouldIgnoreMouseEvents)
        #expect(instance.resolvedAlpha(ghostModeOpacity: config.ghostModeOpacity) == 0.42)

        // Holding Option temporarily restores interactivity & boosts visibility
        core.setOptionPeek(true)
        #expect(!instance.shouldIgnoreMouseEvents)
        #expect(instance.resolvedAlpha(ghostModeOpacity: config.ghostModeOpacity) >= 0.78)

        core.setOptionPeek(false)
        #expect(instance.shouldIgnoreMouseEvents)

        let turnedOff = core.toggleAllGhost()
        #expect(!turnedOff)
        #expect(!core.hasGhostClips)
        #expect(!instance.shouldIgnoreMouseEvents)
    }

    @Test("Collapse toggle and unpinAll clean up completely")
    func collapseAndUnpinAll() {
        let core = AirClipManagerCore()
        let config = AirClipConfiguration()
        let a = core.pin(item: makeClip("A"), config: config).instance
        let b = core.pin(item: makeClip("B"), config: config).instance

        #expect(core.toggleCollapse(id: a.id))
        #expect(a.isCollapsed)
        #expect(!core.toggleCollapse(id: a.id))
        #expect(!a.isCollapsed)

        let removed = core.unpinAll()
        #expect(removed.count == 2)
        #expect(removed.contains(a.id))
        #expect(removed.contains(b.id))
        #expect(core.activeCount == 0)
        #expect(!core.hasGhostClips)
    }
}
