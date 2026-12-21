import Foundation
import Testing
@testable import AppCore
@testable import CoreModels
@testable import StorageEngine

@Suite("AppCore Reliability & Chaos Suite")
struct AppCoreReliabilityTests {

    @Test("SurfaceArbitrator enforces single active surface ownership")
    @MainActor
    func surfaceArbitratorTransitions() {
        let arbitrator = SurfaceArbitrator()
        var dismissed: [ActiveSurface] = []
        arbitrator.registerDismisser(for: .mainStage) { dismissed.append(.mainStage) }
        arbitrator.registerDismisser(for: .revolver) { dismissed.append(.revolver) }
        arbitrator.registerDismisser(for: .settings) { dismissed.append(.settings) }

        arbitrator.willPresent(.mainStage)
        #expect(arbitrator.activeSurface == .mainStage)

        arbitrator.willPresent(.revolver)
        #expect(arbitrator.activeSurface == .revolver)
        #expect(dismissed.contains(.mainStage))

        arbitrator.willPresent(.settings)
        #expect(arbitrator.activeSurface == .settings)
        #expect(dismissed.contains(.revolver))

        arbitrator.didDismiss(.settings)
        #expect(arbitrator.activeSurface == .none)
    }

    @Test("AppCompatibilityDefaults resolves all 5 timing tiers accurately")
    func fiveTierCompatibilityMatrix() {
        #expect(AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.apple.Notes") == .nativeFast)
        #expect(AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.googlecode.iterm2") == .terminal)
        #expect(AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.microsoft.VSCode") == .chromiumElectron)
        #expect(AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.jetbrains.intellij") == .heavyIDEOrVM)
        #expect(AppCompatibilityDefaults.pasteTimingProfile(forBundleID: "com.unknown.App") == .standard)
    }

    @Test("SQLiteFTS5ClipStore self-heals corrupted database files via quarantine")
    func sqliteSelfHealingQuarantine() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pastearc-test-corrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("pastearc.sqlite")
        try Data("CORRUPTED_BYTES".utf8).write(to: dbURL)

        let store = try SQLiteFTS5ClipStore(databaseURL: dbURL)
        #expect(store.didRecoverFromCorruption == true)
        #expect(store.quarantinedCorruptPath != nil)

        let clip = ClipItem(contentHash: "ok-1", kind: .plainText, plainTextPreview: "Healthy")
        try await store.save(clip)
        let fetched = try await store.fetch(matching: ClipQuery(limit: 5))
        #expect(fetched.map(\.id) == [clip.id])
    }
}
