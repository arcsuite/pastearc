import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Observation
import os
import AppCore
import ContentIntelligence
import CoreModels
import PasteDispatch
import PrivacyShield
import StorageEngine

@MainActor
private final class Verifier {
    var passed = 0
    var failed = 0

    func check(_ condition: Bool, _ message: String) {
        if condition {
            passed += 1
        } else {
            failed += 1
            fputs("❌ FAIL: \(message)\n", stderr)
        }
    }
}

private func makeTempDir(_ label: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pastearc-verifier-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - Suite 1: Mutation-First Delete/Undo Chaos Stress Test (100 Interleaved Ops)
@MainActor
private func runDeleteUndoChaosSuite(_ v: Verifier) async throws {
    let dir = try makeTempDir("chaos")
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("chaos.sqlite")
    let store = try SQLiteFTS5ClipStore(databaseURL: dbURL)
    let writeQueue = PersistenceWriteQueue()

    var expectedActive = Set<UUID>()
    var expectedTrash = Set<UUID>()
    var clips: [ClipItem] = []

    for i in 0..<25 {
        let clip = ClipItem(
            contentHash: "chaos-hash-\(i)",
            kind: .plainText,
            plainTextPreview: "Chaos Clip #\(i)"
        )
        clips.append(clip)
        expectedActive.insert(clip.id)
        await writeQueue.enqueue { try? await store.save(clip) }
    }

    for step in 0..<100 {
        let clip = clips[step % clips.count]
        switch step % 4 {
        case 0:
            if expectedActive.remove(clip.id) != nil {
                expectedTrash.insert(clip.id)
                let id = clip.id
                await writeQueue.enqueue { try? await store.softDelete(id: id) }
            }
        case 1:
            if expectedTrash.remove(clip.id) != nil {
                expectedActive.insert(clip.id)
                let id = clip.id
                await writeQueue.enqueue { try? await store.restore(id: id) }
            }
        case 2:
            let id = clip.id
            await writeQueue.enqueue { try? await store.togglePin(id: id) }
        default:
            if expectedActive.remove(clip.id) != nil {
                expectedTrash.insert(clip.id)
                let id = clip.id
                await writeQueue.enqueue { try? await store.softDelete(id: id) }
            }
        }
    }

    await writeQueue.drain()

    let fetchedActive = try await store.fetch(matching: ClipQuery(limit: 100))
    let fetchedTrash = try await store.fetchRecentlyDeleted(limit: 100)
    let activeIDs = Set(fetchedActive.map(\.id))
    let trashIDs = Set(fetchedTrash.map(\.id))

    v.check(activeIDs == expectedActive, "Chaos Suite: Active clip IDs must match expected set (\(activeIDs.count) vs \(expectedActive.count))")
    v.check(trashIDs == expectedTrash, "Chaos Suite: Trash clip IDs must match expected set (\(trashIDs.count) vs \(expectedTrash.count))")
    v.check(activeIDs.isDisjoint(with: trashIDs), "Chaos Suite: Zero zombie overlap between Active and Trash")
    print("✅ Suite 1 (Mutation-First Delete/Undo Chaos — 100 interleaved ops): PASS")
}

// MARK: - Suite 2: ClipProjectionCache Memoization & Ordering Determinism
@MainActor
private func runProjectionCacheSuite(_ v: Verifier) {
    let cache = ClipProjectionCache()
    let now = Date()
    let c1 = ClipItem(contentHash: "p1", kind: .plainText, plainTextPreview: "Alpha", sourceAppName: "Notes", createdAt: now, lastUsedAt: now)
    let c2 = ClipItem(contentHash: "p2", kind: .code, plainTextPreview: "let x = 1", sourceAppName: "Xcode", createdAt: now.addingTimeInterval(-10), lastUsedAt: now.addingTimeInterval(-10))
    let t1 = ClipItem(contentHash: "t1", kind: .url, plainTextPreview: "https://apple.com", sourceAppName: "Safari", createdAt: now, lastUsedAt: now, deletedAt: now)

    let key1 = ClipProjectionKey(
        catalogRevision: 1, showRecentlyDeleted: false, selectedKind: nil,
        hasOCROnly: false, timeMachineMinutesBack: 0, searchText: "",
        sourceAppFilter: nil, groupingMode: .byApp, usageRevision: 0
    )
    let res1 = cache.resolve(key: key1, activeItems: [c1, c2], trashItems: [t1], timeMachineMinutesBack: 0) { _ in 0 }
    v.check(res1.displayed.count == 2, "Projection: Active displayed count == 2")
    v.check(res1.grouped.count == 2, "Projection: Grouped byApp == 2 sections (Notes, Xcode)")
    v.check(res1.visual.map(\.id) == res1.grouped.flatMap(\.items).map(\.id), "Projection: Visual order matches grouped flatten")

    let res1Hit = cache.resolve(key: key1, activeItems: [], trashItems: [], timeMachineMinutesBack: 0) { _ in 99 }
    v.check(res1Hit.displayed.count == 2, "Projection: Identical key returns memoized result")

    let keyTrash = ClipProjectionKey(
        catalogRevision: 1, showRecentlyDeleted: true, selectedKind: nil,
        hasOCROnly: false, timeMachineMinutesBack: 0, searchText: "",
        sourceAppFilter: nil, groupingMode: .timeline, usageRevision: 0
    )
    let resTrash = cache.resolve(key: keyTrash, activeItems: [c1, c2], trashItems: [t1], timeMachineMinutesBack: 0) { _ in 0 }
    v.check(resTrash.displayed.map(\.id) == [t1.id], "Projection: Switching to Trash returns exact trash clips")
    print("✅ Suite 2 (ClipProjectionCache Determinism & Memoization): PASS")
}

// MARK: - Suite 3: SurfaceArbitrator Exhaustive Transition Matrix
@MainActor
private func runSurfaceArbitratorSuite(_ v: Verifier) {
    let arb = SurfaceArbitrator()
    var dismissedLog: [ActiveSurface] = []

    for surface in [ActiveSurface.mainStage, .revolver, .shakeWheel, .shakeWheelStudio, .settings] {
        arb.registerDismisser(for: surface) {
            dismissedLog.append(surface)
        }
    }

    arb.willPresent(.mainStage)
    v.check(arb.activeSurface == .mainStage, "Arbitrator: mainStage becomes active")

    dismissedLog.removeAll()
    arb.willPresent(.revolver)
    v.check(arb.activeSurface == .revolver, "Arbitrator: revolver becomes active")
    v.check(dismissedLog.contains(.mainStage), "Arbitrator: opening revolver dismisses mainStage")

    dismissedLog.removeAll()
    arb.willPresent(.settings)
    v.check(arb.activeSurface == .settings, "Arbitrator: settings becomes active")
    v.check(dismissedLog.contains(.revolver) && dismissedLog.contains(.mainStage), "Arbitrator: opening settings dismisses revolver & mainStage")

    arb.didDismiss(.settings)
    v.check(arb.activeSurface == .none, "Arbitrator: closing settings transitions cleanly to .none (never re-opens mainStage)")

    arb.willPresent(.shakeWheelStudio)
    v.check(arb.activeSurface == .shakeWheelStudio, "Arbitrator: shakeWheelStudio becomes active")
    arb.dismissActiveSurface()
    v.check(arb.activeSurface == .none, "Arbitrator: dismissActiveSurface clears active owner")
    print("✅ Suite 3 (SurfaceArbitrator Transition Matrix): PASS")
}

// MARK: - Suite 4: FocusPasteCore 5-Tier App Compatibility Matrix
@MainActor
private func runAppCompatibilitySuite(_ v: Verifier) {
    let nativeFast = AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.apple.Notes")
    let terminal = AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.googlecode.iterm2")
    let electron = AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.microsoft.VSCode")
    let heavy = AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.jetbrains.intellij")
    let standard = AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.example.UnknownApp")

    v.check(nativeFast == .nativeFast && nativeFast.settleDelayMs == 18 && nativeFast.keyHoldMs == 12, "Compat: Native Fast tier (18/12ms)")
    v.check(terminal == .terminal && terminal.settleDelayMs == 25 && terminal.keyHoldMs == 16, "Compat: Terminal tier (25/16ms)")
    v.check(electron == .chromiumElectron && electron.settleDelayMs == 45 && electron.keyHoldMs == 18, "Compat: Chromium/Electron tier (45/18ms)")
    v.check(heavy == .heavyIDEOrVM && heavy.settleDelayMs == 65 && heavy.keyHoldMs == 22, "Compat: Heavy Runtime tier (65/22ms)")
    v.check(standard == .standard && standard.settleDelayMs == 30 && standard.keyHoldMs == 14, "Compat: Standard tier (30/14ms)")
    print("✅ Suite 4 (FocusPasteCore 5-Tier App Compatibility Matrix): PASS")
}

// MARK: - Suite 5: SQLite Self-Healing Quarantine & Recovery Test
@MainActor
private func runSQLiteCorruptionRecoverySuite(_ v: Verifier) async throws {
    let dir = try makeTempDir("corrupt-db")
    defer { try? FileManager.default.removeItem(at: dir) }

    let dbURL = dir.appendingPathComponent("pastearc.sqlite")
    let garbagePayload = Data("NOT_A_VALID_SQLITE_DATABASE_HEADER_0123456789_CORRUPTED".utf8)
    try garbagePayload.write(to: dbURL)

    let healedStore = try SQLiteFTS5ClipStore(databaseURL: dbURL)
    v.check(healedStore.didRecoverFromCorruption == true, "Recovery: didRecoverFromCorruption must be true on corrupted file")
    v.check(healedStore.quarantinedCorruptPath != nil, "Recovery: quarantinedCorruptPath must be populated")

    if let qPath = healedStore.quarantinedCorruptPath {
        let quarantinedExists = FileManager.default.fileExists(atPath: qPath)
        let quarantinedBytes = try? Data(contentsOf: URL(fileURLWithPath: qPath))
        v.check(quarantinedExists, "Recovery: Quarantined backup file exists on disk")
        v.check(quarantinedBytes == garbagePayload, "Recovery: Quarantined backup preserves original bytes intact")
    }

    let testClip = ClipItem(contentHash: "healed-1", kind: .plainText, plainTextPreview: "Healed & Persisted")
    try await healedStore.save(testClip)
    let fetched = try await healedStore.fetch(matching: ClipQuery(limit: 10))
    v.check(fetched.map(\.id) == [testClip.id], "Recovery: Newly healed SQLite store saves and fetches cleanly")
    await healedStore.checkpointWAL()
    print("✅ Suite 5 (SQLite Self-Healing & Quarantine Recovery): PASS")
}

// MARK: - Suite 6: Isolated @Observable Store Invalidation Verification
@MainActor
private func runIsolatedStoreObservationSuite(_ v: Verifier) {
    let feedback = TransientFeedbackStore()
    let selection = SelectionStateStore()
    let overlay = OverlayStateStore()

    let selectionObserverFired = OSAllocatedUnfairLock(initialState: false)
    let overlayObserverFired = OSAllocatedUnfairLock(initialState: false)
    let feedbackObserverFired = OSAllocatedUnfairLock(initialState: false)

    withObservationTracking {
        _ = selection.selectedIndex
    } onChange: {
        selectionObserverFired.withLock { $0 = true }
    }

    withObservationTracking {
        _ = overlay.inspectedItem
    } onChange: {
        overlayObserverFired.withLock { $0 = true }
    }

    withObservationTracking {
        _ = feedback.toastBanner
    } onChange: {
        feedbackObserverFired.withLock { $0 = true }
    }

    // Mutating feedback MUST fire ONLY feedbackObserverFired (zero cross-invalidation)
    feedback.toastBanner = "Copied!"
    feedback.ambientPulseTrigger += 1
    v.check(feedbackObserverFired.withLock { $0 } == true, "StoreIsolation: feedbackStore mutation fires feedback observer")
    v.check(selectionObserverFired.withLock { $0 } == false, "StoreIsolation: feedbackStore mutation must NOT invalidate selectionStore")
    v.check(overlayObserverFired.withLock { $0 } == false, "StoreIsolation: feedbackStore mutation must NOT invalidate overlayStore")

    // Closing inspector resets isEditingInsideInspector atomically
    let sample = ClipItem(contentHash: "ov-1", kind: .plainText, plainTextPreview: "Hello")
    overlay.inspectedItem = sample
    overlay.isEditingInsideInspector = true
    overlay.inspectedItem = nil
    v.check(overlay.isEditingInsideInspector == false, "StoreIsolation: clearing inspectedItem resets isEditingInsideInspector")
    print("✅ Suite 6 (Isolated @Observable Store Invalidation): PASS")
}

// MARK: - Suite 7: Shake Wheel Reliability (Dual-Axis Detector, State Machine, Dynamic Payload & Hit-Test)
@MainActor
private func runShakeWheelReliabilitySuite(_ v: Verifier) async {
    // 7A: Dual-Axis Velocity-Gated DragShakeDetector
    var detector = DragShakeDetector()
    var t: TimeInterval = 10.0
    var triggered = false
    for step in 0..<5 {
        _ = detector.record(point: CGPoint(x: 200, y: 200 + CGFloat(step * 15)), timestamp: t, sensitivity: .balanced)
        t += 0.016
    }
    let shakeXs: [CGFloat] = [200, 245, 290, 240, 195, 245, 295, 240, 190]
    for x in shakeXs {
        if detector.record(point: CGPoint(x: x, y: 260), timestamp: t, sensitivity: .balanced) {
            triggered = true
            break
        }
        t += 0.025
    }
    v.check(triggered == true, "ShakeWheel: Vertical drag followed by fast horizontal shake triggers without axis lock")

    var slowDetector = DragShakeDetector()
    var st: TimeInterval = 20.0
    var slowTriggered = false
    let slowXs: [CGFloat] = [100, 140, 100, 140, 100, 140, 100]
    for x in slowXs {
        if slowDetector.record(point: CGPoint(x: x, y: 100), timestamp: st, sensitivity: .balanced) {
            slowTriggered = true
        }
        st += 0.30
    }
    v.check(slowTriggered == false, "ShakeWheel: Slow curved drag rejected by velocity gate")

    // 7B: ShakeWheelStateMachine deterministic transitions
    var sm = ShakeWheelStateMachine()
    v.check(sm.phase == .idle && !sm.isActive, "ShakeWheel SM: starts idle")
    sm.beginDrag(isInternal: true)
    v.check(sm.phase == .trackingDrag(isInternal: true) && sm.isInternalDrag && !sm.isWheelVisible, "ShakeWheel SM: beginDrag enters trackingDrag")
    sm.openWheel(isPreview: false)
    v.check(sm.isWheelVisible && sm.phase == .wheelOpen(isPreview: false), "ShakeWheel SM: openWheel sets wheelOpen")
    sm.beginMorph(action: .textUppercase)
    v.check(sm.isMorphing && sm.isWheelVisible, "ShakeWheel SM: beginMorph enters morphing while wheel stays visible")
    sm.finishMorph(succeeded: true, producesClipboardPayload: true, wheelStillOpen: true)
    v.check(sm.didApplyMorph && sm.phase == .wheelOpen(isPreview: false), "ShakeWheel SM: finishMorph marks didApplyMorph")
    sm.undoMorph()
    v.check(!sm.didApplyMorph, "ShakeWheel SM: undoMorph clears didApplyMorph")
    sm.dismissWheelKeepDragging()
    v.check(sm.phase == .trackingDrag(isInternal: true) && !sm.isWheelVisible, "ShakeWheel SM: dismissWheelKeepDragging returns to trackingDrag")
    sm.reset()
    v.check(sm.phase == .idle && !sm.isActive, "ShakeWheel SM: reset returns to idle")

    // 7C: DynamicDragPayloadRegistry live override, type-change detection, native delivery & restore
    let registry = DynamicDragPayloadRegistry()
    let sid = registry.beginSession(initialPayload: .text("hello world"))
    v.check(registry.currentPayload(for: sid) == .text("hello world"), "DynamicPayload: returns initial text payload")
    v.check(!registry.hasMorphedOverride(for: sid), "DynamicPayload: initially unmorphed")
    v.check(!registry.wasMorphedPayloadDeliveredNatively(for: sid), "DynamicPayload: initially not delivered natively")
    registry.updatePayload(.text("HELLO WORLD"), for: sid)
    v.check(registry.currentPayload(for: sid) == .text("HELLO WORLD"), "DynamicPayload: returns morphed text payload")
    v.check(registry.hasMorphedOverride(for: sid) && !registry.didPayloadTypeChange(for: sid), "DynamicPayload: same-type text morph does not flag type change")
    registry.markMorphedPayloadDeliveredNatively(for: sid)
    v.check(registry.wasMorphedPayloadDeliveredNatively(for: sid), "DynamicPayload: marks native delivery of morphed payload")
    registry.updatePayload(.imageData(Data([0x89, 0x50, 0x4E, 0x47]), uti: "public.png"), for: sid)
    v.check(registry.didPayloadTypeChange(for: sid) == true, "DynamicPayload: cross-type morph (text -> QR PNG) flags payloadTypeChanged")
    v.check(!registry.wasMorphedPayloadDeliveredNatively(for: sid), "DynamicPayload: subsequent morph resets deliveredMorphedNatively flag")
    registry.beginMorphInFlight(for: sid)
    v.check(registry.isMorphInFlight(for: sid) == true, "DynamicPayload: beginMorphInFlight reports in-flight state")
    registry.completeMorphInFlight(for: sid, payload: .text("#FF6B6B\n#4ECDC4"))
    v.check(registry.isMorphInFlight(for: sid) == false, "DynamicPayload: completeMorphInFlight clears in-flight state")
    registry.markMorphedPayloadDeliveredNatively(for: sid)
    v.check(registry.wasMorphedPayloadDeliveredNatively(for: sid), "DynamicPayload: tracks native delivery after async cross-type morph")
    registry.restoreInitialPayload(for: sid)
    v.check(registry.currentPayload(for: sid) == .text("hello world") && !registry.hasMorphedOverride(for: sid), "DynamicPayload: restoreInitialPayload restores original text")
    v.check(!registry.wasMorphedPayloadDeliveredNatively(for: sid), "DynamicPayload: restoreInitialPayload clears deliveredMorphedNatively flag")
    registry.markSessionInactive(sid)
    v.check(registry.currentPayload(for: sid) == .text("hello world"), "DynamicPayload: session remains readable briefly after markSessionInactive for async AppKit drop")

    // 7D: RadialWheelHitTestEngine parity (Center Hub, Level-1, Level-2, Outside, Eased Curve)
    v.check(RadialWheelHitTestEngine.hitTest(dx: 0, dy: 0, sliceCount: 6) == .centerHub, "HitTest: center point hits centerHub")
    v.check(RadialWheelHitTestEngine.hitTest(dx: 0, dy: -100, sliceCount: 6) == .level1Slice(index: 0), "HitTest: 12 o'clock hits slice 0")
    v.check(
        RadialWheelHitTestEngine.hitTest(
            dx: 0, dy: -180, sliceCount: 6,
            activeSubmenuParentIndex: 0, submenuCount: 3
        ) == .level2SubSlice(parentIndex: 0, subIndex: 1),
        "HitTest: 12 o'clock outer ring hits center sub-slice 1 of 3"
    )
    v.check(RadialWheelHitTestEngine.hitTest(dx: 0, dy: -300, sliceCount: 6) == .outside, "HitTest: far point hits outside")
    let curveMid = RadialWheelHitTestEngine.easedDwellProgress(elapsed: 0.71, graceDelay: 0.32, fillDuration: 0.78)
    v.check(abs(curveMid.raw - 0.5) < 0.01 && abs(curveMid.eased - 0.5) < 0.01, "HitTest: eased dwell curve hits 0.5 at midpoint")

    // 7E: Cross-Thread In-Flight Morph Barrier (simulates NSItemProvider background XPC read during async morph)
    let asyncSid = registry.beginSession(initialPayload: .text("before_morph"))
    registry.beginMorphInFlight(for: asyncSid)
    let deliveredPayload: DynamicDragPayload? = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            let result = registry.awaitCurrentPayload(for: asyncSid, timeoutSeconds: 2.0)
            continuation.resume(returning: result)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) {
            registry.completeMorphInFlight(for: asyncSid, payload: .text("AFTER_ASYNC_MORPH"))
        }
    }
    v.check(deliveredPayload == .text("AFTER_ASYNC_MORPH"), "DynamicPayload Barrier: XPC background reader awaits in-flight morph and receives morphed payload")

    let cancelSid = registry.beginSession(initialPayload: .text("stay_original"))
    registry.beginMorphInFlight(for: cancelSid)
    let cancelledPayload: DynamicDragPayload? = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            let result = registry.awaitCurrentPayload(for: cancelSid, timeoutSeconds: 2.0)
            continuation.resume(returning: result)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
            registry.cancelMorphInFlight(for: cancelSid)
        }
    }
    v.check(cancelledPayload == .text("stay_original"), "DynamicPayload Barrier: cancelMorphInFlight unblocks waiting XPC reader cleanly")

    // 7F: Shake Wheel Taxonomy Integrity, Category-Scoped Submenus & Functional Guards
    let wheelConfig = RadialWheelConfiguration()
    for category in RadialWheelCategory.allCases {
        let l1 = wheelConfig.slices(for: category)
        let l1Set = Set(l1)
        v.check(l1.count == 6 && l1Set.count == 6, "ShakeWheel Taxonomy [\(category.rawValue)]: exactly 6 unique Level-1 slices")
        for parent in l1 {
            let subs = wheelConfig.subSlices(for: parent, in: category)
            let extraSubs = subs.dropFirst()
            let duplicatesL1 = extraSubs.filter { l1Set.contains($0) }
            v.check(duplicatesL1.isEmpty, "ShakeWheel Taxonomy [\(category.rawValue)/\(parent.rawValue)]: zero Level-2 duplication of Level-1 slices")
        }
    }
    v.check(RadialWheelCategory.allCases.count == 9, "ShakeWheel Taxonomy: 9 top-level categories including pdfDocs, media & citation")
    v.check(wheelConfig.slices(for: .pdfDocs).contains(.fileCompressPDF) && wheelConfig.slices(for: .pdfDocs).contains(.filePDFToPNG), "ShakeWheel Taxonomy: .pdfDocs includes Compress PDF & PDF -> PNG on Level-1")
    v.check(wheelConfig.subSlices(for: .fileExtractText, in: .pdfDocs).contains(.fileOCRPDF), "ShakeWheel Taxonomy: .pdfDocs Read Text submenu includes OCR PDF")
    v.check(wheelConfig.slices(for: .media).contains(.fileVideoCompress) && wheelConfig.slices(for: .media).contains(.fileVideoMute), "ShakeWheel Taxonomy: .media includes 720p Compress & Mute Video on Level-1")
    v.check(wheelConfig.subSlices(for: .fileVideoExtractAudio, in: .media).contains(.fileAudioConvertM4A) && wheelConfig.subSlices(for: .fileVideoExtractAudio, in: .media).contains(.fileAudioConvertWAV), "ShakeWheel Taxonomy: .media Extract Audio submenu includes M4A & WAV")
    v.check(wheelConfig.slices(for: RadialWheelCategory.image).contains(.imageRemoveBackground), "ShakeWheel Taxonomy: Remove BG is direct Level-1 on .image wheel")
    v.check(wheelConfig.subSlices(for: .textTrimWhitespace, in: RadialWheelCategory.plainText).contains(.textFixSpelling), "ShakeWheel Taxonomy: Fix Spelling lives under Clean & Polish (.textTrimWhitespace)")
    v.check(!wheelConfig.subSlices(for: .textTitleCase, in: RadialWheelCategory.plainText).contains(.textFixSpelling), "ShakeWheel Taxonomy: Case submenu excludes unrelated Fix Spelling")
    v.check(wheelConfig.slices(for: RadialWheelCategory.plainText).contains(.textSaveAsMarkdown), "ShakeWheel Taxonomy: To .md File is direct Level-1 on .plainText wheel")
    v.check(wheelConfig.subSlices(for: .textSaveAsMarkdown, in: RadialWheelCategory.plainText).contains(.textCSVToMarkdown), "ShakeWheel Taxonomy: CSV -> MD lives cleanly under Export/Markdown submenu")
    let codeTrimSubs = wheelConfig.subSlices(for: .textTrimWhitespace, in: RadialWheelCategory.code)
    v.check(!codeTrimSubs.contains(.textBulletList) && !codeTrimSubs.contains(.textCSVToMarkdown) && !codeTrimSubs.contains(.textWordCount), "ShakeWheel Taxonomy: .code Trim submenu excludes prose-only & unrelated stats actions")
    v.check(wheelConfig.subSlices(for: .colorHEX, in: RadialWheelCategory.color).isEmpty, "ShakeWheel Taxonomy: .color HEX has no redundant submenu")
    v.check(wheelConfig.subSlices(for: .imageExtractPalette, in: RadialWheelCategory.image).isEmpty, "ShakeWheel Taxonomy: Extract Palette has no unrelated Base64 submenu")
    v.check(wheelConfig.subSlices(for: .imageCompressJPEG, in: RadialWheelCategory.image).isEmpty, "ShakeWheel Taxonomy: JPEG does not duplicate PNG format submenu")

    // 7G: Context-Aware File Sub-Type, Category Routing & Code Resolution
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/report.pdf"]) == .pdf, "FileSubType: classifies .pdf")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/a.pdf", "file:///tmp/b.pdf"]) == .pdfBatch, "FileSubType: classifies multi-PDF as pdfBatch")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/notes.docx"]) == .documentText, "FileSubType: classifies .docx as documentText")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/data.csv"]) == .spreadsheetTabular, "FileSubType: classifies .csv as spreadsheetTabular")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/book.xlsx"]) == .spreadsheetTabular, "FileSubType: classifies .xlsx as spreadsheetTabular")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/sheet.numbers"]) == .generic && !RadialFileSubType.classify(fileURLStrings: ["file:///tmp/sheet.numbers"]).supportsTextExtraction, "FileSubType: .numbers is generic and disables text extraction")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/movie.mp4"]) == .video, "FileSubType: classifies .mp4 as video")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/song.mp3"]) == .audio, "FileSubType: classifies .mp3 as audio")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/bundle.zip"]) == .archive, "FileSubType: classifies .zip as archive")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/src.tar.gz"]) == .archive, "FileSubType: classifies .tar.gz as archive")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/app.dmg"]) == .generic, "FileSubType: classifies .dmg as generic (not extractable via Unzip)")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/pack.rar"]) == .generic, "FileSubType: classifies .rar as generic (not extractable via Unzip)")
    v.check(RadialFileSubType.classify(fileURLStrings: ["file:///tmp/a.png", "file:///tmp/b.jpg"]) == .imageBatch, "FileSubType: classifies multi-image drag as imageBatch")

    let pdfClip = ClipItem(contentHash: "f-pdf", kind: .file, plainTextPreview: "report.pdf", fileURLStrings: ["file:///tmp/report.pdf"])
    let docxClip = ClipItem(contentHash: "f-docx", kind: .file, plainTextPreview: "notes.docx", fileURLStrings: ["file:///tmp/notes.docx"])
    let pdfBatchClip = ClipItem(contentHash: "f-pdfs", kind: .file, plainTextPreview: "a.pdf, b.pdf", fileURLStrings: ["file:///tmp/a.pdf", "file:///tmp/b.pdf"])
    let imgBatchClip = ClipItem(contentHash: "f-imgs", kind: .file, plainTextPreview: "a.png, b.jpg", fileURLStrings: ["file:///tmp/a.png", "file:///tmp/b.jpg"])
    let videoClip = ClipItem(contentHash: "f-mp4", kind: .file, plainTextPreview: "clip.mp4", fileURLStrings: ["file:///tmp/clip.mp4"])
    let audioClip = ClipItem(contentHash: "f-mp3", kind: .file, plainTextPreview: "track.mp3", fileURLStrings: ["file:///tmp/track.mp3"])
    let zipClip = ClipItem(contentHash: "f-zip", kind: .file, plainTextPreview: "archive.zip", fileURLStrings: ["file:///tmp/archive.zip"])
    let xlsxClip = ClipItem(contentHash: "f-xlsx", kind: .file, plainTextPreview: "sheet.xlsx", fileURLStrings: ["file:///tmp/sheet.xlsx"])
    v.check(RadialWheelCategory.from(item: pdfClip) == .pdfDocs && RadialWheelCategory.from(item: docxClip) == .pdfDocs, "CategoryRouting: PDF & DOCX elevate to .pdfDocs")
    v.check(RadialWheelCategory.from(item: videoClip) == .media && RadialWheelCategory.from(item: audioClip) == .media, "CategoryRouting: MP4 & MP3 elevate to .media")
    v.check(RadialWheelCategory.from(item: zipClip) == .file && RadialWheelCategory.from(item: xlsxClip) == .file, "CategoryRouting: ZIP & XLSX remain in .file")
    v.check(wheelConfig.resolvedSlices(for: pdfClip).contains(.fileExtractText) && wheelConfig.resolvedSlices(for: pdfClip).contains(.fileCompressPDF), "ContextualSlices: PDF file keeps Read Text & Compress PDF on Level-1")
    v.check(wheelConfig.resolvedSlices(for: pdfBatchClip).contains(.fileCombineToPDF), "ContextualSlices: Multi-PDF batch swaps to Combine PDF")
    v.check(wheelConfig.resolvedSlices(for: imgBatchClip).contains(.fileCombineToPDF), "ContextualSlices: Multi-Image batch swaps Read Text -> Combine PDF")
    v.check(wheelConfig.resolvedSlices(for: videoClip).contains(.fileVideoExtractAudio) && wheelConfig.resolvedSlices(for: videoClip).contains(.fileVideoCompress), "ContextualSlices: MP4 video uses .media wheel with Extract Audio & 720p Compress")
    let audioSlices = wheelConfig.resolvedSlices(for: audioClip)
    v.check(audioSlices.contains(.fileAudioConvertM4A) && audioSlices.contains(.fileAudioConvertWAV) && audioSlices.contains(.fileAudioInfo), "ContextualSlices: MP3 audio swaps video actions to M4A, WAV & Audio Info")
    v.check(wheelConfig.resolvedSlices(for: zipClip).contains(.fileUnzipArchive) && !wheelConfig.resolvedSlices(for: zipClip).contains(.fileCompressZIP), "ContextualSlices: ZIP archive swaps Zip Archive -> Unzip")
    v.check(wheelConfig.resolvedSlices(for: xlsxClip).contains(.fileConvertToJSON), "ContextualSlices: XLSX spreadsheet exposes To JSON")

    let sqlClip = ClipItem(contentHash: "c-sql", kind: .code, plainTextPreview: "SELECT id FROM users WHERE active = 1")
    let swiftClip = ClipItem(contentHash: "c-swift", kind: .code, plainTextPreview: "func greet() { print(\"hi\") }")
    v.check(wheelConfig.resolvedSlices(for: sqlClip).contains(.codeFormatSQL), "ContextualSlices: SQL code swaps Format JSON -> Format SQL")
    v.check(!wheelConfig.resolvedSlices(for: swiftClip).contains(.codeFormatJSON) && wheelConfig.resolvedSlices(for: swiftClip).contains(.textSaveAsMarkdown), "ContextualSlices: Swift code swaps Format JSON -> To .md File")

    // 7I: Phase 1 Governing Capability Contract (RadialActionCapabilityResolver, Single-Image Elevation, Level-2 Filtering & Cloud Stubs)
    let singlePngFileClip = ClipItem(contentHash: "f-single-png", kind: .file, plainTextPreview: "photo.png", fileURLStrings: ["file:///tmp/photo.png"])
    let svgClip = ClipItem(contentHash: "f-svg", kind: .file, plainTextPreview: "icon.svg", fileURLStrings: ["file:///tmp/icon.svg"])
    let csvClip = ClipItem(contentHash: "f-csv", kind: .file, plainTextPreview: "data.csv", fileURLStrings: ["file:///tmp/data.csv"])
    let icloudStubClip = ClipItem(contentHash: "f-icloud", kind: .file, plainTextPreview: ".Report.pdf.icloud", fileURLStrings: ["file:///tmp/.Report.pdf.icloud"])
    v.check(RadialFileSubType.classify(fileURLStrings: singlePngFileClip.fileURLStrings) == .imageSingle, "CapabilityContract: single .png file classifies as .imageSingle (not .imageBatch)")
    v.check(RadialWheelCategory.from(item: singlePngFileClip) == .image, "CapabilityContract: single .png file elevates to .image wheel")
    v.check(RadialActionCapabilityResolver.isEligible(.imageCopyOCR, for: singlePngFileClip), "CapabilityContract: single .png file is eligible for OCR Text")
    v.check(RadialFileSubType.classify(fileURLStrings: svgClip.fileURLStrings) == .documentText, "CapabilityContract: .svg classifies as .documentText")
    v.check(!wheelConfig.resolvedSubSlices(for: .fileExtractText, item: docxClip).contains(.fileOCRPDF), "CapabilityContract L2: .docx Read Text submenu excludes OCR PDF")
    v.check(wheelConfig.resolvedSubSlices(for: .fileExtractText, item: docxClip).isEmpty, "CapabilityContract L2: single-item eligible submenu collapses cleanly for direct Level-1 dwell")
    v.check(!wheelConfig.resolvedSubSlices(for: .fileExtractText, item: csvClip).contains(.fileConvertXLSXToCSV), "CapabilityContract L2: .csv Read Text submenu excludes XLSX-only To .csv")
    v.check(!wheelConfig.resolvedSubSlices(for: .fileVideoExtractAudio, item: audioClip).contains(.fileVideoExtractAudio), "CapabilityContract L2: .mp3 audio excludes video-only Extract Audio")
    v.check(!RadialActionCapabilityResolver.isEligible(.codeFormatSQL, for: swiftClip), "CapabilityContract: Swift code rejected for Format SQL")
    v.check(!RadialActionCapabilityResolver.isEligible(.fileCopyFolderTree, for: pdfClip), "CapabilityContract: regular file rejected for Folder Tree")
    v.check(RadialActionCapabilityResolver.isCloudPlaceholderStub(URL(fileURLWithPath: "/tmp/.Report.pdf.icloud")), "CapabilityContract: detects .icloud placeholder stub")
    v.check(!RadialActionCapabilityResolver.isEligible(.fileCopySHA256, for: icloudStubClip), "CapabilityContract: blocks content-reading SHA-256 on undownloaded .icloud stub")
    v.check(RadialActionCapabilityResolver.isEligible(.fileCopyPath, for: icloudStubClip), "CapabilityContract: allows metadata Copy Path on .icloud stub")
    var studioCustomConfig = RadialWheelConfiguration()
    studioCustomConfig.slicesByKind[RadialWheelCategory.pdfDocs.rawValue] = [.fileOCRPDF, .fileCompressPDF, .filePDFToPNG, .fileExtractText, .fileCopyPath, .universalPin]
    let gatedDocxSlices = studioCustomConfig.resolvedSlices(for: docxClip)
    v.check(!gatedDocxSlices.contains(.fileOCRPDF) && !gatedDocxSlices.contains(.fileCompressPDF) && !gatedDocxSlices.contains(.filePDFToPNG), "CapabilityContract Studio Gate: strips PDF-only custom Studio slices on .docx")

    // 7H: Phase 3 Native Format Encoders (AVIF, PDF) & FileURL DynamicPayload Category Checks
    let fileSid = registry.beginSession(initialPayload: .fileURLs([URL(fileURLWithPath: "/tmp/a.txt")]))
    registry.updatePayload(.fileURLs([URL(fileURLWithPath: "/tmp/a.zip")]), for: fileSid)
    v.check(registry.hasMorphedOverride(for: fileSid) && !registry.didPayloadTypeChange(for: fileSid), "DynamicPayload: fileURLs -> fileURLs morph keeps same category for lazy file provider")
    registry.updatePayload(.text("extracted text"), for: fileSid)
    v.check(registry.didPayloadTypeChange(for: fileSid), "DynamicPayload: fileURLs -> text morph flags payloadTypeChanged")

    // Functional guards: non-SQL rejection, scheme-less URL host, transparent PNG -> JPEG / AVIF / PDF encoding
    let badSQL = RadialActionEngine.transformCode(action: .codeFormatSQL, rawText: "let value = 42")
    v.check(badSQL?.isError == true, "RadialActionEngine: codeFormatSQL rejects non-SQL Swift code")
    let schemelessDomain = RadialActionEngine.transformURL(action: .urlCopyDomain, rawText: "apple.com/macos")
    v.check(schemelessDomain?.text == "apple.com", "RadialActionEngine: urlCopyDomain extracts host from scheme-less URL")
    if let ctx = CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let transparentImg = ctx.makeImage() {
        let pngOut = NSMutableData()
        if let dest = CGImageDestinationCreateWithData(pngOut, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, transparentImg, nil)
            CGImageDestinationFinalize(dest)
            let jpgRes = MediaSquisher.transform(data: pngOut as Data, format: .jpeg, quality: 0.9)
            v.check(jpgRes != nil && jpgRes?.uti == "public.jpeg" && (jpgRes?.data.count ?? 0) > 100, "MediaSquisher: encodes transparent PNG to JPEG cleanly")
            let avifRes = MediaSquisher.transform(data: pngOut as Data, format: .avif, quality: 0.78)
            v.check(avifRes != nil && (avifRes?.uti == "public.avif" || avifRes?.uti == "public.jpeg") && (avifRes?.data.count ?? 0) > 50, "MediaSquisher: encodes PNG to AVIF or falls back cleanly to JPEG")
            let pdfRes = MediaSquisher.transform(data: pngOut as Data, format: .pdf, quality: 1.0)
            v.check(pdfRes != nil && pdfRes?.uti == "com.adobe.pdf" && (pdfRes?.data.count ?? 0) > 100, "MediaSquisher: encodes PNG to native PDF cleanly")
        }
    }

    // RadialFileMaterializer collision-safe unique naming check
    if let matDir = try? makeTempDir("materializer") {
        defer { try? FileManager.default.removeItem(at: matDir) }
        let existing = matDir.appendingPathComponent("report.md")
        try? "orig".write(to: existing, atomically: true, encoding: .utf8)
        let unique1 = RadialFileMaterializer.uniqueDestinationURL(in: matDir, baseName: "report", fileExtension: "md")
        v.check(unique1.lastPathComponent == "report 2.md", "RadialFileMaterializer: generates collision-safe 'report 2.md'")
        let uniqueNew = RadialFileMaterializer.uniqueDestinationURL(in: matDir, baseName: "notes", fileExtension: "zip")
        v.check(uniqueNew.lastPathComponent == "notes.zip", "RadialFileMaterializer: preserves clean filename when no collision")
        let tempClip = ClipItem(contentHash: "mat-tmp", kind: .file, plainTextPreview: "report.md", fileURLStrings: [existing.absoluteString])
        let skippedTemp = RadialFileMaterializer.materializeAllAlongsideSource(sourceItem: tempClip, payload: .fileURLs([existing]), action: .fileConvertToMarkdown)
        v.check(skippedTemp.isEmpty, "RadialFileMaterializer: safely skips temp-directory sources without polluting /tmp")
    }

    // 7J: Phase 3 Destination Hardening (DropTargetActivator Undo-Unsafe & Browser Guards)
    v.check(DropTargetActivator.isUndoUnsafe(bundleIdentifier: "com.apple.finder"), "DropTarget: Finder is undo-unsafe")
    v.check(DropTargetActivator.isUndoUnsafe(bundleIdentifier: "dev.warp.Warp-Stable") && DropTargetActivator.isUndoUnsafe(bundleIdentifier: "com.mitchellh.ghostty") && DropTargetActivator.isUndoUnsafe(bundleIdentifier: "net.kovidgoyal.kitty") && DropTargetActivator.isUndoUnsafe(bundleIdentifier: "org.alacritty"), "DropTarget: GPU-rendered terminals are undo-unsafe")
    v.check(DropTargetActivator.isUndoUnsafe(bundleIdentifier: "com.tinyspeck.slackmacgap") && DropTargetActivator.isUndoUnsafe(bundleIdentifier: "ru.keepcoder.Telegram") && DropTargetActivator.isUndoUnsafe(bundleIdentifier: "net.whatsapp.WhatsApp") && DropTargetActivator.isUndoUnsafe(bundleIdentifier: "com.hnc.Discord"), "DropTarget: Chat/messaging apps are undo-unsafe")
    v.check(!DropTargetActivator.isUndoUnsafe(bundleIdentifier: "com.apple.Notes") && !DropTargetActivator.isUndoUnsafe(bundleIdentifier: "com.microsoft.VSCode"), "DropTarget: Notes & VS Code remain undo-eligible")
    v.check(DropTargetActivator.isWebBrowser(bundleIdentifier: "com.apple.Safari") && DropTargetActivator.isWebBrowser(bundleIdentifier: "com.google.Chrome") && DropTargetActivator.isWebBrowser(bundleIdentifier: "company.thebrowser.Browser"), "DropTarget: Identifies Safari, Chrome, and Arc as web browsers")

    print("✅ Suite 7 (Shake Wheel Reliability — Dual-Axis, StateMachine, DynamicPayload, Barrier, HitTest, Taxonomy 7F, Contextual 7G & Native Formats 7H): PASS")
}

// MARK: - Suite 8: Revolver Reliability (Phase 1: StateMachine, Generation-Guarded Hide & Sync Re-Entrancy)
@MainActor
private func runRevolverReliabilitySuite(_ v: Verifier) {
    var sm = RevolverStateMachine()
    v.check(sm.phase == .idle && !sm.isPresentingOrVisible, "Revolver SM: starts idle")

    let showGen1 = sm.beginShow()
    v.check(sm.phase == .presenting && sm.isPresentingOrVisible, "Revolver SM: beginShow enters presenting")
    v.check(sm.markAppeared(generation: showGen1) == true && sm.phase == .visible, "Revolver SM: markAppeared transitions presenting -> visible")

    // Rapid hide(animated) followed immediately by show() MUST invalidate stale finalizeHide
    let hideGen1 = sm.beginHide(animated: true)
    v.check(sm.phase == .hiding && !sm.isPresentingOrVisible, "Revolver SM: beginHide(animated: true) enters hiding")
    let showGen2 = sm.beginShow()
    v.check(sm.phase == .presenting && sm.isPresentingOrVisible, "Revolver SM: rapid re-show overrides hiding")
    v.check(sm.finalizeHide(generation: hideGen1) == false, "Revolver SM: stale finalizeHide from previous generation is rejected")
    v.check(sm.phase == .presenting, "Revolver SM: stale finalizeHide leaves new presenting session intact")
    v.check(sm.markAppeared(generation: showGen1) == false, "Revolver SM: stale markAppeared from old generation is rejected")
    v.check(sm.markAppeared(generation: showGen2) == true && sm.phase == .visible, "Revolver SM: current generation markAppeared succeeds")

    // Delete confirmation, Quick-Morph & Stamping transitions
    let sampleClipID = UUID()
    v.check(sm.armDelete(clipID: sampleClipID) == true && sm.pendingDeleteClipID == sampleClipID, "Revolver SM: armDelete tracks target clipID")
    sm.cancelDelete()
    v.check(sm.phase == .visible && sm.pendingDeleteClipID == nil, "Revolver SM: cancelDelete returns to visible")
    v.check(sm.toggleQuickMorph() == true && sm.isQuickMorphOpen, "Revolver SM: toggleQuickMorph opens strip")
    v.check(sm.toggleQuickMorph() == false && sm.phase == .visible, "Revolver SM: second toggleQuickMorph closes strip")

    // Mutation sync guard prevents re-entrant syncItems clobbering
    sm.beginMutationSyncGuard()
    v.check(sm.isSyncMuted == true, "Revolver SM: beginMutationSyncGuard mutes re-entrant syncItems")
    sm.endMutationSyncGuard()
    v.check(sm.isSyncMuted == false, "Revolver SM: endMutationSyncGuard restores syncItems")

    // Stamping & clean animated hide
    _ = sm.beginStamp()
    v.check(sm.isStamping && !sm.isInteractive, "Revolver SM: beginStamp disables further interaction")
    let finalHideGen = sm.beginHide(animated: true)
    v.check(sm.finalizeHide(generation: finalHideGen) == true && sm.phase == .idle, "Revolver SM: matching finalizeHide returns cleanly to idle")

    // Phase 2A: Layout-Aware Key Router & Zero ⌘Z Hijacking
    v.check(
        RevolverKeyRouter.route(keyCode: 6, modifiers: .command, hasUndoHistory: false, zKeyCode: 6, fKeyCode: 3) == nil,
        "Revolver KeyRouter: ⌘Z passes through to target app when deletedUndoStack is empty"
    )
    v.check(
        RevolverKeyRouter.route(keyCode: 6, modifiers: .command, hasUndoHistory: true, zKeyCode: 6, fKeyCode: 3) == .undoDelete,
        "Revolver KeyRouter: ⌘Z consumes as .undoDelete when deletedUndoStack is non-empty"
    )
    // AZERTY/QWERTZ simulation: 'z' on keyCode 13 (W position) and 'f' on keyCode 15
    v.check(
        RevolverKeyRouter.route(keyCode: 13, modifiers: .command, hasUndoHistory: true, zKeyCode: 13, fKeyCode: 15) == .undoDelete,
        "Revolver KeyRouter: non-QWERTY layout-resolved zKeyCode triggers .undoDelete"
    )
    v.check(
        RevolverKeyRouter.route(keyCode: 6, modifiers: .command, hasUndoHistory: true, zKeyCode: 13, fKeyCode: 15) == nil,
        "Revolver KeyRouter: old QWERTY keyCode 6 is NOT hijacked on non-QWERTY layout"
    )
    v.check(
        RevolverKeyRouter.route(keyCode: 15, modifiers: .command, hasUndoHistory: false, zKeyCode: 13, fKeyCode: 15) == .openFullStage,
        "Revolver KeyRouter: non-QWERTY layout-resolved fKeyCode triggers .openFullStage"
    )
    v.check(
        RevolverKeyRouter.route(keyCode: 123, modifiers: [], hasUndoHistory: true) == nil &&
        RevolverKeyRouter.route(keyCode: 124, modifiers: [], hasUndoHistory: true) == nil,
        "Revolver KeyRouter: Left/Right arrows pass through untouched for live caret nudging"
    )
    v.check(
        RevolverKeyRouter.route(keyCode: 25, modifiers: .command, hasUndoHistory: false) == .quickJumpAndCommit(index: 8),
        "Revolver KeyRouter: ⌘9 maps to quickJumpAndCommit(index: 8)"
    )
    v.check(
        RevolverKeyRouter.route(keyCode: 49, modifiers: .option, hasUndoHistory: false) == .toggleQuickMorph,
        "Revolver KeyRouter: ⌥Space maps to .toggleQuickMorph"
    )

    // Phase 2B: Precision Scroll & Momentum Inertia Protection
    v.check(
        RevolverScrollPolicy.shouldIgnoreResidualMomentum(isMomentumPhase: true, isActiveGesturePhase: false, elapsedSinceShow: 0.05) == true,
        "Revolver ScrollPolicy: rejects residual momentum-only inertia immediately after opening"
    )
    v.check(
        RevolverScrollPolicy.shouldIgnoreResidualMomentum(isMomentumPhase: false, isActiveGesturePhase: true, elapsedSinceShow: 0.05) == false,
        "Revolver ScrollPolicy: allows active finger scroll immediately after opening"
    )
    v.check(
        RevolverScrollPolicy.shouldArmCommandReleaseCommit(isCommandHeld: true, isMomentumPhase: true, elapsedSinceShow: 0.50, didStepChamber: true) == false,
        "Revolver ScrollPolicy: momentum scroll NEVER arms release-⌘ auto-paste"
    )
    v.check(
        RevolverScrollPolicy.shouldArmCommandReleaseCommit(isCommandHeld: true, isMomentumPhase: false, elapsedSinceShow: 0.06, didStepChamber: true) == false,
        "Revolver ScrollPolicy: sub-120ms opening jitter NEVER arms release-⌘ auto-paste"
    )
    v.check(
        RevolverScrollPolicy.shouldArmCommandReleaseCommit(isCommandHeld: true, isMomentumPhase: false, elapsedSinceShow: 0.30, didStepChamber: false) == false,
        "Revolver ScrollPolicy: micro-scroll without crossing a chamber NEVER arms release-⌘ auto-paste"
    )
    v.check(
        RevolverScrollPolicy.shouldArmCommandReleaseCommit(isCommandHeld: true, isMomentumPhase: false, elapsedSinceShow: 0.30, didStepChamber: true) == true,
        "Revolver ScrollPolicy: deliberate active Command-scrub crossing a chamber arms release-⌘ auto-paste"
    )

    // Phase 3A: CaretAnchorResolver v2 — Screen Bounds Validation & Exact vs Estimated Caret
    let primaryScreen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let leftSecondaryScreen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
    let screens = [primaryScreen, leftSecondaryScreen]
    v.check(
        CaretAnchorResolver.isAppKitRectOnAnyScreen(CGRect(x: 400, y: 500, width: 2, height: 18), screenFrames: screens) == true,
        "CaretAnchor v2: valid caret on primary display accepted"
    )
    v.check(
        CaretAnchorResolver.isAppKitRectOnAnyScreen(CGRect(x: -800, y: 400, width: 2, height: 18), screenFrames: screens) == true,
        "CaretAnchor v2: valid caret on negative-origin secondary display accepted"
    )
    v.check(
        CaretAnchorResolver.isAppKitRectOnAnyScreen(CGRect(x: -9999, y: -9999, width: 2, height: 18), screenFrames: screens) == false,
        "CaretAnchor v2: off-screen Electron/Chrome DOM garbage (-9999) rejected"
    )
    v.check(
        CaretAnchorResolver.isAppKitRectOnAnyScreen(CGRect(x: 200, y: 200, width: 2, height: 5000), screenFrames: screens) == false,
        "CaretAnchor v2: giant viewport-height garbage rect rejected"
    )
    v.check(
        CaretAnchorResolver.isAppKitRectOnAnyScreen(CGRect(x: CGFloat.nan, y: 200, width: 2, height: 18), screenFrames: screens) == false,
        "CaretAnchor v2: NaN coordinate rect rejected"
    )
    let exactAnchor = CaretAnchorResult(anchorPoint: CGPoint(x: 100, y: 100), source: .accessibilityCaret)
    let estimatedAnchor = CaretAnchorResult(anchorPoint: CGPoint(x: 100, y: 100), source: .estimatedCaret)
    v.check(exactAnchor.isExactCaret == true && estimatedAnchor.isExactCaret == false, "CaretAnchor v2: distinguishes exact .accessibilityCaret from heuristic .estimatedCaret")

    // Phase 3B: RevolverLifecyclePolicy — App Activation Auto-Dismiss
    v.check(
        RevolverLifecyclePolicy.shouldDismissOnAppActivation(activatedPID: 100, ownPID: 100, targetPID: 200, elapsedSinceShow: 1.0) == false,
        "Revolver Lifecycle: activating PasteArc itself (local key fallback) does NOT dismiss"
    )
    v.check(
        RevolverLifecyclePolicy.shouldDismissOnAppActivation(activatedPID: 200, ownPID: 100, targetPID: 200, elapsedSinceShow: 1.0) == false,
        "Revolver Lifecycle: activating the anchored target app does NOT dismiss"
    )
    v.check(
        RevolverLifecyclePolicy.shouldDismissOnAppActivation(activatedPID: 300, ownPID: 100, targetPID: 200, elapsedSinceShow: 0.05) == false,
        "Revolver Lifecycle: activation jitter inside 150ms opening grace does NOT dismiss"
    )
    v.check(
        RevolverLifecyclePolicy.shouldDismissOnAppActivation(activatedPID: 300, ownPID: 100, targetPID: 200, elapsedSinceShow: 0.50) == true,
        "Revolver Lifecycle: switching to an unrelated app cleanly dismisses Revolver"
    )

    // Phase 4: Gentlemanly Outer-Lip Inline Text-Box Hook Policy & Geometry
    let normalField = InlineTextHookContext(
        bundleIdentifier: "com.apple.Notes",
        role: "AXTextArea",
        subrole: nil,
        isEditable: true,
        isSecureInputEnabled: false,
        textLength: 14,
        elementFrame: CGRect(x: 200, y: 400, width: 420, height: 120),
        isRTL: false,
        screenFrames: screens
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: normalField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == true,
        "InlineHook Policy: eligible text field shows in Smart mode"
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .emptyFieldsOnly, context: normalField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == false,
        "InlineHook Policy: non-empty field hidden in Empty Fields Only mode"
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .off, context: normalField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == false,
        "InlineHook Policy: hidden when mode is Off"
    )
    let passwordField = InlineTextHookContext(
        bundleIdentifier: "com.apple.Safari", role: "AXTextField", subrole: "AXSecureTextField",
        isEditable: true, isSecureInputEnabled: false, textLength: 0,
        elementFrame: CGRect(x: 200, y: 400, width: 260, height: 32), isRTL: false, screenFrames: screens
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: passwordField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == false,
        "InlineHook Policy: AXSecureTextField password input is strictly rejected"
    )
    let terminalField = InlineTextHookContext(
        bundleIdentifier: "com.googlecode.iterm2", role: "AXTextArea", subrole: nil,
        isEditable: true, isSecureInputEnabled: false, textLength: 0,
        elementFrame: CGRect(x: 200, y: 400, width: 600, height: 400), isRTL: false, screenFrames: screens
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: terminalField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == false,
        "InlineHook Policy: Terminal/iTerm2 is excluded by default"
    )
    let tinyField = InlineTextHookContext(
        bundleIdentifier: "com.apple.Notes", role: "AXTextField", subrole: nil,
        isEditable: true, isSecureInputEnabled: false, textLength: 0,
        elementFrame: CGRect(x: 200, y: 400, width: 60, height: 16), isRTL: false, screenFrames: screens
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: tinyField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == false,
        "InlineHook Policy: tiny field (< 90x18pt) is rejected"
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: normalField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: ["com.apple.Notes"], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == false,
        "InlineHook Policy: per-app muted bundleID is suppressed"
    )
    let readOnlyTextArea = InlineTextHookContext(
        bundleIdentifier: "com.apple.mail", role: "AXTextArea", subrole: nil,
        isEditable: false, isSecureInputEnabled: false, textLength: 120,
        elementFrame: CGRect(x: 200, y: 400, width: 520, height: 320), isRTL: false, screenFrames: screens
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: readOnlyTextArea, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == false,
        "InlineHook Policy: read-only AXTextArea (isEditable == false) is strictly rejected"
    )
    let securityAgentField = InlineTextHookContext(
        bundleIdentifier: "com.apple.SecurityAgent", role: "AXTextField", subrole: nil,
        isEditable: true, isSecureInputEnabled: false, textLength: 0,
        elementFrame: CGRect(x: 200, y: 400, width: 280, height: 32), isRTL: false, screenFrames: screens
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: securityAgentField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == false,
        "InlineHook Policy: macOS SecurityAgent auth prompts are excluded by default"
    )
    let controlCenterField = InlineTextHookContext(
        bundleIdentifier: "com.apple.controlcenter", role: "AXTextField", subrole: nil,
        isEditable: true, isSecureInputEnabled: false, textLength: 0,
        elementFrame: CGRect(x: 200, y: 400, width: 280, height: 32), isRTL: false, screenFrames: screens
    )
    v.check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart, context: controlCenterField, privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [], hasClips: true, isAnyPasteArcSurfaceVisible: false
        ) == false,
        "InlineHook Policy: macOS system chrome (Control Center/Dock/Notification Center) is excluded by default"
    )

    // Outer-Lip placement: LTR trailing bottom outer lip, RTL leading bottom outer lip, and top flip near screen bottom
    let ltrPlacement = InlineTextHookPolicy.computeOuterLipPlacement(
        elementFrame: CGRect(x: 200, y: 400, width: 400, height: 80),
        isRTL: false,
        notchSize: CGSize(width: 96, height: 34),
        visibleFrame: primaryScreen
    )
    v.check(
        ltrPlacement.dockEdge == .bottomOuterLip && ltrPlacement.origin.y < 400 && ltrPlacement.origin.x > 450,
        "InlineHook Geometry: LTR notch sits strictly on trailing bottom outer lip (zero inner collision)"
    )
    let rtlPlacement = InlineTextHookPolicy.computeOuterLipPlacement(
        elementFrame: CGRect(x: 200, y: 400, width: 400, height: 80),
        isRTL: true,
        notchSize: CGSize(width: 96, height: 34),
        visibleFrame: primaryScreen
    )
    v.check(
        rtlPlacement.dockEdge == .bottomOuterLip && rtlPlacement.origin.x >= 200 && rtlPlacement.origin.x < 240,
        "InlineHook Geometry: RTL notch sits strictly on leading bottom outer lip"
    )
    let bottomEdgeFlip = InlineTextHookPolicy.computeOuterLipPlacement(
        elementFrame: CGRect(x: 200, y: 12, width: 400, height: 44),
        isRTL: false,
        notchSize: CGSize(width: 96, height: 34),
        visibleFrame: primaryScreen
    )
    v.check(
        bottomEdgeFlip.dockEdge == .topOuterLip && bottomEdgeFlip.origin.y > 56,
        "InlineHook Geometry: flips cleanly to top outer lip when text box is near bottom of display"
    )

    print("✅ Suite 8 (Revolver Reliability — All 4 Phases: StateMachine, KeyRouter, ScrollPolicy, CaretAnchor v2, Lifecycle & InlineHook): PASS")
}

// MARK: - Suite 9: Global / World-Language Core (ICU Normalization, CJK/Thai FTS5, BiDi UAX #9, Locale Casing & International Vault)
@MainActor
private func runWorldLanguageCoreSuite(_ v: Verifier) async throws {
    // 9A: Universal ICU Normalization (NFD==NFC, European ligatures, CJK fullwidth, world decimal digits, Hebrew niqqud)
    let frenchNFD = "cafe\u{0301}" // decomposed APFS form
    let frenchNFC = "café"
    v.check(SearchTextNormalizer.normalize(frenchNFD) == "cafe", "WorldLang: NFD French accent normalizes cleanly")
    v.check(SearchTextNormalizer.normalize(frenchNFD) == SearchTextNormalizer.normalize(frenchNFC), "WorldLang: NFD and NFC normalize identically")
    v.check(SearchTextNormalizer.normalize("Straße") == "strasse", "WorldLang: German ß folds to ss")
    v.check(SearchTextNormalizer.normalize("Łódź") == "lodz", "WorldLang: Polish ł folds to l")
    v.check(SearchTextNormalizer.normalize("ＡＢＣ１２３") == "abc123", "WorldLang: CJK fullwidth Latin & digits fold to ASCII")
    v.check(SearchTextNormalizer.normalizeDigitsToASCII("۰۱۲۳ ٠١٢٣ ०१२३ ๐๑๒๓ ０１２３") == "0123 0123 0123 0123 0123", "WorldLang: Persian, Arabic, Devanagari, Thai, and Fullwidth digits unify to ASCII")
    v.check(SearchTextNormalizer.normalize("שָׁלוֹם") == "שלום", "WorldLang: Hebrew niqqud strips cleanly")

    // 9B: CJK & Thai FTS5 Indexing + Live SQLite Search
    let dir = try makeTempDir("world-fts")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteFTS5ClipStore(databaseURL: dir.appendingPathComponent("world.sqlite"))
    let jpClip = ClipItem(contentHash: "jp-1", kind: .plainText, plainTextPreview: "東京都渋谷区で美味しいラーメンを食べた")
    let thClip = ClipItem(contentHash: "th-1", kind: .plainText, plainTextPreview: "กรุงเทพมหานครเป็นเมืองหลวงของประเทศไทย")
    let deClip = ClipItem(contentHash: "de-1", kind: .plainText, plainTextPreview: "Friedrichstraße 42, Berlin")
    try await store.save(jpClip)
    try await store.save(thClip)
    try await store.save(deClip)

    let jpFound = try await store.fetch(matching: ClipQuery(searchText: "渋谷", limit: 10))
    let thFound = try await store.fetch(matching: ClipQuery(searchText: "ประเทศไทย", limit: 10))
    let deFound = try await store.fetch(matching: ClipQuery(searchText: "friedrichstrasse", limit: 10))
    v.check(jpFound.map(\.id) == [jpClip.id], "WorldLang FTS5: Japanese substring/word search matches via NLTokenizer")
    v.check(thFound.map(\.id) == [thClip.id], "WorldLang FTS5: Thai unsegmented word search matches")
    v.check(deFound.map(\.id) == [deClip.id], "WorldLang FTS5: German strasse matches Straße")

    // 9C: Script-Aware Word Count & CJK-Safe PDF Line Unwrap & Locale-Aware Casing
    let analyzer = DefaultContentAnalyzer()
    let jpReport = analyzer.inspect("東京都渋谷区で美味しいラーメンを食べました。")
    v.check(jpReport.wordCount >= 4, "WorldLang WordCount: Japanese sentence counts >= 4 words (got \(jpReport.wordCount))")
    let cjkWrapped = "東京都渋谷区で\n美味しいラーメンを\n食べました。"
    let cjkUnwrapped = analyzer.apply(.unwrapPDFLines, to: cjkWrapped)
    v.check(cjkUnwrapped == "東京都渋谷区で美味しいラーメンを食べました。", "WorldLang PDF Unwrap: CJK lines join without spurious ASCII spaces")
    let turkishUpper = analyzer.apply(.uppercase, to: "istanbul güzel bir şehirdir")
    v.check(turkishUpper.hasPrefix("İSTANBUL"), "WorldLang Casing: Turkish dotted i uppercases to İ (got \(turkishUpper))")

    // 9D: UAX #9 BiDi Direction Detection across World Scripts
    v.check(SearchTextNormalizer.prefersRightToLeft("שלום עולם") == true, "WorldLang BiDi: Hebrew detected as RTL")
    v.check(SearchTextNormalizer.prefersRightToLeft("سلام دنیای زیبا") == true, "WorldLang BiDi: Persian detected as RTL")
    v.check(SearchTextNormalizer.prefersRightToLeft("Привет мир سلام") == false, "WorldLang BiDi: Russian text with 1 Persian word stays LTR")
    v.check(SearchTextNormalizer.prefersRightToLeft("東京都渋谷区 سلام") == false, "WorldLang BiDi: Japanese text with 1 Persian word stays LTR")
    v.check(SearchTextNormalizer.prefersRightToLeft("Bonjour les amis café مرحبا") == false, "WorldLang BiDi: French text with 1 Arabic word stays LTR")

    // 9E: International SecretPatternDetector (Non-Latin OTP/Card, Thai Buddhist Year, IBAN Mod-97)
    let detector = SecretPatternDetector()
    v.check(detector.detectSecretReason(in: "۴۸۲۹۱۹") == "One-Time Code", "WorldLang Vault: Persian-digit 6-digit OTP detected")
    v.check(detector.detectSecretReason(in: "२५६९१२") == nil, "WorldLang Vault: Thai/Devanagari Buddhist-era YYYYMM (256912) not misflagged as OTP")
    v.check(detector.detectSecretReason(in: "۴۱۱۱ ۱۱۱۱ ۱۱۱۱ ۱۱۱۱") == "Payment Card", "WorldLang Vault: Persian-digit Luhn payment card detected")
    v.check(detector.detectSecretReason(in: "DE89 3704 0044 0532 0130 00") == "Bank IBAN", "WorldLang Vault: Valid German IBAN detected via ISO 7064 Mod-97")
    v.check(detector.detectSecretReason(in: "DE00 3704 0044 0532 0130 00") == nil, "WorldLang Vault: Invalid IBAN checksum rejected")

    // 9F: Audit Edge Cases (lang: aliases, CJK fullwidth code punctuation, Sound Volume & Haptic Strength)
    let faAlias = SearchTextNormalizer.extractLanguageFilter(from: "lang:persian سلام")
    let zhAlias = SearchTextNormalizer.extractLanguageFilter(from: "lang:chinese 東京")
    let deAlias = SearchTextNormalizer.extractLanguageFilter(from: "lang:german berlin")
    let esAlias = SearchTextNormalizer.extractLanguageFilter(from: "lang:spanish hola")
    v.check(faAlias.languageCode == "fa" && faAlias.remainingQuery == "سلام", "Audit: lang:persian resolves to fa")
    v.check(zhAlias.languageCode == "zh" && zhAlias.remainingQuery == "東京", "Audit: lang:chinese resolves to zh")
    v.check(deAlias.languageCode == "de" && deAlias.remainingQuery == "berlin", "Audit: lang:german resolves to de")
    v.check(esAlias.languageCode == "es" && esAlias.remainingQuery == "hola", "Audit: lang:spanish resolves to es")

    let cleanedFullwidthCode = analyzer.apply(.cleanCodePunctuation, to: "print（“hello”）；")
    v.check(cleanedFullwidthCode == "print(\"hello\");", "Audit: cleanCodePunctuation folds CJK fullwidth parens/semicolon and smart quotes to ASCII")

    RevolverSoundEngine.shared.volumeScale = 0.5
    v.check(RevolverSoundEngine.shared.volumeScale == 0.5, "Sensory: RevolverSoundEngine supports fractional volumeScale")
    RevolverSoundEngine.shared.volumeScale = 1.0

    HapticDetentEngine.strength = .off
    v.check(HapticDetentEngine.isEnabled == false, "Sensory: HapticDetentEngine .off disables isEnabled")
    HapticDetentEngine.strength = .subtle
    v.check(HapticDetentEngine.isEnabled == true && HapticDetentEngine.strength == .subtle, "Sensory: HapticDetentEngine .subtle keeps isEnabled true")
    HapticDetentEngine.strength = .full
    v.check(HapticDetentEngine.strength == .full, "Sensory: HapticDetentEngine .full restores full detents")

    // 9G: Search Bar Phase 1 Regression Tests (SQL LIKE wildcard escaping, punctuation-only queries, sourceAppName SQL filter & InMemory parity)
    let percentClip = ClipItem(contentHash: "sb-pct", kind: .plainText, plainTextPreview: "Discount 50% off today", sourceAppName: "Safari")
    let underscoreClip = ClipItem(contentHash: "sb-us", kind: .code, plainTextPreview: "let user_id = 42", sourceAppName: "Xcode")
    let decoyCodeClip = ClipItem(contentHash: "sb-decoy", kind: .code, plainTextPreview: "let userXid = 42", sourceAppName: "Xcode")
    let punctClip = ClipItem(contentHash: "sb-punct", kind: .plainText, plainTextPreview: "custom://docs---v1", sourceAppName: "Safari")
    try await store.save(percentClip)
    try await store.save(underscoreClip)
    try await store.save(decoyCodeClip)
    try await store.save(punctClip)

    let pctHits = try await store.fetch(matching: ClipQuery(searchText: "%", limit: 20))
    v.check(pctHits.map(\.id) == [percentClip.id], "SearchBar Phase 1: '%' wildcard is escaped in SQL LIKE (returns only clips containing '%')")

    let usHits = try await store.fetch(matching: ClipQuery(searchText: "user_id", limit: 20))
    v.check(usHits.contains(where: { $0.id == underscoreClip.id }) && !usHits.contains(where: { $0.id == decoyCodeClip.id }), "SearchBar Phase 1: '_' wildcard is escaped in SQL LIKE ('user_id' does not match 'userXid')")

    let punctHits = try await store.fetch(matching: ClipQuery(searchText: "://", limit: 20))
    v.check(punctHits.map(\.id) == [punctClip.id], "SearchBar Phase 1: punctuation-only query '://' executes safely without FTS5 syntax failure")

    let dashHits = try await store.fetch(matching: ClipQuery(searchText: "---", limit: 20))
    v.check(dashHits.map(\.id) == [punctClip.id], "SearchBar Phase 1: punctuation-only query '---' executes safely without FTS5 syntax failure")

    let appFilteredHits = try await store.fetch(matching: ClipQuery(searchText: "42", sourceAppName: "Xcode", limit: 20))
    v.check(appFilteredHits.count == 2 && appFilteredHits.allSatisfy { $0.sourceAppName == "Xcode" }, "SearchBar Phase 1: SQLite filters sourceAppName directly inside SQL query")

    let safariFilteredHits = try await store.fetch(matching: ClipQuery(searchText: "42", sourceAppName: "Safari", limit: 20))
    v.check(safariFilteredHits.isEmpty, "SearchBar Phase 1: SQLite sourceAppName filter excludes non-matching apps before LIMIT")

    let memStore = InMemoryClipStore(seedItems: [
        ClipItem(contentHash: "mem-fa", kind: .plainText, plainTextPreview: "كتاب می‌خواهم", sourceAppName: "Notes"),
        ClipItem(contentHash: "mem-en", kind: .plainText, plainTextPreview: "Notebook", sourceAppName: "Safari")
    ])
    let memFaHits = try await memStore.fetch(matching: ClipQuery(searchText: "کتاب میخواهم", sourceAppName: "Notes", limit: 10))
    v.check(memFaHits.count == 1 && memFaHits.first?.sourceAppName == "Notes", "SearchBar Phase 1: InMemoryClipStore supports Persian/Arabic normalization, ZWNJ & sourceAppName filter")

    // 9H: Multilingual Fuzzy Search Engine (Phase 2 — Damerau-Levenshtein, Multi-Token, Keyboard Layout, CJK/Kana & Zero Cross-Paragraph FP)
    let faSupportClip = ClipItem(contentHash: "fz-fa1", kind: .plainText, plainTextPreview: "گزارش پشتیبانی برنامه هفتگی")
    let faHelloClip = ClipItem(contentHash: "fz-fa2", kind: .plainText, plainTextPreview: "سلام دوست عزیز")
    let enAnimClip = ClipItem(contentHash: "fz-en1", kind: .code, plainTextPreview: "SwiftUI animation spring physics")
    let enHelloClip = ClipItem(contentHash: "fz-en2", kind: .plainText, plainTextPreview: "hello world clipboard")
    let zhTradClip = ClipItem(contentHash: "fz-zh", kind: .plainText, plainTextPreview: "我的電腦系統運作正常")
    let jpKanaClip = ClipItem(contentHash: "fz-jp", kind: .plainText, plainTextPreview: "美味しいラーメンを食べた")
    let ruClip = ClipItem(contentHash: "fz-ru", kind: .plainText, plainTextPreview: "Москва столица России")
    let longDecoyClip = ClipItem(contentHash: "fz-decoy", kind: .plainText, plainTextPreview: "alpha paragraph one, beta paragraph two, charlie paragraph three, delta paragraph four")

    let fuzzyPool = [faSupportClip, faHelloClip, enAnimClip, enHelloClip, zhTradClip, jpKanaClip, ruClip, longDecoyClip]

    // Persian: substitution (پشتیبابی -> پشتیبانی), deletion (برنمه -> برنامه), insertion (برناامه -> برنامه), transposition (سالم -> سلام)
    v.check(FuzzySearchEngine.rankMatches(query: "پشتیبابی", in: fuzzyPool).first?.id == faSupportClip.id, "Fuzzy Phase 2: Persian substitution typo matches پشتیبانی")
    v.check(FuzzySearchEngine.rankMatches(query: "برنمه", in: fuzzyPool).first?.id == faSupportClip.id, "Fuzzy Phase 2: Persian deletion typo matches برنامه")
    v.check(FuzzySearchEngine.rankMatches(query: "برناامه", in: fuzzyPool).first?.id == faSupportClip.id, "Fuzzy Phase 2: Persian insertion typo matches برنامه")
    v.check(FuzzySearchEngine.rankMatches(query: "سالم", in: fuzzyPool).first?.id == faHelloClip.id, "Fuzzy Phase 2: Persian adjacent transposition matches سلام")

    // Multi-token English + Persian typos
    v.check(FuzzySearchEngine.rankMatches(query: "swiftui animtion", in: fuzzyPool).first?.id == enAnimClip.id, "Fuzzy Phase 2: Multi-token English typo matches SwiftUI animation")
    v.check(FuzzySearchEngine.rankMatches(query: "گزارش پشتیبابی", in: fuzzyPool).first?.id == faSupportClip.id, "Fuzzy Phase 2: Multi-token Persian typo matches گزارش پشتیبانی")

    // Bidirectional Persian <-> English keyboard layout fallback
    v.check(FuzzySearchEngine.rankMatches(query: "sghl", in: fuzzyPool).first?.id == faHelloClip.id, "Fuzzy Phase 2: English-layout 'sghl' matches Persian 'سلام'")
    v.check(FuzzySearchEngine.rankMatches(query: "اثممخ", in: fuzzyPool).first?.id == enHelloClip.id, "Fuzzy Phase 2: Persian-layout 'اثممخ' matches English 'hello'")

    // CJK Traditional <-> Simplified & Japanese Katakana <-> Hiragana
    v.check(SearchTextNormalizer.normalize("電腦") == SearchTextNormalizer.normalize("电脑"), "Fuzzy Phase 2: Traditional & Simplified Chinese normalize identically")
    v.check(FuzzySearchEngine.rankMatches(query: "电脑", in: fuzzyPool).first?.id == zhTradClip.id, "Fuzzy Phase 2: Simplified Chinese '电脑' matches Traditional '電腦'")
    v.check(SearchTextNormalizer.normalize("ラーメン") == SearchTextNormalizer.normalize("らーめん"), "Fuzzy Phase 2: Japanese Katakana & Hiragana normalize identically")
    v.check(FuzzySearchEngine.rankMatches(query: "らーめん", in: fuzzyPool).first?.id == jpKanaClip.id, "Fuzzy Phase 2: Hiragana 'らーめん' matches Katakana 'ラーメン'")

    // Cyrillic transposition typo (мсоква -> Москва)
    v.check(FuzzySearchEngine.rankMatches(query: "мсоква", in: fuzzyPool).first?.id == ruClip.id, "Fuzzy Phase 2: Cyrillic transposition typo 'мсоква' matches 'Москва'")

    // Zero cross-paragraph subsequence false positive ("abcd" must NOT match alpha..beta..charlie..delta)
    let fpHits = FuzzySearchEngine.rankMatches(query: "abcd", in: [longDecoyClip])
    v.check(fpHits.isEmpty, "Fuzzy Phase 2: eliminates cross-paragraph subsequence false positives ('abcd' does not match distant words)")

    // Real-world latency benchmark across 1,500 clips
    var benchPool: [ClipItem] = []
    benchPool.reserveCapacity(1500)
    for i in 0..<1500 {
        benchPool.append(ClipItem(
            contentHash: "fz-bench-\(i)",
            kind: .plainText,
            plainTextPreview: i == 750 ? "پشتیبانی برنامه PasteArc animation spring" : "Sample clipboard note number \(i) with ordinary project text and metadata"
        ))
    }
    let fzStart = CFAbsoluteTimeGetCurrent()
    let benchHits = FuzzySearchEngine.rankMatches(query: "پشتیبابی animtion", in: benchPool, maxResults: 30)
    let fzMs = (CFAbsoluteTimeGetCurrent() - fzStart) * 1000.0
    v.check(benchHits.first?.contentHash == "fz-bench-750", "Fuzzy Phase 2 Benchmark: finds exact bilingual multi-token typo needle in 1,500 clips")
    v.check(fzMs < 250.0, "Fuzzy Phase 2 Benchmark: 1,500-clip bilingual fuzzy scan completed in \(String(format: "%.2f", fzMs)) ms (< 250ms budget)")
    print("  [9H] Multilingual Fuzzy Scan (1,500 clips, bilingual multi-token typo): \(String(format: "%.2f", fzMs)) ms")

    print("✅ Suite 9 (Global / World-Language Core + Audit Edge Cases + Sensory Controls + Fuzzy Phase 2): PASS")
}

// MARK: - Suite 16: Pin to Air (AirClipManagerCore — Lifecycle, Capacity Eviction, Opacity, Ghost & Option-Peek)
@MainActor
private func runPinToAirReliabilitySuite(_ v: Verifier) {
    let manager = AirClipManagerCore()
    var cfg = AirClipConfiguration()
    cfg.defaultOpacity = 0.92
    cfg.ghostModeOpacity = 0.45
    cfg.maxConcurrentClips = 2

    let clip1 = ClipItem(contentHash: "air-1", kind: .plainText, plainTextPreview: "First floating note")
    let clip2 = ClipItem(contentHash: "air-2", kind: .code, plainTextPreview: "let x = 42")
    let clip3 = ClipItem(contentHash: "air-3", kind: .url, plainTextPreview: "https://apple.com")

    let res1 = manager.pin(item: clip1, fullText: "First floating note full", config: cfg)
    v.check(res1.isNew && res1.evictedID == nil && manager.activeCount == 1, "PinToAir: pins first clip cleanly")
    v.check(abs(res1.instance.opacity - 0.92) < 0.001, "PinToAir: initializes with defaultOpacity")

    // Collapse then re-pin same clip -> deduplicates, uncollapses, bumps attentionPulseCount
    _ = manager.toggleCollapse(id: res1.instance.id)
    v.check(res1.instance.isCollapsed == true, "PinToAir: toggleCollapse folds clip")
    let repin1 = manager.pin(item: clip1, config: cfg)
    v.check(!repin1.isNew && repin1.evictedID == nil && !repin1.instance.isCollapsed && repin1.instance.attentionPulseCount == 1, "PinToAir: re-pinning deduplicates, uncollapses, and pulses")

    // Capacity eviction (maxConcurrentClips = 2)
    let res2 = manager.pin(item: clip2, config: cfg)
    v.check(res2.isNew && res2.evictedID == nil && manager.activeCount == 2, "PinToAir: pins second clip up to limit")
    let res3 = manager.pin(item: clip3, config: cfg)
    v.check(res3.isNew && res3.evictedID == res1.instance.id && manager.activeCount == 2, "PinToAir: third clip evicts oldest (clip1) cleanly")

    // Scroll-to-Opacity clamping [0.20...1.0]
    manager.setOpacity(id: res2.instance.id, value: 0.05)
    v.check(abs(res2.instance.opacity - 0.20) < 0.001, "PinToAir: opacity clamps at 0.20 floor")
    manager.adjustOpacity(id: res2.instance.id, delta: 2.0)
    v.check(abs(res2.instance.opacity - 1.0) < 0.001, "PinToAir: opacity clamps at 1.0 ceiling")

    // Ghost Mode + Option-key Peek
    let ghostOn = manager.toggleGhost(id: res2.instance.id)
    v.check(ghostOn && manager.hasGhostClips && res2.instance.shouldIgnoreMouseEvents, "PinToAir: Ghost Mode enables click-through")
    v.check(abs(res2.instance.resolvedAlpha(ghostModeOpacity: cfg.ghostModeOpacity) - 0.45) < 0.001, "PinToAir: Ghost Mode caps visual alpha at ghostModeOpacity")

    manager.setOptionPeek(true)
    v.check(!res2.instance.shouldIgnoreMouseEvents && res2.instance.resolvedAlpha(ghostModeOpacity: cfg.ghostModeOpacity) >= 0.78, "PinToAir: Option-key peek temporarily restores interactivity & readability")
    manager.setOptionPeek(false)
    v.check(res2.instance.shouldIgnoreMouseEvents, "PinToAir: releasing Option restores Ghost click-through")

    // toggleAllGhost turns all to Ghost if any is interactive, then turns all interactive when all are Ghost
    let allOn = manager.toggleAllGhost()
    v.check(allOn && manager.allInGhostMode, "PinToAir: toggleAllGhost enables Ghost Mode across all active clips")
    let allOff = manager.toggleAllGhost()
    v.check(!allOff && !manager.hasGhostClips, "PinToAir: toggleAllGhost exits Ghost Mode when all clips are ghosted")

    let closedIDs = manager.unpinAll()
    v.check(closedIDs.count == 2 && manager.activeCount == 0 && !manager.hasGhostClips, "PinToAir: unpinAll clears all floating instances cleanly")
    print("✅ Suite 16 (Pin to Air — AirClipManagerCore Lifecycle, Eviction, Opacity, Ghost & Option-Peek): PASS")
}

// MARK: - Suite 17: Unified UX Upgrades (SmartPinboards, Timestamp Intelligence & Form-Fill Templates)
@MainActor
private func runUnifiedUXUpgradesSuite(_ v: Verifier) throws {
    let now = Date()
    let yesterday = Calendar.current.date(byAdding: .day, value: -2, to: now) ?? now.addingTimeInterval(-172_800)

    let todayLink = ClipItem(contentHash: "sp-link-today", kind: .url, plainTextPreview: "https://apple.com/macos", createdAt: now, lastUsedAt: now)
    let oldLink = ClipItem(contentHash: "sp-link-old", kind: .url, plainTextPreview: "https://swift.org", createdAt: yesterday, lastUsedAt: yesterday)
    let codeClip = ClipItem(contentHash: "sp-code", kind: .code, plainTextPreview: "swift build -c release", createdAt: now, lastUsedAt: now)
    let ocrClip = ClipItem(contentHash: "sp-ocr", kind: .image, plainTextPreview: "Screenshot", createdAt: now, lastUsedAt: now, ocrText: "Invoice #402")
    let doiClip = ClipItem(contentHash: "sp-doi", kind: .plainText, plainTextPreview: "See DOI 10.1038/s41586-020-2649-2 for full study", createdAt: now, lastUsedAt: now)
    let secretUrlClip = ClipItem(contentHash: "sp-secret-url", kind: .url, plainTextPreview: "https://token.internal/auth", createdAt: now, lastUsedAt: now, sensitivity: .sensitiveSecret)
    let secretCodeClip = ClipItem(contentHash: "sp-secret-code", kind: .code, plainTextPreview: "export API_KEY=sk_live_123", createdAt: now, lastUsedAt: now, sensitivity: .sensitiveSecret)

    v.check(SmartPinboard.todaysLinks.matches(todayLink, now: now) == true, "SmartPinboard: todaysLinks matches today's URL")
    v.check(SmartPinboard.todaysLinks.matches(oldLink, now: now) == false, "SmartPinboard: todaysLinks excludes older URL")
    v.check(SmartPinboard.codeAndCommands.matches(codeClip, now: now) == true, "SmartPinboard: codeAndCommands matches .code clip")
    v.check(SmartPinboard.imagesAndOCR.matches(ocrClip, now: now) == true, "SmartPinboard: imagesAndOCR matches image/OCR clip")
    v.check(SmartPinboard.citationsAndDOIs.matches(doiClip, now: now) == true, "SmartPinboard: citationsAndDOIs matches DOI clip")
    v.check(SmartPinboard.citationsAndDOIs.matches(todayLink, now: now) == false, "SmartPinboard: citationsAndDOIs rejects ordinary URL")
    v.check(SmartPinboard.allCases.allSatisfy { !$0.matches(secretUrlClip, now: now) && !$0.matches(secretCodeClip, now: now) }, "SmartPinboard: strictly excludes RAM-only sensitive secrets across all smart categories")

    let projCache = ClipProjectionCache()
    let smartKey = ClipProjectionKey(
        catalogRevision: 1, showRecentlyDeleted: false, selectedKind: nil,
        selectedSmartPinboard: .citationsAndDOIs,
        hasOCROnly: false, timeMachineMinutesBack: 0, searchText: "",
        sourceAppFilter: nil, groupingMode: .timeline, usageRevision: 0
    )
    let smartRes = projCache.resolve(key: smartKey, activeItems: [todayLink, oldLink, codeClip, ocrClip, doiClip], trashItems: [], timeMachineMinutesBack: 0) { _ in 0 }
    v.check(smartRes.displayed.map { $0.id } == [doiClip.id], "ClipProjectionCache: filters cleanly by selectedSmartPinboard")

    let analyzer = DefaultContentAnalyzer()
    let tsSec = DefaultContentAnalyzer.detectTimestamp(in: "1700000000", referenceDate: now)
    v.check(tsSec != nil && tsSec?.isMilliseconds == false && !(tsSec?.iso8601UTC.isEmpty ?? true), "Timestamp: detects 10-digit Unix Epoch seconds")
    let tsMs = DefaultContentAnalyzer.detectTimestamp(in: "1700000000000", referenceDate: now)
    v.check(tsMs != nil && tsMs?.isMilliseconds == true, "Timestamp: detects 13-digit Unix Epoch milliseconds")
    let tsISO = DefaultContentAnalyzer.detectTimestamp(in: "2026-05-01T14:30:00Z", referenceDate: now)
    v.check(tsISO != nil && tsISO?.iso8601UTC.contains("2026-05-01") == true, "Timestamp: detects ISO-8601 timestamp")
    let tsISOFrac = DefaultContentAnalyzer.detectTimestamp(in: "2026-05-01T14:30:00.125Z", referenceDate: now)
    v.check(tsISOFrac != nil && tsISOFrac?.iso8601UTC == tsISO?.iso8601UTC, "Timestamp: parses fractional ISO-8601 cleanly via reusable formatter pool")
    v.check(DefaultContentAnalyzer.detectTimestamp(in: "123456", referenceDate: now) == nil, "Timestamp: rejects short numeric IDs")
    v.check(DefaultContentAnalyzer.detectTimestamp(in: "09123456789", referenceDate: now) == nil, "Timestamp: rejects 11-digit phone numbers")
    v.check(DefaultContentAnalyzer.detectTimestamp(in: "9999999999", referenceDate: now) == nil, "Timestamp: rejects out-of-range 10-digit numbers (> 2100)")
    let inspectedTS = analyzer.inspect("1700000000")
    v.check(inspectedTS.detectedTimestamp != nil, "ContentLensReport: populates detectedTimestamp during inspect(_:)")

    let nameClip = ClipItem(contentHash: "ff-name", kind: .plainText, plainTextPreview: "Alex Rivera")
    let formPreset = SavedSequencePreset(
        name: "Clinic Registration",
        symbolName: "person.text.rectangle",
        steps: [SequenceStep(clip: nameClip, customLabel: "Name")],
        delimiter: .tab,
        alwaysPlainText: true,
        isFormFillTemplate: true
    )
    let encoded = try JSONEncoder().encode(formPreset)
    let decoded = try JSONDecoder().decode(SavedSequencePreset.self, from: encoded)
    v.check(decoded.isFormFillTemplate == true && decoded.name == "Clinic Registration", "FormFill Preset: round-trips isFormFillTemplate cleanly")

    let legacyJSON = "{\"id\":\"00000000-0000-0000-0000-000000000001\",\"name\":\"Legacy Seq\",\"symbolName\":\"list.number\",\"steps\":[],\"delimiter\":\"tab\",\"alwaysPlainText\":true,\"createdAt\":0}".data(using: .utf8)!
    let decodedLegacy = try JSONDecoder().decode(SavedSequencePreset.self, from: legacyJSON)
    v.check(decodedLegacy.isFormFillTemplate == false && decodedLegacy.name == "Legacy Seq", "FormFill Preset: backward-compatible with legacy JSON lacking isFormFillTemplate")
    v.check(FormFillStarterBlueprint.contactRegistration.starterFields.count == 4, "FormFill Blueprint: contactRegistration provides 4 structured fields")

    // Smart ClipMerger regression checks (reverse, multiline indent, bullet dedup, Persian comma, BiDi isolate, empty guard)
    v.check(ClipMerger.merge(["  ", "\n\t"], style: .newline).isEmpty, "ClipMerger: returns empty string for whitespace-only inputs")
    v.check(
        ClipMerger.merge(["First", "Second"], options: ClipMergeOptions(style: .newline, reverseOrder: true)) == "Second\nFirst",
        "ClipMerger: reverseOrder reverses clip sequence cleanly"
    )
    v.check(
        ClipMerger.merge(["- Already bulleted", "Line A\nLine B"], style: .bulletList) == "- Already bulleted\n- Line A\n  Line B",
        "ClipMerger: deduplicates redundant bullet prefix and indents multiline continuation lines"
    )
    v.check(
        ClipMerger.merge(["1. Step one", "2) Step two"], style: .numberedList) == "1. Step one\n2. Step two",
        "ClipMerger: strips redundant leading numbers before renumbering"
    )
    v.check(
        ClipMerger.merge(["سیب", "انار", "پرتقال"], style: .commaSeparated) == "سیب، انار، پرتقال",
        "ClipMerger: uses Persian comma (، ) for Persian/Arabic clips"
    )
    let mixedBiDi = ClipMerger.merge(["سلام", "SwiftUI"], style: .commaSeparated)
    v.check(
        mixedBiDi.contains("\u{2068}سلام\u{2069}") && mixedBiDi.contains("\u{2068}SwiftUI\u{2069}"),
        "ClipMerger: isolates mixed RTL/LTR inline segments with Unicode FSI/PDI"
    )
    v.check(
        ClipMerger.merge(["Hello", "World"], style: .spaceSeparated) == "Hello World",
        "ClipMerger: supports spaceSeparated inline join"
    )
    print("✅ Suite 17 (Unified UX Upgrades — SmartPinboards, Timestamp Intelligence, Form-Fill & Smart Merge): PASS")
}

// MARK: - Suite 18: Cross-Surface Arbitration, WindowRoleRegistry & GlobalInputArbiter Matrix
@MainActor
private func runCrossSurfaceArbitrationSuite(_ v: Verifier) {
    // 18A: GlobalInputArbiter — Ghost Air Option-Peek policy
    v.check(
        GlobalInputArbiter.shouldAllowGhostAirOptionPeek(flags: .option, isLeftMouseDown: false, isDragSessionActive: false) == true,
        "InputArbiter: bare Option while idle allows Ghost Air peek"
    )
    v.check(
        GlobalInputArbiter.shouldAllowGhostAirOptionPeek(flags: .option, isLeftMouseDown: true, isDragSessionActive: false) == false,
        "InputArbiter: Option while left mouse is down blocks Ghost Air peek"
    )
    v.check(
        GlobalInputArbiter.shouldAllowGhostAirOptionPeek(flags: .option, isLeftMouseDown: false, isDragSessionActive: true) == false,
        "InputArbiter: Option during active drag session blocks Ghost Air peek"
    )
    v.check(
        GlobalInputArbiter.shouldAllowGhostAirOptionPeek(flags: [.option, .command], isLeftMouseDown: false, isDragSessionActive: false) == false,
        "InputArbiter: Option+Command combo never triggers Ghost Air peek"
    )

    // 18B: GlobalInputArbiter — Shake Wheel Option Bloom policy
    v.check(
        GlobalInputArbiter.shouldAllowShakeWheelOptionBloom(optionHeld: true, wasOptionHeldLastTick: false, isInsideMainStage: false, isWheelVisible: false, isConfigEnabled: true) == true,
        "InputArbiter: fresh Option press outside Main Stage blooms Shake Wheel"
    )
    v.check(
        GlobalInputArbiter.shouldAllowShakeWheelOptionBloom(optionHeld: true, wasOptionHeldLastTick: false, isInsideMainStage: true, isWheelVisible: false, isConfigEnabled: true) == false,
        "InputArbiter: Option press inside Main Stage suppressed (preserves Option+Drop pinboard duplicate)"
    )
    v.check(
        GlobalInputArbiter.shouldAllowShakeWheelOptionBloom(optionHeld: true, wasOptionHeldLastTick: true, isInsideMainStage: false, isWheelVisible: false, isConfigEnabled: true) == false,
        "InputArbiter: sustained Option hold does not re-trigger bloom"
    )
    v.check(
        GlobalInputArbiter.shouldAllowShakeWheelOptionBloom(optionHeld: true, wasOptionHeldLastTick: false, isInsideMainStage: false, isWheelVisible: true, isConfigEnabled: true) == false,
        "InputArbiter: Option press suppressed when wheel is already visible"
    )
    v.check(
        GlobalInputArbiter.shouldAllowShakeWheelOptionBloom(optionHeld: true, wasOptionHeldLastTick: false, isInsideMainStage: false, isWheelVisible: false, isConfigEnabled: false) == false,
        "InputArbiter: Option press suppressed when Shake Wheel is disabled"
    )

    // 18C: GlobalInputArbiter — Tear-Off to Air policy
    v.check(
        GlobalInputArbiter.shouldAllowTearOffToAir(operationIsEmpty: true, tearOffEnabled: true, dragCount: 1, outsideStage: true, escapeKeyPressed: false, internalDropHandled: false, usedShakeWheel: false) == true,
        "InputArbiter: single outside empty drop allows Tear-Off to Air"
    )
    v.check(
        GlobalInputArbiter.shouldAllowTearOffToAir(operationIsEmpty: true, tearOffEnabled: true, dragCount: 1, outsideStage: true, escapeKeyPressed: true, internalDropHandled: false, usedShakeWheel: false) == false,
        "InputArbiter: Escape-cancelled drag blocks Tear-Off to Air"
    )
    v.check(
        GlobalInputArbiter.shouldAllowTearOffToAir(operationIsEmpty: true, tearOffEnabled: true, dragCount: 3, outsideStage: true, escapeKeyPressed: false, internalDropHandled: false, usedShakeWheel: false) == false,
        "InputArbiter: multi-item drag blocks Tear-Off to Air"
    )
    v.check(
        GlobalInputArbiter.shouldAllowTearOffToAir(operationIsEmpty: true, tearOffEnabled: true, dragCount: 1, outsideStage: false, escapeKeyPressed: false, internalDropHandled: false, usedShakeWheel: false) == false,
        "InputArbiter: drop inside Main Stage blocks Tear-Off to Air"
    )
    v.check(
        GlobalInputArbiter.shouldAllowTearOffToAir(operationIsEmpty: true, tearOffEnabled: true, dragCount: 1, outsideStage: true, escapeKeyPressed: false, internalDropHandled: false, usedShakeWheel: true) == false,
        "InputArbiter: Shake Wheel drag blocks accidental Tear-Off to Air"
    )

    // 18D: GlobalInputArbiter shared drag-session lifecycle
    GlobalInputArbiter.shared.beginDragSession()
    v.check(GlobalInputArbiter.shared.isDragSessionActive == true, "InputArbiter: beginDragSession sets isDragSessionActive")
    GlobalInputArbiter.shared.endDragSession()
    v.check(GlobalInputArbiter.shared.isDragSessionActive == false, "InputArbiter: endDragSession clears isDragSessionActive")

    // 18E: PasteArcWindowRegistry role-based drop-blocker semantics
    let stageWin = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
    let airWin = NSWindow(contentRect: NSRect(x: 600, y: 100, width: 260, height: 180), styleMask: [.borderless], backing: .buffered, defer: true)
    let registry = PasteArcWindowRegistry.shared
    registry.register(stageWin, role: .interactiveStage)
    registry.register(airWin, role: .ambientFloating)
    v.check(registry.role(for: stageWin) == .interactiveStage, "WindowRegistry: records .interactiveStage role")
    v.check(registry.role(for: airWin) == .ambientFloating, "WindowRegistry: records .ambientFloating role")
    v.check(registry.isPointInsideInteractiveDropBlocker(NSPoint(x: 700, y: 150)) == false, "WindowRegistry: .ambientFloating Air Clip never blocks drops")
    v.check(registry.isPointInsideInteractiveDropBlocker(NSPoint(x: 200, y: 200)) == false, "WindowRegistry: hidden .interactiveStage never blocks drops")
    registry.unregister(stageWin)
    registry.unregister(airWin)
    v.check(registry.role(for: stageWin) == nil && registry.role(for: airWin) == nil, "WindowRegistry: unregister removes entries cleanly")

    // 18F: Phase 3 Consolidation — CoordinatorEvents, @ObservationIgnored Hygiene, Coalesced Monitors & Complete WindowRegistry Coverage
    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let coordinatorEventsSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Coordinator/CoordinatorEvents.swift"), encoding: .utf8)) ?? ""
    v.check(
        coordinatorEventsSrc.contains("public struct CoordinatorEvents")
            && coordinatorEventsSrc.contains("public struct Catalog")
            && coordinatorEventsSrc.contains("public struct Stage")
            && coordinatorEventsSrc.contains("public struct AirClips")
            && coordinatorEventsSrc.contains("public struct Tools"),
        "Phase3: CoordinatorEvents defines Catalog, Stage, AirClips, and Tools domains"
    )

    let coordinatorSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Coordinator/AppCoordinator.swift"), encoding: .utf8)) ?? ""
    v.check(
        coordinatorSrc.contains("@ObservationIgnored public var events = CoordinatorEvents()"),
        "Phase3: AppCoordinator owns @ObservationIgnored events = CoordinatorEvents()"
    )
    let unignoredTasks = coordinatorSrc
        .split(separator: "\n", omittingEmptySubsequences: false)
        .filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.hasPrefix("var ") && trimmed.contains(": Task<Void, Never>?")
        }
    v.check(
        unignoredTasks.isEmpty,
        "Phase3: AppCoordinator has zero unignored internal Task handles (found \(unignoredTasks.count))"
    )
    v.check(
        coordinatorSrc.contains("@ObservationIgnored var visibleReloadGeneration: UInt64")
            && coordinatorSrc.contains("@ObservationIgnored var pasteDispatchGeneration: UInt64")
            && coordinatorSrc.contains("@ObservationIgnored public var shouldSuppressClipboardChangeCount:"),
        "Phase3: AppCoordinator marks generation counters and pasteboard suppression closure @ObservationIgnored"
    )

    let inlineHookSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Revolver/InlineTextFieldHookController.swift"), encoding: .utf8)) ?? ""
    v.check(
        inlineHookSrc.contains("ScopedEventMonitor.global(matching: [.keyDown, .scrollWheel])")
            && !inlineHookSrc.contains("typingFadeMonitor")
            && !inlineHookSrc.contains("scrollFadeMonitor"),
        "Phase3: InlineTextFieldHookController coalesces keyDown + scrollWheel into a single global activityFadeMonitor"
    )
    v.check(
        inlineHookSrc.contains("PasteArcWindowRegistry.shared.register(hud, role: .transientOverlay)"),
        "Phase3: InlineTextFieldHookController registers InlineTextHookPanel as .transientOverlay"
    )

    let registeredPanelFiles: [(path: String, role: String)] = [
        ("Sources/PasteArcApp/Features/MainStage/SpotlightPanel.swift", ".interactiveStage"),
        ("Sources/PasteArcApp/Features/Settings/SettingsWindowController.swift", ".interactiveStage"),
        ("Sources/PasteArcApp/Features/ShakeWheel/ShakeWheelStudioController.swift", ".interactiveStage"),
        ("Sources/PasteArcApp/Features/AirClips/AirClipPanelController.swift", ".ambientFloating"),
        ("Sources/PasteArcApp/Features/MainStage/FloatingPanelController+QueuePillAndMonitors.swift", ".ambientFloating"),
        ("Sources/PasteArcApp/Features/BurnCopy/BurnCopyController.swift", ".ambientFloating"),
        ("Sources/PasteArcApp/Features/FinderCut/FinderCutController.swift", ".ambientFloating"),
        ("Sources/PasteArcApp/Features/Revolver/InlineTextFieldHookController.swift", ".transientOverlay"),
        ("Sources/PasteArcApp/Features/Revolver/InlineGhostPanelController+Placement.swift", ".transientOverlay"),
        ("Sources/PasteArcApp/Features/ShakeWheel/RadialMorphPanelController+Overlays.swift", ".transientOverlay"),
        ("Sources/PasteArcApp/Features/MenuBar/MenuBarController.swift", ".transientOverlay")
    ]
    for entry in registeredPanelFiles {
        let src = (try? String(contentsOf: repoRoot.appendingPathComponent(entry.path), encoding: .utf8)) ?? ""
        v.check(
            src.contains("PasteArcWindowRegistry.shared.register(") && src.contains("role: \(entry.role)"),
            "Phase3: \(entry.path) registers panel in PasteArcWindowRegistry with role \(entry.role)"
        )
    }

    // 18G: Phase 4 — Auxiliary Window Z-Order Elevation (Quick Look, Update, Modal, Share), Unified Synthetic CGEvent Tagging, BurnCopy -> PasteboardCoordinator, PasteArcApp Wiring & NativeContextMenu RAII
    let elevatedFloor = PasteArcWindowRegistry.shared.elevatedAuxiliaryLevel()
    v.check(
        elevatedFloor.rawValue >= NSWindow.Level.statusBar.rawValue + 2,
        "Phase4: elevatedAuxiliaryLevel strictly exceeds .statusBar (got \(elevatedFloor.rawValue))"
    )
    v.check(
        PasteArcSyntheticEvent.tag == 0x5041_5243,
        "Phase4: PasteArcSyntheticEvent.tag is canonical 'PARC' (0x5041_5243)"
    )

    let quickLookSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PlatformServices/NativeQuickLookController.swift"), encoding: .utf8)) ?? ""
    v.check(
        quickLookSrc.contains("PasteArcWindowRegistry.shared.elevateAuxiliaryWindow(")
            && quickLookSrc.contains("updateScreenSharingProtection"),
        "Phase4: NativeQuickLookController elevates QLPreviewPanel above PasteArc surfaces & enforces Screen Sharing protection"
    )

    let updateSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/UpdateSheetView.swift"), encoding: .utf8)) ?? ""
    v.check(
        updateSrc.contains("PasteArcWindowRegistry.shared.elevateAuxiliaryWindow(")
            && updateSrc.contains("updateScreenSharingProtection")
            && updateSrc.contains("public var isVisible: Bool"),
        "Phase4: UpdateWindowController elevates above Main Stage, registers in PasteArcWindowRegistry & enforces Screen Sharing protection"
    )

    let modalHelperSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/App/ModalPresentationHelper.swift"), encoding: .utf8)) ?? ""
    v.check(
        modalHelperSrc.contains("PasteArcWindowRegistry.shared.elevateAuxiliaryWindow("),
        "Phase4: ModalPresentationHelper delegates dynamically to PasteArcWindowRegistry.elevateAuxiliaryWindow"
    )

    let shareHelperSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PlatformServices/NativeShareHelper.swift"), encoding: .utf8)) ?? ""
    v.check(
        shareHelperSrc.contains("PasteArcWindowRegistry.shared.interactiveWindow(containing:"),
        "Phase4: NativeShareHelper resolves topmost interactive PasteArc window under cursor"
    )

    let caretSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteDispatch/CaretAnchorResolver.swift"), encoding: .utf8)) ?? ""
    let ghostTyperSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteDispatch/GhostTyperEngine.swift"), encoding: .utf8)) ?? ""
    let burnCopySrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/BurnCopy/BurnCopyController.swift"), encoding: .utf8)) ?? ""
    let finderCutSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/FinderCut/FinderCutController.swift"), encoding: .utf8)) ?? ""
    v.check(
        caretSrc.contains("PasteArcSyntheticEvent.stamp(keyVDown)")
            && caretSrc.contains("PasteArcSyntheticEvent.stamp(keyZDown)")
            && ghostTyperSrc.contains("PasteArcSyntheticEvent.stamp(keyDown)")
            && burnCopySrc.contains("PasteArcSyntheticEvent.stamp(down)")
            && burnCopySrc.contains("!PasteArcSyntheticEvent.isPasteArcSynthetic(event.cgEvent)")
            && finderCutSrc.contains("syntheticEventTag: Int64 = PasteArcSyntheticEvent.tag"),
        "Phase4: All synthetic CGEvent emitters stamp PasteArcSyntheticEvent.tag and BurnCopy/FinderCut filter it"
    )
    v.check(
        burnCopySrc.contains("PasteboardCoordinator.shared.addTransientConcealedMarkers(")
            && burnCopySrc.contains("PasteboardCoordinator.shared.clear()")
            && !burnCopySrc.contains("NSPasteboard.general.clearContents()")
            && !burnCopySrc.contains("NSPasteboard.general.addTypes("),
        "Phase4: BurnCopyController routes all pasteboard mutations through PasteboardCoordinator"
    )

    let appSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/App/PasteArcApp.swift"), encoding: .utf8)) ?? ""
    v.check(
        appSrc.contains("let isAnyPasteArcSurfaceVisible:")
            && appSrc.contains("coord.pasteSequenceEnabled && coord.pasteAllSequenceTask != nil")
            && appSrc.contains("NativeMenuPresenter.onPanelCreated")
            && appSrc.contains("NativeQuickLookController.shared.updateScreenSharingProtection(hide)")
            && appSrc.contains("UpdateWindowController.shared.updateScreenSharingProtection(hide)"),
        "Phase4: PasteArcApp unifies surface visibility, fixes PasteSequence x FinderCut guard, registers menu panels & syncs Screen Sharing"
    )

    let menuSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/DesignSystem/NativeContextMenu.swift"), encoding: .utf8)) ?? ""
    v.check(
        menuSrc.contains("private final class MenuScopedEventMonitor")
            && menuSrc.contains("NativeMenuPresenter.onPanelCreated?(self)"),
        "Phase4: NativeContextMenu uses RAII MenuScopedEventMonitor and registers panels via onPanelCreated"
    )

    // 18H: Exhaustive 11-Section Settings Audit Regression Guards
    v.check(
        coordinatorSrc.contains("if !isCapturePaused {")
            && coordinatorSrc.contains("pauseAutoResumeTask?.cancel()")
            && coordinatorSrc.contains("pauseUntilDate = nil"),
        "SettingsAudit: toggling isCapturePaused OFF cancels timed-pause tasks & app-switch observers"
    )
    let lifecycleSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Coordinator/AppCoordinator+LifecycleAndStorage.swift"), encoding: .utf8)) ?? ""
    v.check(
        lifecycleSrc.contains("guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else")
            && lifecycleSrc.contains("if isStale,"),
        "SettingsAudit: restoreWatchedScreenshotsFolderIfBookmarked clears stale/missing folder state & refreshes stale bookmarks"
    )
    let settingsStoreSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/App/SettingsStore.swift"), encoding: .utf8)) ?? ""
    v.check(
        settingsStoreSrc.contains("PasteArcAutoCheckUpdates")
            && settingsStoreSrc.contains("PasteArcLastUpdateCheckTimestamp")
            && settingsStoreSrc.contains("PasteArcLastUpdateETag")
            && settingsStoreSrc.contains("PasteArcSkippedReleaseVersion"),
        "SettingsAudit: SettingsStore.resetAllPreferences clears all updater UserDefaults keys too"
    )
    let storageSectionSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsStorageSection.swift"), encoding: .utf8)) ?? ""
    v.check(
        !storageSectionSrc.contains("Your license stays intact"),
        "SettingsAudit: SettingsStorageSection has no stale commercial license copy"
    )
    let settingsSectionSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsSection.swift"), encoding: .utf8)) ?? ""
    v.check(
        !settingsSectionSrc.contains("\"license\", \"trial\"")
            && !settingsSectionSrc.contains("default views, and window density"),
        "SettingsAudit: SettingsSection search keywords & Appearance subtitle match current GPLv3 UI"
    )
    let backupSectionSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsBackupSection.swift"), encoding: .utf8)) ?? ""
    v.check(
        backupSectionSrc.contains(".onDisappear {")
            && backupSectionSrc.contains("state.backupPassphrase = \"\"")
            && backupSectionSrc.contains("state.confirmBackupPassphrase = \"\""),
        "SettingsAudit: SettingsBackupSection clears plaintext passphrases from memory on disappear"
    )
    let backupCoordSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Coordinator/AppCoordinator+Backup.swift"), encoding: .utf8)) ?? ""
    v.check(
        backupCoordSrc.contains("if spotlightIndexingEnabled")
            && backupCoordSrc.contains("SpotlightIndexManager.syncIndex("),
        "SettingsAudit: importEncryptedBackup syncs Spotlight index when enabled"
    )

    // 18I: Global Keyboard-Layout Fallback, Reset Preferences Only, FRE Polish, Content Lens & VoiceOver Pass
    let ruGreeting = ClipItem(contentHash: "kb-ru", kind: .plainText, plainTextPreview: "Привет мир")
    let heGreeting = ClipItem(contentHash: "kb-he", kind: .plainText, plainTextPreview: "שלום עולם")
    let arGreeting = ClipItem(contentHash: "kb-ar", kind: .plainText, plainTextPreview: "مرحبا بالعالم")
    let enGreeting = ClipItem(contentHash: "kb-en", kind: .plainText, plainTextPreview: "hello world")
    let kbPool = [ruGreeting, heGreeting, arGreeting, enGreeting]

    v.check(FuzzySearchEngine.rankMatches(query: "ghbdtn", in: kbPool).first?.id == ruGreeting.id, "GlobalSearch: Latin-layout 'ghbdtn' matches Russian 'Привет'")
    v.check(FuzzySearchEngine.rankMatches(query: "руддщ", in: kbPool).first?.id == enGreeting.id, "GlobalSearch: Russian-layout 'руддщ' matches English 'hello'")
    v.check(FuzzySearchEngine.rankMatches(query: "akuo", in: kbPool).first?.id == heGreeting.id, "GlobalSearch: Latin-layout 'akuo' matches Hebrew 'שלום'")
    v.check(FuzzySearchEngine.rankMatches(query: "יקךךם", in: kbPool).first?.id == enGreeting.id, "GlobalSearch: Hebrew-layout 'יקךךם' matches English 'hello'")
    v.check(FuzzySearchEngine.rankMatches(query: "lvpfh", in: kbPool).first?.id == arGreeting.id, "GlobalSearch: Latin-layout 'lvpfh' matches Arabic 'مرحبا'")
    v.check(FuzzySearchEngine.rankMatches(query: "ghbdtn", in: [enGreeting]).isEmpty, "GlobalSearch: wrong-layout fallback produces zero cross-script false positives on English-only clips")

    v.check(
        settingsStoreSrc.contains("public static func resetPreferencesKeepingDataAndStorage()")
            && settingsStoreSrc.contains("Key.customStoragePath.rawValue")
            && settingsStoreSrc.contains("Key.hasCompletedFeatureGuide.rawValue"),
        "ResetPreferencesOnly: SettingsStore preserves storage pointer & onboarding completion"
    )
    v.check(
        lifecycleSrc.contains("public func resetPreferencesOnly()")
            && lifecycleSrc.contains("pasteQueue.resetPreferencesToDefaults()")
            && storageSectionSrc.contains("Reset Preferences Only")
            && storageSectionSrc.contains("confirmingResetPreferences")
            && storageSectionSrc.contains("executeResetPreferencesOnly"),
        "ResetPreferencesOnly: AppCoordinator & SettingsStorageSection wire non-destructive inline preference reset"
    )

    let onboardingSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Onboarding/OnboardingView.swift"), encoding: .utf8)) ?? ""
    v.check(
        !onboardingSrc.contains("zero network calls")
            && onboardingSrc.contains("Launch PasteArc at login")
            && onboardingSrc.contains("refreshLaunchAtLoginStatus()"),
        "FRE: OnboardingView aligns offline copy with optional GitHub update checks & offers Launch at login"
    )

    let lensSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/MainStage/ContentLensInspectorView.swift"), encoding: .utf8)) ?? ""
    v.check(
        lensSrc.contains("showTranslationSheet = false"),
        "ContentLens: resets showTranslationSheet cleanly when switching inspected clips"
    )

    let a11yUpgradedViews = [
        "Sources/PasteArcApp/Features/Settings/SettingsAppearanceSection.swift",
        "Sources/PasteArcApp/Features/Settings/SettingsBackupSection.swift",
        "Sources/PasteArcApp/Features/Settings/SettingsRevolverSection.swift",
        "Sources/PasteArcApp/Features/Settings/SettingsShakeWheelSection.swift",
        "Sources/PasteArcApp/Features/Settings/SettingsShortcutsSection.swift",
        "Sources/PasteArcApp/Features/Settings/SettingsFinderCutSection.swift",
        "Sources/PasteArcApp/Features/Settings/SettingsStorageSection.swift",
        "Sources/PasteArcApp/Features/Settings/UpdateSheetView.swift",
        "Sources/PasteArcApp/Features/Spotlight/MarkdownPreviewView.swift",
        "Sources/PasteArcApp/Features/Spotlight/RichCodePreviewView.swift"
    ]
    for path in a11yUpgradedViews {
        let src = (try? String(contentsOf: repoRoot.appendingPathComponent(path), encoding: .utf8)) ?? ""
        v.check(src.contains(".accessibilityLabel("), "Accessibility: \(path) includes explicit VoiceOver accessibilityLabel")
    }

    // 18J. Modals, Confirmations & Sensory Feedback (Sound + Haptics) Parity Audit
    v.check(modalHelperSrc.contains("static var hideInScreenSharing: Bool = false"), "ModalPresentationHelper exposes hideInScreenSharing flag for Privacy Shield")
    v.check(modalHelperSrc.contains("window.appearance = NSApp.appearance"), "ModalPresentationHelper syncs NSApp appearance onto alerts and file panels")
    v.check(modalHelperSrc.contains("applySafetyKeyEquivalents(to: alert)"), "ModalPresentationHelper enforces HIG destructive Return-key disarm and Esc Cancel")
    v.check(modalHelperSrc.contains("button.hasDestructiveAction && button.keyEquivalent == \"\\r\""), "ModalPresentationHelper disarms Return key on destructive buttons")
    v.check(modalHelperSrc.contains("DispatchQueue.main.async"), "ModalPresentationHelper re-elevates modal windows on first modal runloop turn")
    v.check(modalHelperSrc.contains("PasteArcWindowRegistry.shared.unregister("), "ModalPresentationHelper unregisters alerts and file panels upon dismissal")

    let pasteArcAppSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/App/PasteArcApp.swift"), encoding: .utf8)) ?? ""
    v.check(pasteArcAppSrc.contains("ModalPresentationHelper.hideInScreenSharing = coord.effectiveHideInScreenSharing"), "PasteArcApp initializes ModalPresentationHelper screen-sharing protection")
    v.check(pasteArcAppSrc.contains("ModalPresentationHelper.hideInScreenSharing = hide"), "PasteArcApp propagates screen-sharing changes to ModalPresentationHelper")

    v.check(!modalHelperSrc.contains("alert.layout()"), "ModalPresentationHelper avoids premature alert.layout() before runModal (macOS 26 Tahoe button clip guard)")

    let settingsViewStateSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsViewState.swift"), encoding: .utf8)) ?? ""
    v.check(settingsViewStateSrc.contains("var confirmingResetPreferences") && settingsViewStateSrc.contains("var confirmingEraseAllData"), "SettingsViewState provides unified inline two-step confirmation state for Reset Preferences and Erase All Data")
    v.check(settingsViewStateSrc.contains("var confirmingResetShortcuts") && settingsViewStateSrc.contains("func executeResetShortcuts("), "SettingsViewState provides unified inline confirmation for Reset Shortcuts")
    v.check(settingsViewStateSrc.contains("var confirmingResetShakeWheel") && settingsViewStateSrc.contains("func executeResetShakeWheel("), "SettingsViewState provides unified inline confirmation for Reset Shake Wheel")
    v.check(settingsViewStateSrc.contains("var confirmingResetIgnoredApps") && settingsViewStateSrc.contains("func executeResetIgnoredApps("), "SettingsViewState provides unified inline confirmation for Reset Ignored Apps")

    let shortcutsSecSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsShortcutsSection.swift"), encoding: .utf8)) ?? ""
    v.check(shortcutsSecSrc.contains("state.confirmingResetShortcuts") && shortcutsSecSrc.contains("state.executeResetShortcuts("), "SettingsShortcutsSection routes Reset Defaults through inline two-step confirmation")
    let shakeSecSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsShakeWheelSection.swift"), encoding: .utf8)) ?? ""
    v.check(shakeSecSrc.contains("state.confirmingResetShakeWheel") && shakeSecSrc.contains("state.executeResetShakeWheel("), "SettingsShakeWheelSection routes category Reset through inline two-step confirmation")
    let privacySecSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsPrivacySection.swift"), encoding: .utf8)) ?? ""
    v.check(privacySecSrc.contains("state.confirmingResetIgnoredApps") && privacySecSrc.contains("state.executeResetIgnoredApps("), "SettingsPrivacySection routes Ignored Apps Reset Defaults through inline two-step confirmation")

    let settingsWinSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsWindowView.swift"), encoding: .utf8)) ?? ""
    v.check(settingsWinSrc.contains(".keyboardShortcut(\"z\", modifiers: .command)") && settingsWinSrc.contains("actionTitle: state.statusUndoAction != nil ? \"Undo\" : nil"), "SettingsWindowView wires ⌘Z shortcut and interactive Undo toast button")

    let bannersSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/MainStage/PasteArcRootView+Banners.swift"), encoding: .utf8)) ?? ""
    v.check(!bannersSrc.contains(".confirmationDialog("), "Empty Trash banner uses native ModalPresentationHelper alert instead of floating-panel confirmationDialog")
    v.check(bannersSrc.contains("coordinator.confirmDestructiveAlert("), "Empty Trash banner invokes coordinator.confirmDestructiveAlert")

    let finderCutCtrlSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/FinderCut/FinderCutController.swift"), encoding: .utf8)) ?? ""
    v.check(finderCutCtrlSrc.contains("soundEnabledProvider: @escaping @MainActor () -> Bool"), "FinderCutController accepts soundEnabledProvider")
    v.check(finderCutCtrlSrc.contains("HapticDetentEngine.stampConfirm()"), "FinderCutController uses Subtle-compatible stampConfirm haptic for cut/move")
    v.check(finderCutCtrlSrc.contains("HapticDetentEngine.deleteSnap()"), "FinderCutController uses Subtle-compatible deleteSnap haptic for Escape cancel")
    v.check(finderCutCtrlSrc.contains("HapticDetentEngine.boundaryStop()"), "FinderCutController uses Subtle-compatible boundaryStop haptic for same-folder/read-only notices")
    v.check(finderCutCtrlSrc.contains("FeedbackSoundPlayer.playPinCue(") && finderCutCtrlSrc.contains("FeedbackSoundPlayer.playCopyCue("), "FinderCutController plays audio cues on Cut arm and native Move")

    let finderCutSecSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsFinderCutSection.swift"), encoding: .utf8)) ?? ""
    v.check(finderCutSecSrc.contains("Global Trackpad Haptics are set to Off in General settings."), "SettingsFinderCutSection clarifies when global Trackpad Haptics are Off")

    let burnCopyCtrlSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/BurnCopy/BurnCopyController.swift"), encoding: .utf8)) ?? ""
    v.check(burnCopyCtrlSrc.contains("soundEnabledProvider: @escaping @MainActor () -> Bool"), "BurnCopyController accepts soundEnabledProvider")
    v.check(burnCopyCtrlSrc.contains("HapticDetentEngine.stampConfirm()"), "BurnCopyController uses Subtle-compatible stampConfirm haptic on arm")
    v.check(burnCopyCtrlSrc.contains("FeedbackSoundPlayer.playPinCue(") && burnCopyCtrlSrc.contains("RevolverSoundEngine.shared.playSnapDissolve()"), "BurnCopyController plays sound cues on arm and burn dissolve")

    let airClipCtrlSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/AirClips/AirClipPanelController.swift"), encoding: .utf8)) ?? ""
    v.check(airClipCtrlSrc.contains("soundEnabledProvider: @escaping () -> Bool"), "AirClipPanelController accepts soundEnabledProvider")
    v.check(airClipCtrlSrc.contains("playSound: Bool = true") && airClipCtrlSrc.contains("playSound: false"), "AirClipPanelController plays pin sound on user pin while keeping startup restore silent")
    v.check(airClipCtrlSrc.contains("RevolverSoundEngine.shared.playSnapDissolve()"), "AirClipPanelController plays dissolve sound on user-initiated dismiss")

    let generalSecSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/Features/Settings/SettingsGeneralSection.swift"), encoding: .utf8)) ?? ""
    v.check(generalSecSrc.contains(".accessibilityLabel(\"Sound Effects Volume\")"), "SettingsGeneralSection labels Sound Effects Volume segmented picker for VoiceOver")
    v.check(generalSecSrc.contains(".accessibilityLabel(\"Trackpad Haptic Feedback Strength\")"), "SettingsGeneralSection labels Trackpad Haptic Feedback picker for VoiceOver")

    // 18K. Unified Procedural Sound Architecture & Anti-Overuse Haptic Arbitration
    let soundEngineSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteDispatch/RevolverSoundEngine.swift"), encoding: .utf8)) ?? ""
    v.check(soundEngineSrc.contains("public func playCopyConfirm()") && soundEngineSrc.contains("public func playPinConfirm()"), "RevolverSoundEngine synthesizes unified procedural copy & pin studio tones")
    let feedbackPlayerSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteArcApp/App/FeedbackSoundPlayer.swift"), encoding: .utf8)) ?? ""
    v.check(feedbackPlayerSrc.contains("RevolverSoundEngine.shared.playCopyConfirm()") && !feedbackPlayerSrc.contains("NSSound(named:"), "FeedbackSoundPlayer routes exclusively through unified procedural engine (no legacy system bleeps)")
    let hapticEngineSrc = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/PasteDispatch/HapticDetentEngine.swift"), encoding: .utf8)) ?? ""
    v.check(hapticEngineSrc.contains("lastHighPriorityPulseAt"), "HapticDetentEngine enforces cross-channel Taptic arbitration against double-buzzing")

    print("✅ Suite 18 (Cross-Surface Arbitration, WindowRoleRegistry, GlobalInputArbiter, Phase 3, Phase 4, Settings Audit, Modals & Sensory Parity): PASS")
}

Task { @MainActor in
    let verifier = Verifier()
    do {
        let args = Set(CommandLine.arguments.dropFirst())
        let stressOnly = args.contains("--stress-only")
        let includeStress = stressOnly || args.contains("--stress")

        if !stressOnly {
            try await runDeleteUndoChaosSuite(verifier)
            runProjectionCacheSuite(verifier)
            runSurfaceArbitratorSuite(verifier)
            runAppCompatibilitySuite(verifier)
            try await runSQLiteCorruptionRecoverySuite(verifier)
            runIsolatedStoreObservationSuite(verifier)
            await runShakeWheelReliabilitySuite(verifier)
            runRevolverReliabilitySuite(verifier)
            try await runWorldLanguageCoreSuite(verifier)
            try runShakeWheelEndToEndMatrixSuite(check: verifier.check)
            let platformDir = try makeTempDir("platform")
            try runPlatformServicesSuite(tempDir: platformDir, check: verifier.check)
            runFinderCutSuite(check: verifier.check)
            runReleaseReadinessSuite(check: verifier.check)
            runLocalizationAndDesignSystemSuite(check: verifier.check)
            try runCitationReliabilitySuite(check: verifier.check)
            runPinToAirReliabilitySuite(verifier)
            try runUnifiedUXUpgradesSuite(verifier)
            runCrossSurfaceArbitrationSuite(verifier)
            let boundaryDir = try makeTempDir("storage-boundary")
            try await runStorageBoundaryAndRegressionSuite(tempDir: boundaryDir, check: verifier.check)
            let crossFeatureDir = try makeTempDir("cross-feature")
            try await runCrossFeatureInteractionSuite(tempDir: crossFeatureDir, check: verifier.check)
            let actionCommitDir = try makeTempDir("action-commit")
            try await runActionCommitAndContractSuite(tempDir: actionCommitDir, check: verifier.check)
            runBurnCopySuite(check: verifier.check)
            runModernFeaturesAndRegressionSuite(check: verifier.check)
        }
        if includeStress {
            let stressDir = try makeTempDir("stress")
            try await runStressBenchmarkSuite(tempDir: stressDir, clipCount: 10_000, check: verifier.check)
        }
    } catch {
        fputs("❌ FATAL ERROR: \(error)\n", stderr)
        verifier.failed += 1
    }
    print("\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
    print("PasteArc Reliability & Chaos Verifier Summary:")
    print("  Assertions Passed: \(verifier.passed)")
    print("  Assertions Failed: \(verifier.failed)")
    print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
    exit(verifier.failed == 0 ? 0 : 1)
}
RunLoop.main.run()
