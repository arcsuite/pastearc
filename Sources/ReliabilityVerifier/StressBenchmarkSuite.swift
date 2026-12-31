import CoreGraphics
import Darwin
import Foundation
import AppCore
import ContentIntelligence
import CoreModels
import PasteDispatch
import PrivacyShield
import StorageEngine

private func currentMaxResidentMB() -> Double {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { return -1 }
    return Double(usage.ru_maxrss) / (1024.0 * 1024.0)
}

private func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
    return sorted[idx]
}

private func formatMS(_ seconds: Double) -> String {
    String(format: "%.2f ms", seconds * 1000.0)
}

@MainActor
func runStressBenchmarkSuite(
    tempDir: URL,
    clipCount: Int = 10_000,
    check: (Bool, String) -> Void
) async throws {
    let isCI = ProcessInfo.processInfo.environment["CI"] == "true" || ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
    let baselineRAM = currentMaxResidentMB()
    print("\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
    print("🔥 Suite 11: PasteArc Stress & Volume Benchmark (\(clipCount) clips)")
    print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
    print(String(format: "  Baseline Peak RSS: %.1f MB", baselineRAM))

    // MARK: 11A. High-Volume SQLite + FTS5 Insert & Search Benchmark
    let dbURL = tempDir.appendingPathComponent("stress-\(clipCount).sqlite")
    let store = try SQLiteFTS5ClipStore(databaseURL: dbURL)

    let apps = ["Xcode", "Safari", "Notes", "Slack", "Terminal", "Figma", "Pages", "Arc", "Finder", "Mail"]
    let kinds: [ClipContentKind] = [.plainText, .code, .url, .color, .plainText, .plainText, .file, .richText]
    let now = Date()

    var generatedClips: [ClipItem] = []
    generatedClips.reserveCapacity(clipCount)

    let genStart = CFAbsoluteTimeGetCurrent()
    for i in 0..<clipCount {
        let kind = kinds[i % kinds.count]
        let app = apps[i % apps.count]
        let ts = now.addingTimeInterval(-Double(i) * 45.0)
        let preview: String
        switch i % 10 {
        case 0:
            preview = "Swift concurrency actor isolation note #\(i) for PasteArc benchmark"
        case 1:
            preview = "گزارش پژوهشی شماره \(i) درباره بهینه‌سازی حافظه و جستجوی سریع در مک"
        case 2:
            preview = "https://" + "docs.example.org/guides/performance/article-\(i)?ref=bench"
        case 3:
            preview = String(format: "#%02X%02X%02X", (i * 37) % 256, (i * 73) % 256, (i * 19) % 256)
        case 4:
            preview = "func computeMetric_\(i)(values: [Double]) -> Double { values.reduce(0, +) }"
        case 5:
            preview = "東京都渋谷区のベンチマーク記録 \(i) テストデータ"
        case 6:
            preview = "Friedrichstraße \(i) — Prüfung der Suchgeschwindigkeit"
        case 7:
            preview = "Quarterly budget summary item \(i): latency target under 16ms at 120Hz"
        case 8:
            preview = "project-asset-\(i).pdf"
        default:
            preview = "Meeting notes \(i): architecture review, storage compaction, and UI polish"
        }

        let clip = ClipItem(
            contentHash: "stress-hash-\(i)",
            kind: kind,
            plainTextPreview: preview,
            sourceAppName: app,
            createdAt: ts,
            lastUsedAt: ts,
            isPinned: (i % 250 == 0),
            fileURLStrings: kind == .file ? ["file:///tmp/project-asset-\(i).pdf"] : []
        )
        generatedClips.append(clip)
    }
    let genElapsed = CFAbsoluteTimeGetCurrent() - genStart

    let insertStart = CFAbsoluteTimeGetCurrent()
    for clip in generatedClips {
        try await store.save(clip)
    }
    let insertElapsed = CFAbsoluteTimeGetCurrent() - insertStart
    let insertsPerSec = Double(clipCount) / max(insertElapsed, 0.0001)

    let checkpointStart = CFAbsoluteTimeGetCurrent()
    await store.checkpointWAL()
    let checkpointElapsed = CFAbsoluteTimeGetCurrent() - checkpointStart

    let dbAttrs = try? FileManager.default.attributesOfItem(atPath: dbURL.path)
    let dbSizeMB = Double((dbAttrs?[.size] as? NSNumber)?.int64Value ?? 0) / (1024.0 * 1024.0)

    print(String(format: "  [11A] Generated %d clips in %@ | SQLite+FTS5 Insert: %.2f s (%.0f clips/s) | WAL Checkpoint: %@ | DB Size: %.2f MB",
                 clipCount, formatMS(genElapsed), insertElapsed, insertsPerSec, formatMS(checkpointElapsed), dbSizeMB))
    let minInsertsPerSec = isCI ? 200.0 : 500.0
    check(insertsPerSec > minInsertsPerSec, "Stress 11A: SQLite+FTS5 insert throughput > \(Int(minInsertsPerSec)) clips/s (got \(Int(insertsPerSec)))")

    let fetch500Start = CFAbsoluteTimeGetCurrent()
    let fetched500 = try await store.fetch(matching: ClipQuery(limit: 500))
    let fetch500Elapsed = CFAbsoluteTimeGetCurrent() - fetch500Start

    let fetch2000Start = CFAbsoluteTimeGetCurrent()
    let fetched2000 = try await store.fetch(matching: ClipQuery(limit: 2000))
    let fetch2000Elapsed = CFAbsoluteTimeGetCurrent() - fetch2000Start

    print("  [11A] Fetch(500): \(formatMS(fetch500Elapsed)) | Fetch(2000): \(formatMS(fetch2000Elapsed))")
    check(fetched500.count == min(500, clipCount), "Stress 11A: Fetch(500) returned exact count")
    check(fetched2000.count == min(2000, clipCount), "Stress 11A: Fetch(2000) returned exact count")
    check(fetch500Elapsed < 0.25, "Stress 11A: Fetch(500) under 250ms (got \(formatMS(fetch500Elapsed)))")

    let queries = [
        "PasteArc", "concurrency", "actor isolation", "گزارش", "بهینه‌سازی",
        "حافظه سریع", "渋谷", "ベンチマーク", "friedrichstrasse", "prufung",
        "computeMetric_5004", "budget summary", "120Hz", "project-asset-9998",
        "architecture review", "storage compaction", "nonexistent_xyz_token_999",
        "example.org", "article-4202", "benchmark"
    ]
    var searchTimes: [Double] = []
    searchTimes.reserveCapacity(50)
    var exactHitsVerified = true
    for i in 0..<50 {
        let q = queries[i % queries.count]
        let t0 = CFAbsoluteTimeGetCurrent()
        let hits = try await store.fetch(matching: ClipQuery(searchText: q, limit: 200))
        let dt = CFAbsoluteTimeGetCurrent() - t0
        searchTimes.append(dt)
        if q == "nonexistent_xyz_token_999" && !hits.isEmpty {
            exactHitsVerified = false
        }
        if q == "computeMetric_5004" && clipCount > 5004 && hits.isEmpty {
            exactHitsVerified = false
        }
    }
    searchTimes.sort()
    let ftsP50 = percentile(searchTimes, 0.50)
    let ftsP95 = percentile(searchTimes, 0.95)
    let ftsMax = searchTimes.last ?? 0
    print("  [11A] FTS5 Search (50 queries @ \(clipCount) clips): p50=\(formatMS(ftsP50)) | p95=\(formatMS(ftsP95)) | max=\(formatMS(ftsMax))")
    check(exactHitsVerified, "Stress 11A: FTS5 exact-hit & zero-hit queries accurate at \(clipCount) clips")
    check(ftsP95 < 0.030, "Stress 11A: FTS5 p95 search latency under 30ms (got \(formatMS(ftsP95)))")

    // MARK: 11B. ClipProjectionCache Scaling & Rapid Keystroke Simulation (10,000 clips)
    let cache = ClipProjectionCache()
    let trashSample = Array(generatedClips.prefix(500)).map { item -> ClipItem in
        var copy = item
        copy.deletedAt = now
        return copy
    }

    var modeTimings: [String] = []
    for (idx, mode) in ClipGroupingMode.allCases.enumerated() {
        let key = ClipProjectionKey(
            catalogRevision: UInt64(idx + 1),
            showRecentlyDeleted: false,
            selectedKind: nil,
            hasOCROnly: false,
            timeMachineMinutesBack: 0,
            searchText: "",
            sourceAppFilter: nil,
            groupingMode: mode,
            usageRevision: 0
        )
        let t0 = CFAbsoluteTimeGetCurrent()
        let res = cache.resolve(
            key: key,
            activeItems: generatedClips,
            trashItems: trashSample,
            timeMachineMinutesBack: 0
        ) { clip in
            clip.isPinned ? 5 : 0
        }
        let dt = CFAbsoluteTimeGetCurrent() - t0
        modeTimings.append("\(mode.rawValue)=\(formatMS(dt))")
        check(res.displayed.count == clipCount, "Stress 11B: Projection \(mode.rawValue) preserves all \(clipCount) clips")
    }

    let hitKey = ClipProjectionKey(
        catalogRevision: UInt64(ClipGroupingMode.allCases.count),
        showRecentlyDeleted: false,
        selectedKind: nil,
        hasOCROnly: false,
        timeMachineMinutesBack: 0,
        searchText: "",
        sourceAppFilter: nil,
        groupingMode: .mostUsed,
        usageRevision: 0
    )
    let hitStart = CFAbsoluteTimeGetCurrent()
    let hitRes = cache.resolve(key: hitKey, activeItems: generatedClips, trashItems: trashSample, timeMachineMinutesBack: 0) { _ in 0 }
    let hitElapsed = CFAbsoluteTimeGetCurrent() - hitStart
    check(hitRes.displayed.count == clipCount && hitElapsed < 0.002, "Stress 11B: Memoized cache hit under 2ms (got \(formatMS(hitElapsed)))")

    let typingQueries = [
        "p", "pa", "pas", "past", "paste", "pastea", "pastear", "pastearc",
        "گ", "گز", "گزا", "گزار", "گزارش",
        "b", "bu", "bud", "budg", "budge", "budget",
        "f", "fu", "fun", "func", "func ", "func c"
    ]
    var typingTimes: [Double] = []
    for (step, q) in typingQueries.enumerated() {
        let key = ClipProjectionKey(
            catalogRevision: 100,
            showRecentlyDeleted: false,
            selectedKind: nil,
            hasOCROnly: false,
            timeMachineMinutesBack: 0,
            searchText: q,
            sourceAppFilter: nil,
            groupingMode: .timeline,
            usageRevision: UInt64(step)
        )
        let t0 = CFAbsoluteTimeGetCurrent()
        _ = cache.resolve(key: key, activeItems: generatedClips, trashItems: trashSample, timeMachineMinutesBack: 0) { _ in 0 }
        typingTimes.append(CFAbsoluteTimeGetCurrent() - t0)
    }
    typingTimes.sort()
    let typeP50 = percentile(typingTimes, 0.50)
    let typeP95 = percentile(typingTimes, 0.95)
    let typeMax = typingTimes.last ?? 0
    print("  [11B] Projection Cold (\(clipCount) clips): \(modeTimings.joined(separator: " | "))")
    print("  [11B] Cache Hit: \(formatMS(hitElapsed)) | Typing 25 keystrokes: p50=\(formatMS(typeP50)) | p95=\(formatMS(typeP95)) | max=\(formatMS(typeMax))")
    check(typeP95 < 0.050, "Stress 11B: 25-keystroke typing p95 latency on \(clipCount) clips under 50ms (got \(formatMS(typeP95)))")

    // MARK: 11C. Heavy Concurrent Mutation & Write-Queue Burst (1,000 interleaved ops)
    let burstDB = tempDir.appendingPathComponent("stress-burst.sqlite")
    let burstStore = try SQLiteFTS5ClipStore(databaseURL: burstDB)
    let writeQueue = PersistenceWriteQueue()
    var burstActive = Set<UUID>()
    var burstTrash = Set<UUID>()
    var burstClips: [ClipItem] = []

    let burstStart = CFAbsoluteTimeGetCurrent()
    for i in 0..<100 {
        let clip = ClipItem(contentHash: "burst-\(i)", kind: .plainText, plainTextPreview: "Burst Clip \(i)")
        burstClips.append(clip)
        burstActive.insert(clip.id)
        await writeQueue.enqueue { try? await burstStore.save(clip) }
    }
    for step in 0..<1000 {
        let clip = burstClips[step % burstClips.count]
        let id = clip.id
        switch step % 5 {
        case 0, 3:
            if burstActive.remove(id) != nil {
                burstTrash.insert(id)
                await writeQueue.enqueue { try? await burstStore.softDelete(id: id) }
            }
        case 1:
            if burstTrash.remove(id) != nil {
                burstActive.insert(id)
                await writeQueue.enqueue { try? await burstStore.restore(id: id) }
            }
        case 2:
            await writeQueue.enqueue { try? await burstStore.togglePin(id: id) }
        default:
            _ = try await burstStore.fetch(matching: ClipQuery(limit: 50))
        }
    }
    await writeQueue.drain()
    let burstElapsed = CFAbsoluteTimeGetCurrent() - burstStart

    let burstFetchedActive = Set((try await burstStore.fetch(matching: ClipQuery(limit: 200))).map(\.id))
    let burstFetchedTrash = Set((try await burstStore.fetchRecentlyDeleted(limit: 200)).map(\.id))
    print("  [11C] 1,000 Interleaved Queue Ops + Concurrent Reads: \(formatMS(burstElapsed))")
    check(burstFetchedActive == burstActive, "Stress 11C: Active set matches expected after 1,000 burst ops")
    check(burstFetchedTrash == burstTrash, "Stress 11C: Trash set matches expected after 1,000 burst ops")
    check(burstFetchedActive.isDisjoint(with: burstFetchedTrash), "Stress 11C: Zero zombie overlap after 1,000 burst ops")

    // MARK: 11D. High-Frequency 120Hz Input & Multithreaded Barrier Stress
    let inputStart = CFAbsoluteTimeGetCurrent()
    var shakeDetector = DragShakeDetector()
    var simTime: TimeInterval = 1.0
    var hitCount = 0
    for frame in 0..<10_000 {
        let angle = Double(frame) * 0.12
        let x = 500.0 + sin(angle) * 60.0
        let y = 500.0 + cos(angle) * 60.0
        _ = shakeDetector.record(point: CGPoint(x: x, y: y), timestamp: simTime, sensitivity: .balanced)
        let zone = RadialWheelHitTestEngine.hitTest(
            dx: CGFloat(x - 500.0), dy: CGFloat(y - 500.0),
            sliceCount: 6, activeSubmenuParentIndex: frame % 6, submenuCount: 3
        )
        if zone != .outside { hitCount += 1 }
        simTime += 1.0 / 120.0
    }
    let inputElapsed = CFAbsoluteTimeGetCurrent() - inputStart
    let perFrameUS = (inputElapsed / 10_000.0) * 1_000_000.0

    var revSM = RevolverStateMachine()
    var staleRejections = 0
    for _ in 0..<500 {
        let g1 = revSM.beginShow()
        _ = revSM.markAppeared(generation: g1)
        let h1 = revSM.beginHide(animated: true)
        let g2 = revSM.beginShow()
        if !revSM.finalizeHide(generation: h1) { staleRejections += 1 }
        _ = revSM.markAppeared(generation: g2)
        let h2 = revSM.beginHide(animated: true)
        _ = revSM.finalizeHide(generation: h2)
    }

    let registry = DynamicDragPayloadRegistry()
    let barrierStart = CFAbsoluteTimeGetCurrent()
    var barrierSuccesses = 0
    for i in 0..<200 {
        let sid = registry.beginSession(initialPayload: .text("init-\(i)"))
        registry.beginMorphInFlight(for: sid)
        let res: DynamicDragPayload? = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: registry.awaitCurrentPayload(for: sid, timeoutSeconds: 1.0))
            }
            DispatchQueue.global(qos: .userInteractive).async {
                registry.completeMorphInFlight(for: sid, payload: .text("morphed-\(i)"))
            }
        }
        if res == .text("morphed-\(i)") { barrierSuccesses += 1 }
        registry.markSessionInactive(sid)
    }
    let barrierElapsed = CFAbsoluteTimeGetCurrent() - barrierStart

    print(String(format: "  [11D] 10,000 120Hz Shake+HitTest frames: %@ (%.2f µs/frame) | 500 Revolver races: %d/500 safe | 200 XPC Barriers: %@ (%d/200)",
                 formatMS(inputElapsed), perFrameUS, staleRejections, formatMS(barrierElapsed), barrierSuccesses))
    check(hitCount > 0 && perFrameUS < 10.0, "Stress 11D: 120Hz Shake+HitTest frame cost under 10µs (got \(String(format: "%.2f", perFrameUS))µs)")
    check(staleRejections == 500, "Stress 11D: All 500 Revolver rapid hide/show generation races safely rejected")
    check(barrierSuccesses == 200, "Stress 11D: All 200 multithreaded DynamicDragPayloadRegistry barriers succeeded cleanly")

    // MARK: 11E. Offloaded Binary BlobStore & Orphan Sweep Stress (500 x 32KB blobs)
    let blobStressDir = tempDir.appendingPathComponent("stress-blobs", isDirectory: true)
    let stressBlobStore = try ContentAddressedBlobStore(rootDirectory: blobStressDir)
    let blobCount = 500
    var activeRefs = Set<String>()
    var orphanRefs: [String] = []
    let blobWriteStart = CFAbsoluteTimeGetCurrent()
    for i in 0..<blobCount {
        var bytes = Data(repeating: UInt8(i % 251), count: 32_768)
        let tag = withUnsafeBytes(of: i.littleEndian) { Data($0) }
        bytes.replaceSubrange(0..<tag.count, with: tag)
        let ref = try await stressBlobStore.store(bytes)
        if i < blobCount / 2 {
            activeRefs.insert(ref)
        } else {
            orphanRefs.append(ref)
        }
    }
    let dupTag = withUnsafeBytes(of: Int(0).littleEndian) { Data($0) }
    var dupBytes = Data(repeating: 0, count: 32_768)
    dupBytes.replaceSubrange(0..<dupTag.count, with: dupTag)
    let dupRef = try await stressBlobStore.store(dupBytes)
    let blobWriteElapsed = CFAbsoluteTimeGetCurrent() - blobWriteStart

    let sweepStart = CFAbsoluteTimeGetCurrent()
    let swept = try await stressBlobStore.sweepOrphans(retaining: activeRefs)
    let sweepElapsed = CFAbsoluteTimeGetCurrent() - sweepStart
    let sampleReloaded = try await stressBlobStore.load(reference: dupRef)

    print(String(format: "  [11E] BlobStore (500 x 32KB = 16MB): write=%@ | sweep(%d orphans)=%@",
                 formatMS(blobWriteElapsed), swept, formatMS(sweepElapsed)))
    check(activeRefs.contains(dupRef), "Stress 11E: ContentAddressedBlobStore deduplicates identical 32KB binary payload")
    check(swept == orphanRefs.count, "Stress 11E: Orphan sweep reclaimed exact count (\(swept)/\(orphanRefs.count))")
    check(sampleReloaded == dupBytes, "Stress 11E: Active blob bytes remain intact after orphan sweep")
    check(blobWriteElapsed < 2.0 && sweepElapsed < 0.5, "Stress 11E: BlobStore write & sweep stay within latency budget")

    // MARK: 11F. Memory Footprint Snapshot
    let peakRAM = currentMaxResidentMB()
    let deltaRAM = max(0, peakRAM - max(0, baselineRAM))
    generatedClips.removeAll(keepingCapacity: false)
    print(String(format: "  [11F] Peak Resident Memory (ru_maxrss): Baseline=%.1f MB | Peak (10k clips + 16MB blobs)=%.1f MB | Delta=+%.1f MB",
                 baselineRAM, peakRAM, deltaRAM))
    if isCI {
        check(peakRAM > 0 && deltaRAM < 120.0 && peakRAM < 400.0, "Stress 11F: CI memory growth under 120 MB and peak under 400 MB at \(clipCount) clips (peak \(String(format: "%.1f", peakRAM)) MB, delta +\(String(format: "%.1f", deltaRAM)) MB)")
    } else {
        check(peakRAM > 0 && peakRAM < 200.0, "Stress 11F: Peak resident memory under 200 MB at \(clipCount) clips (got \(String(format: "%.1f", peakRAM)) MB)")
    }

    print("✅ Suite 11 (Stress & Volume Benchmark — \(clipCount) Clips, FTS5, Projection, Queue Burst, 120Hz, BlobStore & RAM): PASS")
}
