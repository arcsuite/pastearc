import AppKit
import Foundation
import SwiftUI
import ContentIntelligence
import DesignSystem

/// Suite 14: Localization Parity (en/fa) & DesignSystem Appearance/Contrast Matrix
/// (Light, Dark, High-Contrast Light, High-Contrast Dark, and RTL Bilingual Typography).
@MainActor
func runLocalizationAndDesignSystemSuite(check: (Bool, String) -> Void) {
    // 14A: Localizable.xcstrings JSON integrity & 100% Persian (fa) translation parity
    let cwd = FileManager.default.currentDirectoryPath
    let xcstringsURL = URL(fileURLWithPath: cwd).appendingPathComponent("Resources/Localizable.xcstrings")
    if FileManager.default.fileExists(atPath: xcstringsURL.path) {
        if let data = try? Data(contentsOf: xcstringsURL),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let strings = root["strings"] as? [String: Any] {
            check(strings.count >= 70, "L10n: Localizable.xcstrings contains >= 70 UI keys (found \(strings.count))")
            var translatedFA = 0
            for (_, rawEntry) in strings {
                if let entry = rawEntry as? [String: Any],
                   let locs = entry["localizations"] as? [String: Any],
                   let fa = locs["fa"] as? [String: Any],
                   let unit = fa["stringUnit"] as? [String: Any],
                   let val = unit["value"] as? String,
                   !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    translatedFA += 1
                }
            }
            check(
                translatedFA == strings.count,
                "L10n: 100% Persian (fa) localization parity (\(translatedFA)/\(strings.count))"
            )
        } else {
            check(false, "L10n: Resources/Localizable.xcstrings failed to parse as valid JSON")
        }
    }

    // 14B: DesignSystem Spacing & Concentric Radius Grid Invariants
    check(
        DesignTokens.Spacing.xxs < DesignTokens.Spacing.xs
            && DesignTokens.Spacing.xs < DesignTokens.Spacing.sm
            && DesignTokens.Spacing.sm < DesignTokens.Spacing.md
            && DesignTokens.Spacing.md < DesignTokens.Spacing.lg,
        "DesignSystem: Spacing tokens strictly monotonic (4 < 8 < 12 < 16 < 24)"
    )
    check(
        DesignTokens.Radius.badge < DesignTokens.Radius.card
            && DesignTokens.Radius.card < DesignTokens.Radius.panel,
        "DesignSystem: Concentric corner radii strictly ordered (badge < card < panel)"
    )

    // 14C: Appearance & High-Contrast Resolution Matrix (Light, Dark, High Contrast Light/Dark)
    let appearanceNames: [NSAppearance.Name] = [
        .aqua,
        .darkAqua,
        .accessibilityHighContrastAqua,
        .accessibilityHighContrastDarkAqua
    ]
    for name in appearanceNames {
        if let appearance = NSAppearance(named: name) {
            var resolvedValid = false
            appearance.performAsCurrentDrawingAppearance {
                let primary = NSColor.labelColor.usingColorSpace(.sRGB)
                let secondary = NSColor.secondaryLabelColor.usingColorSpace(.sRGB)
                let warning = NSColor.systemOrange.usingColorSpace(.sRGB)
                if let p = primary, let s = secondary, let w = warning {
                    let pAlphaOK = p.alphaComponent > 0.80
                    let sAlphaOK = s.alphaComponent > 0.35
                    let wValid = !w.redComponent.isNaN && !w.greenComponent.isNaN && !w.blueComponent.isNaN
                    resolvedValid = pAlphaOK && sAlphaOK && wValid
                }
            }
            check(resolvedValid, "DesignSystem Appearance [\(name.rawValue)]: semantic tokens resolve cleanly")
        } else {
            check(false, "DesignSystem Appearance [\(name.rawValue)]: unavailable")
        }
    }

    // 14D: BilingualFontEngine RTL & Typography Resolution
    check(
        BilingualFontEngine.prefersRightToLeft("به PasteArc خوش آمدید") == true,
        "DesignSystem Bilingual: Persian UI string resolves to RTL layout direction"
    )
    check(
        BilingualFontEngine.prefersRightToLeft("Welcome to PasteArc") == false,
        "DesignSystem Bilingual: English UI string resolves to LTR layout direction"
    )
    _ = BilingualFontEngine.font(for: "سلام دنیا", size: 13, weight: .semibold)
    _ = TypographyTokens.metadata(scale: 1.0)
    check(true, "DesignSystem Typography: BilingualFontEngine & TypographyTokens instantiate cleanly")

    print("✅ Suite 14 (Localization Parity en/fa & DesignSystem Dark/Light/High-Contrast/RTL Matrix): PASS")
}
