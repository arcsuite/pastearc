import Foundation
import Testing
@testable import CoreModels

@Suite("CoreModels Foundation Tests")
struct CoreModelsTests {
    @Test("ClipItem computes characterCount and expiration accurately")
    func clipItemMetadata() {
        let pastDate = Date().addingTimeInterval(-60)
        let expired = ClipItem(
            contentHash: "abc123",
            kind: .plainText,
            plainTextPreview: "Hello PasteArc",
            expiresAt: pastDate
        )
        #expect(expired.characterCount == 14)
        #expect(expired.isExpired == true)

        let permanent = ClipItem(
            contentHash: "def456",
            kind: .code,
            plainTextPreview: "let x = 1",
            isPinned: true
        )
        #expect(permanent.isExpired == false)
        #expect(permanent.isPinned == true)
    }

    @Test("RetentionPolicy intervals match specifications")
    func retentionPolicyIntervals() {
        #expect(RetentionPolicy.oneDay.timeInterval == 86_400.0)
        #expect(RetentionPolicy.sevenDays.timeInterval == 604_800.0)
        #expect(RetentionPolicy.forever.timeInterval == nil)
    }

    @Test("SurfaceAppearanceStyle exposes Liquid Glass & Solid and ClipboardViewMode exposes all modes")
    func focusedSurfaceAndAppearance() {
        #expect(SurfaceAppearanceStyle.allCases == [.liquidGlass, .solid])
        #expect(ClipboardViewMode.allCases == [.horizontalGrid, .compactList, .splitList])
    }

    @Test("ShortcutConfiguration detects conflicts and flags macOS 15+ Option+Shift restriction")
    func shortcutValidation() {
        let restricted = KeyCombo(
            keyCode: 9,
            modifiers: KeyCombo.optionFlag | KeyCombo.shiftFlag,
            keyLabel: "V"
        )
        #expect(restricted.isRestrictedOnModernMacOS == true)

        let validDefault = KeyCombo.defaultCombo(for: .togglePanel)
        #expect(validDefault.isRestrictedOnModernMacOS == false)
        #expect(validDefault.displayString == "⇧⌘V")

        let config = ShortcutConfiguration()
        #expect(config.conflictingAction(for: validDefault, excluding: .copyLatestPlainText) == .togglePanel)
        #expect(config.conflictingAction(for: validDefault, excluding: .togglePanel) == nil)

        let ghostDefault = KeyCombo.defaultCombo(for: .inlineGhostPaste)
        #expect(ghostDefault.displayString == "⌃⌥V")
        #expect(ghostDefault.isRestrictedOnModernMacOS == false)
        #expect(config.conflictingAction(for: ghostDefault, excluding: .inlineGhostPaste) == nil)
    }

    @Test("RadialWheelConfiguration supports per-kind customization, bounds, reordering, and reset")
    func radialWheelCustomization() {
        var config = RadialWheelConfiguration()
        let initialImages = config.slices(for: RadialWheelCategory.image)
        #expect(initialImages.count >= 2 && initialImages.count <= RadialWheelConfiguration.maxSlices)
        #expect(initialImages.contains(.imageResize50))
        #expect(initialImages.contains(.imageConvertPNG))

        config.addAction(.imageExtractPalette, to: RadialWheelCategory.image)
        #expect(config.slices(for: RadialWheelCategory.image).contains(.imageExtractPalette))

        let firstBefore = config.slices(for: RadialWheelCategory.image)[0]
        let secondBefore = config.slices(for: RadialWheelCategory.image)[1]
        config.moveAction(in: RadialWheelCategory.image, fromIndex: 0, toIndex: 1)
        #expect(config.slices(for: RadialWheelCategory.image)[0] == secondBefore)
        #expect(config.slices(for: RadialWheelCategory.image)[1] == firstBefore)

        for action in config.slices(for: RadialWheelCategory.color) {
            config.removeAction(action, from: RadialWheelCategory.color)
        }
        #expect(config.slices(for: RadialWheelCategory.color).count == RadialWheelConfiguration.minSlices)

        config.resetKind(ClipContentKind.color)
        #expect(config.slices(for: RadialWheelCategory.color) == RadialWheelConfiguration.defaultSlices(for: RadialWheelCategory.color))
    }

    @Test("SearchTextNormalizer unifies Persian/Arabic variants, ZWNJ, digits, and multi-token app queries")
    func bilingualSearchNormalization() {
        #expect(SearchTextNormalizer.normalize("كتابِ فارسی ۱۲۳") == "کتاب فارسی 123")
        #expect(SearchTextNormalizer.compact("می‌خواهم") == SearchTextNormalizer.compact("میخواهم"))

        let persianClip = ClipItem(
            contentHash: "fa-1",
            kind: .plainText,
            plainTextPreview: "من می‌خواهم کتاب ۱۲۳ را بخرم",
            sourceAppName: "Google Chrome"
        )
        #expect(SearchTextNormalizer.matches(query: "میخواهم كتاب 123", in: persianClip) == true)
        #expect(SearchTextNormalizer.matches(query: "chrome کتاب", in: persianClip) == true)
        #expect(SearchTextNormalizer.matches(query: "safari کتاب", in: persianClip) == false)

        let ocrClip = ClipItem(
            contentHash: "ocr-1",
            kind: .image,
            plainTextPreview: "Image 1200x800",
            sourceAppName: "Preview",
            ocrText: "فاکتور پرداخت شماره ۴۵۶"
        )
        #expect(SearchTextNormalizer.matches(query: "فاكتور 456", in: ocrClip) == true)
    }

    @Test("SequenceSmartSplitter splits multi-line, CSV/TSV matrix with per-gap Tab/Enter, and delimited lists")
    func sequenceSmartSplitter() {
        let lines = SequenceSmartSplitter.split(text: "First\nSecond\nThird")
        #expect(lines.count == 3)
        #expect(lines.map(\.displayPreview) == ["First", "Second", "Third"])

        let matrix = SequenceSmartSplitter.split(text: "Alice\t100\nBob\t200")
        #expect(matrix.count == 4)
        #expect(matrix[0].effectiveText == "Alice")
        #expect(matrix[0].gapDelimiterOverride == .tab)
        #expect(matrix[1].effectiveText == "100")
        #expect(matrix[1].gapDelimiterOverride == .enter)
        #expect(matrix[2].effectiveText == "Bob")
        #expect(matrix[2].gapDelimiterOverride == .tab)
        #expect(matrix[3].effectiveText == "200")
        #expect(matrix[3].gapDelimiterOverride == nil)

        let commaList = SequenceSmartSplitter.split(text: "alpha, beta, gamma")
        #expect(commaList.count == 3)
        #expect(commaList.compactMap(\.effectiveText) == ["alpha", "beta", "gamma"])
    }

    @Test("SequenceBundleFormatter outputs Numbered, Bullet, Markdown Table, and JSON Array cleanly")
    func sequenceBundleFormatter() {
        let inputs = ["One", "Two", "Three"]
        #expect(SequenceBundleFormatter.format(texts: inputs, format: .numberedList) == "1. One\n2. Two\n3. Three")
        #expect(SequenceBundleFormatter.format(texts: inputs, format: .bulletList) == "• One\n• Two\n• Three")

        let mdTable = SequenceBundleFormatter.format(texts: inputs, format: .markdownTable)
        #expect(mdTable.contains("| # | Item |"))
        #expect(mdTable.contains("| 2 | Two |"))

        let jsonStr = SequenceBundleFormatter.format(texts: inputs, format: .jsonArray)
        #expect(jsonStr.contains("\"One\"") && jsonStr.contains("\"Three\""))
    }

    @Test("DragShakeDetector rejects micro-jitter and triggers on rapid horizontal reversals")
    func dragShakeDetectorBehavior() {
        var detector = DragShakeDetector()
        let sens = RadialShakeSensitivity.balanced

        var triggered = false
        for i in 0..<20 {
            if detector.record(point: CGPoint(x: Double(i) * 1.5, y: 100), timestamp: Double(i) * 0.02, sensitivity: sens) {
                triggered = true
            }
        }
        #expect(triggered == false)

        detector.reset()
        let swingPoints: [(CGFloat, TimeInterval)] = [
            (200, 1.00), (260, 1.04), (190, 1.09), (270, 1.14), (185, 1.19), (265, 1.24)
        ]
        var detectedShake = false
        for (x, t) in swingPoints {
            if detector.record(point: CGPoint(x: x, y: 300), timestamp: t, sensitivity: sens) {
                detectedShake = true
                break
            }
        }
        #expect(detectedShake == true)
    }

    @Test("RadialWheelHitTestEngine accurately classifies center hub, Level-1 slices, Level-2 fan, forgiveness corridor, and dwell easing")
    func radialWheelHitTestAndDwellCurve() {
        #expect(RadialWheelHitTestEngine.hitTest(dx: 10, dy: -15, sliceCount: 6) == .centerHub)
        #expect(RadialWheelHitTestEngine.hitTest(dx: 0, dy: -100, sliceCount: 4) == .level1Slice(index: 0))
        #expect(RadialWheelHitTestEngine.hitTest(dx: 100, dy: 0, sliceCount: 4) == .level1Slice(index: 1))
        #expect(RadialWheelHitTestEngine.hitTest(dx: 0, dy: 100, sliceCount: 4) == .level1Slice(index: 2))
        #expect(RadialWheelHitTestEngine.hitTest(dx: -100, dy: 0, sliceCount: 4) == .level1Slice(index: 3))
        #expect(RadialWheelHitTestEngine.hitTest(dx: 0, dy: -180, sliceCount: 4) == .outside)

        let subHit = RadialWheelHitTestEngine.hitTest(
            dx: 20,
            dy: -185,
            sliceCount: 4,
            activeSubmenuParentIndex: 0,
            submenuCount: 2
        )
        #expect(subHit == .level2SubSlice(parentIndex: 0, subIndex: 1))

        let corridorHit = RadialWheelHitTestEngine.hitTest(
            dx: 124,
            dy: -138,
            sliceCount: 4,
            activeSubmenuParentIndex: 0,
            submenuCount: 2
        )
        #expect(corridorHit == .level2ForgivenessCorridor)

        #expect(RadialWheelHitTestEngine.easedDwellProgress(elapsed: 0.20, graceDelay: 0.32, fillDuration: 0.78).eased == 0)
        let mid = RadialWheelHitTestEngine.easedDwellProgress(elapsed: 0.32 + 0.39, graceDelay: 0.32, fillDuration: 0.78)
        #expect(abs(mid.eased - 0.5) < 0.001)
        let done = RadialWheelHitTestEngine.easedDwellProgress(elapsed: 1.50, graceDelay: 0.32, fillDuration: 0.78)
        #expect(done.raw == 1.0 && done.eased == 1.0)
    }

    @Test("RadialMorphDeltaFormatter formats byte and character transformation deltas cleanly")
    func radialMorphDeltaFormatter() {
        let byteDelta = RadialMorphDeltaFormatter.formatByteDelta(before: 2_000_000, after: 250_000)
        #expect(byteDelta.contains("→"))
        #expect(byteDelta.contains("-88%"))

        let charDelta = RadialMorphDeltaFormatter.formatCharDelta(before: 100, after: 40)
        #expect(charDelta == "100 → 40 chars (-60%)")

        let sameCharDelta = RadialMorphDeltaFormatter.formatCharDelta(before: 42, after: 42)
        #expect(sameCharDelta == "42 chars")
    }

    @Test("ContextPasteRulesEngine matches destination apps case-insensitively and respects enabled state")
    func contextPasteRulesMatching() {
        let rules = ContextPasteRulesEngine.defaultRules
        let termFile = ContextPasteRulesEngine.match(for: .file, destinationBundleID: "com.apple.Terminal", rules: rules)
        #expect(termFile?.action == .shellEscapePath)

        let figmaColor = ContextPasteRulesEngine.match(for: .color, destinationBundleID: "com.figma.desktop", rules: rules)
        #expect(figmaColor?.action == .colorToHex)

        let slackURL = ContextPasteRulesEngine.match(for: .url, destinationBundleID: "com.tinyspeck.slackmacgap", rules: rules)
        #expect(slackURL?.action == .stripURLTrackers)

        let noMatch = ContextPasteRulesEngine.match(for: .image, destinationBundleID: "com.apple.Terminal", rules: rules)
        #expect(noMatch == nil)

        var disabledRules = rules
        for idx in disabledRules.indices { disabledRules[idx].isEnabled = false }
        #expect(ContextPasteRulesEngine.match(for: .file, destinationBundleID: "com.apple.Terminal", rules: disabledRules) == nil)
    }
}
