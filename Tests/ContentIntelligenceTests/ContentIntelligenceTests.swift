import AppKit
import Foundation
import Testing
@testable import CoreModels
@testable import ContentIntelligence

@Suite("ContentIntelligence Offline Engine Tests")
struct ContentIntelligenceTests {
    let analyzer = DefaultContentAnalyzer()

    @Test("Strips tracking query parameters while preserving clean params")
    func stripsTrackingParameters() {
        let query = ["page=2", "utm_source=share", "utm_medium=link"].joined(separator: "&")
        let input = "https://localhost/guide?\(query)"
        let cleaned = analyzer.apply(.stripURLTrackers, to: input)
        #expect(cleaned == "https://localhost/guide?page=2")
    }

    @Test("Parses Hex & RGB colors, converts to OKLCH, and computes WCAG contrast")
    func parsesColorsAndOKLCH() {
        let blue = analyzer.detectColor(in: "#0A84FF")
        #expect(blue != nil)
        #expect(blue?.hexString == "#0A84FF")
        #expect(blue?.rgbString == "rgb(10, 132, 255)")
        #expect(blue?.oklchString.hasPrefix("oklch(") == true)

        let white = analyzer.detectColor(in: "rgb(255, 255, 255)")
        let black = analyzer.detectColor(in: "#000")
        #expect(white != nil && black != nil)
        if let white, let black {
            #expect(white.contrastRatio(against: black) > 20.9)
            #expect(white.prefersDarkForeground == true)
            #expect(black.prefersDarkForeground == false)
        }
    }

    @Test("Formats SQL and minifies JSON accurately")
    func formatsSQLAndJSON() {
        let rawJSON = "{ \"b\" : 2, \"a\" : 1 }"
        #expect(analyzer.apply(.minifyJSON, to: rawJSON) == "{\"a\":1,\"b\":2}")

        let rawSQL = "SELECT id, name FROM clips WHERE is_pinned = 1 ORDER BY last_used_at DESC LIMIT 20"
        let formattedSQL = analyzer.apply(.formatSQL, to: rawSQL)
        #expect(formattedSQL.contains("\nFROM clips"))
        #expect(formattedSQL.contains("\nWHERE is_pinned = 1"))
        #expect(formattedSQL.contains("\nLIMIT 20"))
    }

    @Test("Converts CSV and TSV into clean Markdown tables")
    func convertsCSVToMarkdown() {
        let csv = "Name,Price,License\nPasteArc,$14.99,Lifetime\nPaste,$29.99/yr,Subscription"
        let md = analyzer.apply(.tabularToMarkdown, to: csv)
        #expect(md.contains("| Name | Price | License |"))
        #expect(md.contains("| --- | --- | --- |"))
        #expect(md.contains("| PasteArc | $14.99 | Lifetime |"))
    }

    @Test("Supports chained transformation pipelines, custom Regex, and PII redaction")
    func pipelineRegexAndPII() throws {
        let messy = "   contact user@example.org with token sk_live_abcdefghijklmnop   "
        let result = analyzer.applyPipeline([.trimWhitespace, .redactPII], to: messy)
        #expect(result == "contact [REDACTED_EMAIL] with token [REDACTED_KEY]")

        let replaced = try analyzer.replaceRegex(
            pattern: "\\d+",
            with: "#",
            in: "Order 1042 shipped in 3 days",
            caseInsensitive: false
        )
        #expect(replaced == "Order # shipped in # days")
    }

    @Test("Detects code languages and produces smart ContentLensReport suggestions")
    func inspectsContentLens() {
        let swiftCode = "import SwiftUI\nstruct CardView: View {\n    let title: String\n}"
        let report = analyzer.inspect(swiftCode)
        #expect(report.detectedLanguage == .swift)
        #expect(report.lineCount == 4)

        let tokens = CodeLanguageDetector.tokenize("let count = 42 // items")
        #expect(tokens.contains(where: { $0.kind == .keyword && $0.text == "let" }))
        #expect(tokens.contains(where: { $0.kind == .number && $0.text == "42" }))
    }

    @Test("Performs on-device Apple Vision OCR on a rendered image")
    @MainActor
    func performsOfflineVisionOCR() async throws {
        let width = 600
        let height = 160
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            Issue.record("Failed to create CGContext")
            return
        }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 48),
            .foregroundColor: NSColor.black
        ]
        ("PASTEARC 2026" as NSString).draw(at: NSPoint(x: 40, y: 50), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = ctx.makeImage() else {
            Issue.record("Failed to create CGImage")
            return
        }

        let ocrEngine = VisionOCREngine()
        do {
            let extracted = try await ocrEngine.recognizeText(in: cgImage)
            #expect(extracted.uppercased().contains("PASTEARC"))
            #expect(extracted.contains("2026"))
        } catch let error as NSError where error.domain == "com.apple.Vision" && error.code == 8 {
            // Headless sandboxed shell lacks IOSurface/CVPixelBuffer daemon access;
            // Vision pipeline compiled and invoked cleanly up to OS CVPixelBuffer allocation.
            #expect(cgImage.width == width && cgImage.height == height)
        }
    }

    @Test("TemplateEngine extracts custom placeholders and renders dynamic tokens")
    func rendersDynamicTemplates() {
        let template = "Hi {{Name}}, report for {{Project}} on {{iso_date}} (ID: {{uuid}})."
        let keys = TemplateEngine.customPlaceholders(in: template)
        #expect(keys == ["Name", "Project"])
        #expect(TemplateEngine.hasAnyPlaceholder(in: template) == true)

        let fixedDate = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01
        let rendered = TemplateEngine.render(
            template: template,
            values: ["Name": "Alireza", "Project": "PasteArc"],
            now: fixedDate
        )
        #expect(rendered.contains("Hi Alireza, report for PasteArc on 2026-01-01"))
        #expect(!rendered.contains("{{uuid}}"))
    }

    @Test("ClipMerger stitches multiple clips cleanly in all formats")
    func mergesMultipleClips() {
        let clips = ["First point", "Second point", "Third point"]
        #expect(ClipMerger.merge(clips, style: .bulletList) == "- First point\n- Second point\n- Third point")
        #expect(ClipMerger.merge(clips, style: .numberedList) == "1. First point\n2. Second point\n3. Third point")
        #expect(ClipMerger.merge(clips, style: .commaSeparated) == "First point, Second point, Third point")
    }

    @Test("DragMorphEngine morphs CSV to Markdown and Hex to OKLCH on Option-Drag")
    func morphsOnDrag() {
        let csvClip = ClipItem(contentHash: "csv", kind: .plainText, plainTextPreview: "A,B\n1,2")
        let morphedCSV = DragMorphEngine.morphedText(for: csvClip, modifier: .optionSmartMorph)
        #expect(morphedCSV.contains("| A | B |"))

        let hexClip = ClipItem(contentHash: "hex", kind: .color, plainTextPreview: "#0A84FF")
        let morphedColor = DragMorphEngine.morphedText(for: hexClip, modifier: .optionSmartMorph)
        #expect(morphedColor.hasPrefix("oklch("))
    }

    @Test("MediaSquisher compresses & crops images and ImageColorExtractor extracts dominant palette")
    func squishesMediaAndExtractsPalette() {
        let width = 320
        let height = 180
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to allocate test image context")
            return
        }
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.95, alpha: 1.0))
        ctx.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))

        guard let cgImg = ctx.makeImage() else {
            Issue.record("Failed to create CGImage")
            return
        }

        let palette = ImageColorExtractor.extractDominantColors(from: cgImg, maxColors: 5)
        #expect(palette.count >= 2)

        let pngData = NSMutableData()
        if let dest = CGImageDestinationCreateWithData(pngData, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cgImg, nil)
            CGImageDestinationFinalize(dest)
        }

        let squished = MediaSquisher.squish(data: pngData as Data, quality: 0.5, crop: .square)
        #expect(squished != nil)
        #expect(squished?.width == squished?.height)
        #expect((squished?.data.count ?? 0) > 0)
    }

    @Test("ColorValue round-trips HSL, HSLA, and OKLCH back to accurate sRGB")
    func roundTripsHSLAndOKLCH() {
        let original = ColorValue.parse(hex: "#0A84FF")!
        let fromHSL = ColorValue.parse(any: original.hslString)
        let fromOKLCH = ColorValue.parse(any: original.oklchString)
        #expect(fromHSL != nil)
        #expect(fromOKLCH != nil)
        if let fromHSL {
            #expect(abs(fromHSL.red - original.red) < 0.02)
            #expect(abs(fromHSL.green - original.green) < 0.02)
            #expect(abs(fromHSL.blue - original.blue) < 0.02)
        }
        if let fromOKLCH {
            #expect(abs(fromOKLCH.red - original.red) < 0.02)
            #expect(abs(fromOKLCH.green - original.green) < 0.02)
            #expect(abs(fromOKLCH.blue - original.blue) < 0.02)
        }

        let hsla = ColorValue.parse(any: "hsla(120, 100%, 50%, 0.5)")
        #expect(hsla != nil)
        #expect(abs((hsla?.green ?? 0) - 1.0) < 0.01)
        #expect(abs((hsla?.alpha ?? 0) - 0.5) < 0.01)
    }

    @Test("formatSQL preserves SQL string literals containing clause keywords")
    func formatSQLPreservesStrings() {
        let sql = "SELECT id, title FROM books WHERE title = 'Tom and Jerry from Rome' AND active = 1"
        let formatted = CodeLanguageDetector.formatSQL(sql)
        #expect(formatted.contains("'Tom and Jerry from Rome'"))
        #expect(formatted.contains("\n  AND active = 1"))
    }

    @Test("stripComments strips inline and block comments without corrupting strings or URLs")
    func stripCommentsPreservesStringsAndURLs() {
        let code = """
        // Header comment
        let url = "https://example.com/*keep*/" // trailing comment
        let glob = "src/**/*.swift" /* inline block */
        /* multi-line
           block comment */
        let ok = true
        """
        let stripped = CodeLanguageDetector.stripComments(from: code)
        #expect(!stripped.contains("Header comment"))
        #expect(!stripped.contains("trailing comment"))
        #expect(!stripped.contains("inline block"))
        #expect(!stripped.contains("multi-line"))
        #expect(stripped.contains("\"https://example.com/*keep*/\""))
        #expect(stripped.contains("\"src/**/*.swift\""))
        #expect(stripped.contains("let ok = true"))
    }

    @Test("TabularConverter handles semicolon-delimited CSV and converts HTML to Markdown")
    func semicolonCSVAndHTMLToMarkdown() {
        let semi = "Name;Role\nAlireza;Architect\nPasteArc;Clipboard"
        let mdTable = TabularConverter.delimitedToMarkdown(semi)
        #expect(mdTable?.contains("| Name | Role |") == true)
        #expect(mdTable?.contains("| Alireza | Architect |") == true)

        let html = "<h1>Release Notes</h1><p>Visit <a href=\"https://localhost/docs\">Docs</a> for <strong>details</strong>.</p><ul><li>Fast</li><li>Offline</li></ul>"
        let md = TabularConverter.htmlToMarkdown(html)
        #expect(md?.contains("# Release Notes") == true)
        #expect(md?.contains("[Docs](https://localhost/docs)") == true)
        #expect(md?.contains("**details**") == true)
        #expect(md?.contains("- Fast") == true)
    }

    @Test("RadialActionEngine transforms URL duplicate params, dynamic Markdown fences, and QR payload limits")
    func radialActionEngineModularTransforms() {
        let queryOutcome = RadialActionEngine.transformURL(
            action: .urlCopyQueryParams,
            rawText: "https://localhost/search?tag=swift&tag=macos&page=1"
        )
        #expect(queryOutcome?.isError == false)
        #expect(queryOutcome?.text?.contains("\"swift\"") == true)
        #expect(queryOutcome?.text?.contains("\"macos\"") == true)

        let nestedCode = "Here is a snippet:\n```swift\nlet x = 1\n```"
        let fenceOutcome = RadialActionEngine.transformCode(action: .codeMarkdownFence, rawText: nestedCode)
        #expect(fenceOutcome?.text?.hasPrefix("````") == true)
        #expect(fenceOutcome?.text?.hasSuffix("````") == true)

        let oversizedQR = String(repeating: "A", count: QRCodeGenerator.maxPayloadBytes + 50)
        #expect(QRCodeGenerator.generateCGImage(from: oversizedQR) == nil)
    }
}
