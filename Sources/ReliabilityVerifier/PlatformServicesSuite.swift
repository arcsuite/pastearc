import CoreGraphics
import Foundation
import PlatformServices

@MainActor
func runPlatformServicesSuite(tempDir: URL, check: (Bool, String) -> Void) throws {
    // 12A: DisplayGeometry clamping & multi-monitor math
    let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let offscreen = NSRect(x: -200, y: 1200, width: 400, height: 300)
    let clamped = DisplayGeometry.clampedRect(offscreen, within: visible, margin: 12)
    check(clamped.minX == 12 && clamped.maxY == 900 - 12 && clamped.width == 400 && clamped.height == 300,
          "PlatformServices DisplayGeometry: clamps offscreen panel cleanly inside visibleFrame")

    // Multi-monitor outer-edge detection (shared seams must NEVER trigger dismiss)
    let dualMonitors = [
        CGRect(x: 0, y: 0, width: 1440, height: 900),
        CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    ]
    check(!DisplayGeometry.isPointNearOuterDesktopEdge(NSPoint(x: 1420, y: 450), inset: 40, screenFrames: dualMonitors),
          "PlatformServices DisplayGeometry: shared seam on left display does not trigger outer-edge dismiss")
    check(!DisplayGeometry.isPointNearOuterDesktopEdge(NSPoint(x: 1460, y: 450), inset: 40, screenFrames: dualMonitors),
          "PlatformServices DisplayGeometry: shared seam on right display does not trigger outer-edge dismiss")
    check(DisplayGeometry.isPointNearOuterDesktopEdge(NSPoint(x: 20, y: 450), inset: 40, screenFrames: dualMonitors),
          "PlatformServices DisplayGeometry: true outer left desktop edge triggers dismiss")
    check(DisplayGeometry.isPointNearOuterDesktopEdge(NSPoint(x: 3340, y: 450), inset: 40, screenFrames: dualMonitors),
          "PlatformServices DisplayGeometry: true outer right desktop edge triggers dismiss")
    check(DisplayGeometry.isPointNearOuterDesktopEdge(NSPoint(x: 1460, y: 1000), inset: 40, screenFrames: dualMonitors),
          "PlatformServices DisplayGeometry: exposed staggered upper-left edge on taller external display triggers dismiss")

    // 12B: RadialFileTransformEngine streaming SHA-256 & Folder Tree
    let sampleDir = tempDir.appendingPathComponent("tree-sample", isDirectory: true)
    try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
    let sampleFile = sampleDir.appendingPathComponent("hello.txt")
    try Data("pastearc-sha256-check".utf8).write(to: sampleFile)

    let sha = RadialFileTransformEngine.computeSHA256(for: sampleFile)
    check(sha != nil && sha?.count == 64, "PlatformServices SHA-256: computes 64-char hex digest")
    check(RadialFileTransformEngine.computeSHA256(for: sampleDir) == nil, "PlatformServices SHA-256: returns nil for directories")

    let tree = RadialFileTransformEngine.buildFolderTree(for: sampleDir)
    check(tree?.contains("tree-sample/") == true && tree?.contains("hello.txt") == true,
          "PlatformServices FolderTree: renders directory hierarchy accurately")

    // 12C: Offline Zero-PII DiagnosticsExporter
    let fakeCrashDir = tempDir.appendingPathComponent("diag-reports", isDirectory: true)
    try FileManager.default.createDirectory(at: fakeCrashDir, withIntermediateDirectories: true)
    let fakeCrash = fakeCrashDir.appendingPathComponent("PasteArc-2026-12-11-120000.ips")
    try Data("{}".utf8).write(to: fakeCrash)
    let otherCrash = fakeCrashDir.appendingPathComponent("OtherApp-2026-12-11.ips")
    try Data("{}".utf8).write(to: otherCrash)

    let reportURL = tempDir.appendingPathComponent("pastearc-diagnostics.json")
    let snapshot = try DiagnosticsExporter.writeReport(
        to: reportURL,
        databaseURL: sampleFile,
        resilienceEvents: ["memory_pressure_warning", "display_changed"],
        crashReportsDirectory: fakeCrashDir
    )
    check(snapshot.architecture == "arm64" || snapshot.architecture == "x86_64", "PlatformServices Diagnostics: detects valid CPU architecture")
    check(snapshot.databaseSizeBytes == Int64("pastearc-sha256-check".utf8.count), "PlatformServices Diagnostics: captures exact DB byte size")
    check(snapshot.recentResilienceEvents == ["memory_pressure_warning", "display_changed"], "PlatformServices Diagnostics: preserves sanitized resilience events")
    check(snapshot.detectedCrashReportFilenames == ["PasteArc-2026-12-11-120000.ips"], "PlatformServices Diagnostics: filters strictly to PasteArc crash reports")
    let rawJSON = try String(contentsOf: reportURL, encoding: .utf8)
    check(rawJSON.contains("detectedCrashReportFilenames") && rawJSON.contains("macOSVersion"), "PlatformServices Diagnostics: writes valid JSON report to disk")

    // 12D: CoreSpotlight Activity Identifier & Local URL Scheme (pastearc://) Parsing
    let testUUID = UUID()
    check(SpotlightIndexManager.clipID(fromActivityIdentifier: "pastearc.clip.\(testUUID.uuidString)") == testUUID,
          "PlatformServices Spotlight: extracts valid clip UUID from CoreSpotlight activity identifier")
    check(SpotlightIndexManager.clipID(fromActivityIdentifier: "other.app.\(testUUID.uuidString)") == nil,
          "PlatformServices Spotlight: rejects foreign activity identifiers")

    check(PasteArcDeepLink.parse(URL(string: "pastearc://open")!) == .openMainStage,
          "PlatformServices DeepLink: parses pastearc://open")
    check(PasteArcDeepLink.parse(URL(string: "pastearc://revolver")!) == .openRevolver,
          "PlatformServices DeepLink: parses pastearc://revolver")
    check(PasteArcDeepLink.parse(URL(string: "pastearc://search?q=invoice")!) == .search(query: "invoice"),
          "PlatformServices DeepLink: parses pastearc://search?q=...")
    check(PasteArcDeepLink.parse(URL(string: "pastearc://pin-air")!) == .pinLatestToAir,
          "PlatformServices DeepLink: parses pastearc://pin-air")
    check(PasteArcDeepLink.parse(URL(string: "pastearc://pause?minutes=9999")!) == .pauseCapture(minutes: 480),
          "PlatformServices DeepLink: clamps pause minutes safely to 480")
    check(PasteArcDeepLink.parse(URL(string: "pastearc://pause?minutes=0")!) == .resumeCapture,
          "PlatformServices DeepLink: maps pause=0 cleanly to resumeCapture")
    check(PasteArcDeepLink.parse(URL(string: "pastearc://clip/\(testUUID.uuidString)")!) == .revealClip(id: testUUID),
          "PlatformServices DeepLink: parses pastearc://clip/<uuid>")
    check(PasteArcDeepLink.parse(URL(string: "pastearc://activate?key=PA2.sample.sig")!) == .activateLicense(key: "PA2.sample.sig"),
          "PlatformServices DeepLink: parses pastearc://activate?key=...")
    check(PasteArcDeepLink.parse(URL(string: "pastearc://activate")!) == nil,
          "PlatformServices DeepLink: rejects empty activate link")
    check(PasteArcDeepLink.parse(URL(string: "https://example.com/open")!) == nil,
          "PlatformServices DeepLink: rejects non-pastearc schemes")
    check(PasteArcDeepLink.parse(URL(string: "pastearc://unknown-command")!) == nil,
          "PlatformServices DeepLink: rejects unknown host commands")

    print("✅ Suite 12 (PlatformServices Module — DisplayGeometry, FileTransforms, Zero-PII Diagnostics, Spotlight & DeepLink): PASS")
}
