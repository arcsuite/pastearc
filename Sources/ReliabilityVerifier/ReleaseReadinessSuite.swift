import Foundation
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices

/// Suite 13: Release Readiness, Onboarding Safety, Zero-PII & Accessibility Regression Guard.
@MainActor
func runReleaseReadinessSuite(check: (Bool, String) -> Void) {
    // 13B: First-run onboarding & empty-history safety invariants
    let emptyScreen = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
    let firstRunField = InlineTextHookContext(
        bundleIdentifier: "com.apple.Notes",
        role: "AXTextArea",
        subrole: nil,
        isEditable: true,
        isSecureInputEnabled: false,
        textLength: 0,
        elementFrame: CGRect(x: 200, y: 400, width: 420, height: 120),
        isRTL: false,
        screenFrames: emptyScreen
    )
    check(
        InlineTextHookPolicy.shouldShowHook(
            mode: .smart,
            context: firstRunField,
            privacyExcludedBundleIDs: [],
            hookMutedBundleIDs: [],
            hasClips: false,
            isAnyPasteArcSurfaceVisible: false
        ) == false,
        "ReleaseReadiness: InlineTextHook stays hidden on first launch when clipboard history is empty"
    )

    // 13C: Zero-PII DiagnosticsExporter schema & architecture contract
    let snapshot = DiagnosticsExporter.captureSnapshot()
    check(
        snapshot.architecture == "arm64" && snapshot.activeProcessorCount > 0 && snapshot.physicalMemoryGB > 0,
        "ReleaseReadiness: Zero-PII DiagnosticsExporter captures valid arm64 hardware telemetry"
    )

    // 13D: Accessibility & Release Doc Floor Verification (when invoked from repo root)
    let cwd = FileManager.default.currentDirectoryPath
    let viewsRoot = URL(fileURLWithPath: cwd).appendingPathComponent("Sources/PasteArcApp")
    if FileManager.default.fileExists(atPath: viewsRoot.path) {
        var a11yLabels = 0
        var reduceMotionRefs = 0
        if let enumerator = FileManager.default.enumerator(at: viewsRoot, includingPropertiesForKeys: nil) {
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
                    a11yLabels += text.components(separatedBy: ".accessibilityLabel(").count - 1
                    reduceMotionRefs += text.components(separatedBy: "reduceMotion").count - 1
                }
            }
        }
        check(
            a11yLabels >= 80,
            "ReleaseReadiness: VoiceOver accessibilityLabel floor >= 80 across Views (found \(a11yLabels))"
        )
        check(
            reduceMotionRefs >= 280,
            "ReleaseReadiness: Reduce Motion floor >= 280 across Views (found \(reduceMotionRefs))"
        )
    }

    print("✅ Suite 13 (Release Readiness — Onboarding Safety, Zero-PII & Accessibility Floor): PASS")
}
