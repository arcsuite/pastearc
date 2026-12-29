import Foundation
import ContentIntelligence
import CoreModels

/// Suite 10: End-to-End Input × Action Matrix Verifier for the Shake Wheel (Phase 4).
@MainActor
func runShakeWheelEndToEndMatrixSuite(check: (Bool, String) -> Void) throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pastearc-verifier-matrix-e2e-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    func makeSampleFile(_ name: String, content: String = "sample") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    let png1 = try makeSampleFile("photo.png")
    let jpg2 = try makeSampleFile("photo2.jpg")
    let pdf1 = try makeSampleFile("report.pdf")
    let pdf2 = try makeSampleFile("appendix.pdf")
    let mdFile = try makeSampleFile("notes.md", content: "# Title\nHello world")
    let svgFile = try makeSampleFile("icon.svg", content: "<svg></svg>")
    let csvFile = try makeSampleFile("data.csv", content: "name,score\nAlice,95\nBob,88")
    let xlsxFile = try makeSampleFile("sheet.xlsx")
    let zipFile = try makeSampleFile("bundle.zip")
    let folderURL = dir.appendingPathComponent("ProjectFolder", isDirectory: true)
    try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
    let mp4File = try makeSampleFile("clip.mp4")
    let mp3File = try makeSampleFile("track.mp3")
    let binFile = try makeSampleFile("package.bin")
    let risFile = try makeSampleFile("pubmed.ris", content: "TY  - JOUR\nTI  - Sample Study\nAU  - Smith, Jane\nPY  - 2026\nDO  - 10.1000/test.1\nER  - \n")
    let bibFile = try makeSampleFile("scholar.bib", content: "@article{smith2026,\n  author = {Smith, Jane},\n  title = {Sample Study},\n  year = {2026}\n}\n")

    let fixtures: [(label: String, item: ClipItem)] = [
        ("singlePng", ClipItem(contentHash: "m-png1", kind: .file, plainTextPreview: "photo.png", fileURLStrings: [png1.absoluteString])),
        ("multiImages", ClipItem(contentHash: "m-imgs", kind: .file, plainTextPreview: "photo.png, photo2.jpg", fileURLStrings: [png1.absoluteString, jpg2.absoluteString])),
        ("singlePDF", ClipItem(contentHash: "m-pdf1", kind: .file, plainTextPreview: "report.pdf", fileURLStrings: [pdf1.absoluteString])),
        ("multiPDF", ClipItem(contentHash: "m-pdfs", kind: .file, plainTextPreview: "report.pdf, appendix.pdf", fileURLStrings: [pdf1.absoluteString, pdf2.absoluteString])),
        ("markdownDoc", ClipItem(contentHash: "m-md", kind: .file, plainTextPreview: "notes.md", fileURLStrings: [mdFile.absoluteString])),
        ("svgDoc", ClipItem(contentHash: "m-svg", kind: .file, plainTextPreview: "icon.svg", fileURLStrings: [svgFile.absoluteString])),
        ("csvFile", ClipItem(contentHash: "m-csv", kind: .file, plainTextPreview: "data.csv", fileURLStrings: [csvFile.absoluteString])),
        ("xlsxFile", ClipItem(contentHash: "m-xlsx", kind: .file, plainTextPreview: "sheet.xlsx", fileURLStrings: [xlsxFile.absoluteString])),
        ("zipFile", ClipItem(contentHash: "m-zip", kind: .file, plainTextPreview: "bundle.zip", fileURLStrings: [zipFile.absoluteString])),
        ("realFolder", ClipItem(contentHash: "m-dir", kind: .file, plainTextPreview: "ProjectFolder", fileURLStrings: [folderURL.absoluteString])),
        ("videoFile", ClipItem(contentHash: "m-mp4", kind: .file, plainTextPreview: "clip.mp4", fileURLStrings: [mp4File.absoluteString])),
        ("audioFile", ClipItem(contentHash: "m-mp3", kind: .file, plainTextPreview: "track.mp3", fileURLStrings: [mp3File.absoluteString])),
        ("genericFile", ClipItem(contentHash: "m-bin", kind: .file, plainTextPreview: "package.bin", fileURLStrings: [binFile.absoluteString])),
        ("citationSingle", ClipItem(contentHash: "m-cit1", kind: .file, plainTextPreview: "pubmed.ris", fileURLStrings: [risFile.absoluteString])),
        ("citationBatch", ClipItem(contentHash: "m-citb", kind: .file, plainTextPreview: "pubmed.ris, scholar.bib", fileURLStrings: [risFile.absoluteString, bibFile.absoluteString])),
        ("citationClipboard", ClipItem(contentHash: "m-citt", kind: .plainText, plainTextPreview: "@article{smith2026,\n  author = {Smith, Jane},\n  title = {Sample Study},\n  year = {2026}\n}")),
        ("plainProse", ClipItem(contentHash: "m-txt", kind: .plainText, plainTextPreview: "  First line of sample prose\nSecond line here  ")),
        ("plainCSV", ClipItem(contentHash: "m-pcsv", kind: .plainText, plainTextPreview: "name,role,score\nAlice,Eng,95\nBob,Design,92")),
        ("richText", ClipItem(contentHash: "m-rtf", kind: .richText, plainTextPreview: "Formatted announcement paragraph")),
        ("urlClip", ClipItem(contentHash: "m-url", kind: .url, plainTextPreview: "https://" + "pastearc.app/guide?utm_source=demo&page=2&lang=en")),
        ("codeJSON", ClipItem(contentHash: "m-json", kind: .code, plainTextPreview: "{\"status\":\"ok\",\"count\":42,\"tags\":[\"mac\",\"swift\"]}")),
        ("codeSQL", ClipItem(contentHash: "m-sql", kind: .code, plainTextPreview: "select title from docs")),
        ("codeSwift", ClipItem(contentHash: "m-swft", kind: .code, plainTextPreview: "// Greet user\nfunc greet(name: String) -> String { return \"Hi \\(name)\" }")),
        ("colorHex", ClipItem(contentHash: "m-clr", kind: .color, plainTextPreview: "#FF6B6B")),
        ("rawImage", ClipItem(contentHash: "m-img", kind: .image, plainTextPreview: "Screenshot.png"))
    ]

    let config = RadialWheelConfiguration()

    // Contract A: Zero ineligible slices on Level-1 & Level-2 across all 22 input profiles
    var totalL1Checked = 0
    var totalL2Checked = 0
    var l1Violations: [String] = []
    var l2Violations: [String] = []
    for (label, item) in fixtures {
        let l1 = config.resolvedSlices(for: item)
        if l1.count < 2 || l1.count > 8 || Set(l1).count != l1.count {
            l1Violations.append("\(label): invalid L1 count/uniqueness (\(l1.count))")
        }
        for action in l1 {
            totalL1Checked += 1
            if !RadialActionCapabilityResolver.isEligible(action, for: item) {
                l1Violations.append("\(label)/L1:\(action.rawValue)")
            }
            let subs = config.resolvedSubSlices(for: action, item: item)
            if subs.count == 1 || Set(subs).count != subs.count {
                l2Violations.append("\(label)/\(action.rawValue): invalid L2 count/uniqueness (\(subs.count))")
            }
            for sub in subs {
                totalL2Checked += 1
                if !RadialActionCapabilityResolver.isEligible(sub, for: item) {
                    l2Violations.append("\(label)/L2:\(action.rawValue)->\(sub.rawValue)")
                }
            }
        }
    }
    check(l1Violations.isEmpty, "Matrix Contract A (L1): zero ineligible slices across \(fixtures.count) profiles (\(totalL1Checked) L1 slots checked; violations: \(l1Violations))")
    check(l2Violations.isEmpty, "Matrix Contract A (L2): zero ineligible or single-item submenus (\(totalL2Checked) L2 slots checked; violations: \(l2Violations))")

    // Contract B: Deterministic transform execution across every reachable L1 & L2 action
    let deterministicLabels: Set<String> = ["urlClip", "codeJSON", "codeSQL", "codeSwift", "colorHex", "plainProse", "plainCSV"]
    var deterministicExecuted = 0
    var deterministicFailures: [String] = []
    for (label, item) in fixtures where deterministicLabels.contains(label) {
        let l1 = config.resolvedSlices(for: item)
        let reachable = Set(l1 + l1.flatMap { config.resolvedSubSlices(for: $0, item: item) })
        for action in reachable {
            let outcome: RadialTransformOutcome? =
                RadialActionEngine.transformURL(action: action, rawText: item.plainTextPreview)
                ?? RadialActionEngine.transformCode(action: action, rawText: item.plainTextPreview)
                ?? RadialActionEngine.transformColor(action: action, rawText: item.plainTextPreview)
                ?? RadialActionEngine.transformText(action: action, rawText: item.plainTextPreview)
            guard let outcome else { continue }
            deterministicExecuted += 1
            if outcome.isError || outcome.feedbackLabel.isEmpty {
                deterministicFailures.append("\(label)/\(action.rawValue): error=\(outcome.isError), label='\(outcome.feedbackLabel)'")
            } else if action.producesClipboardPayload && (outcome.text?.isEmpty ?? true) {
                deterministicFailures.append("\(label)/\(action.rawValue): empty clipboard payload")
            }
        }
    }
    check(deterministicExecuted >= 35, "Matrix Contract B: executed >= 35 reachable deterministic transforms (ran \(deterministicExecuted))")
    check(deterministicFailures.isEmpty, "Matrix Contract B: zero errors or empty outputs on reachable deterministic actions (failures: \(deterministicFailures))")

    // Contract C: Cross-type chaining wheel adaptation (Image -> OCR Text, Text -> .md File)
    let rawImageItem = fixtures.first(where: { $0.label == "rawImage" })!.item
    let ocrChainedText = ClipItem(contentHash: "m-ocr-out", kind: .plainText, plainTextPreview: "Extracted OCR paragraph")
    check(
        RadialWheelCategory.from(item: rawImageItem) == .image &&
        RadialWheelCategory.from(item: ocrChainedText) == .plainText &&
        config.resolvedSlices(for: ocrChainedText).contains(.textTitleCase),
        "Matrix Contract C: Image -> OCR Text chain adapts wheel category and slices to .plainText"
    )
    let proseItem = fixtures.first(where: { $0.label == "plainProse" })!.item
    let mdChainedFile = fixtures.first(where: { $0.label == "markdownDoc" })!.item
    check(
        RadialWheelCategory.from(item: proseItem) == .plainText &&
        RadialWheelCategory.from(item: mdChainedFile) == .pdfDocs &&
        config.resolvedSlices(for: mdChainedFile).contains(.fileExtractText),
        "Matrix Contract C: PlainText -> .md File chain adapts wheel category and slices to .pdfDocs"
    )

    // Contract D: Custom Studio mismatch check — assign incompatible actions across every category
    var customStudioConfig = RadialWheelConfiguration()
    let mismatchedActions: [RadialMorphAction] = [
        .fileOCRPDF, .fileVideoCompress, .fileUnzipArchive,
        .fileCopyFolderTree, .codeFormatSQL, .fileConvertXLSXToCSV
    ]
    for category in RadialWheelCategory.allCases {
        customStudioConfig.slicesByKind[category.rawValue] = mismatchedActions
    }
    var mismatchLeaks: [String] = []
    for (label, item) in fixtures {
        let resolved = customStudioConfig.resolvedSlices(for: item)
        for action in resolved {
            if !RadialActionCapabilityResolver.isEligible(action, for: item) {
                mismatchLeaks.append("\(label):\(action.rawValue)")
            }
        }
    }
    check(mismatchLeaks.isEmpty, "Matrix Contract D (Custom Studio Guard): zero ineligible slices leaked across all \(fixtures.count) profiles (leaks: \(mismatchLeaks))")

    // Contract E: Zero self-conversion loops + automatic Level-1/Level-2 submenu sibling promotion
    let pngClip = fixtures.first(where: { $0.label == "singlePng" })!.item
    let pngL1 = config.resolvedSlices(for: pngClip)
    let pngSubs = config.resolvedSubSlices(for: .imageCompressJPEG, item: pngClip)
    check(!pngL1.contains(.imageConvertPNG), "Matrix Contract E: .png L1 excludes self-conversion imageConvertPNG")
    check(pngL1.contains(.imageCompressJPEG), "Matrix Contract E: .png L1 promotes sibling imageCompressJPEG into conversion slot")
    check(pngSubs == [.imageCompressJPEG, .imageConvertAVIF, .imageConvertHEIC, .imageConvertTIFF], "Matrix Contract E: .png promoted sibling inherits eligible L2 image format submenu")

    let jpgClip = ClipItem(contentHash: "m-jpg1", kind: .file, plainTextPreview: "photo2.jpg", fileURLStrings: [jpg2.absoluteString])
    check(RadialActionCapabilityResolver.isEligible(.imageCompressJPEG, for: jpgClip), "Matrix Contract E: .jpg keeps lossy JPEG 70% compression eligible")
    check(RadialActionCapabilityResolver.isEligible(.imageConvertPNG, for: rawImageItem), "Matrix Contract E: raw clipboard image keeps Convert to PNG eligible")

    let avifFile = try makeSampleFile("hero.avif")
    let heicFile = try makeSampleFile("snap.heic")
    let tiffFile = try makeSampleFile("scan.tiff")
    let docxFile = try makeSampleFile("draft.docx")
    let htmlFile = try makeSampleFile("index.html", content: "<html><body>hi</body></html>")
    let m4aFile = try makeSampleFile("voice.m4a")
    let wavFile = try makeSampleFile("master.wav")
    let enwFile = try makeSampleFile("ref.enw", content: "%0 Journal Article\n%T Test\n")
    let cslFile = try makeSampleFile("ref.csljson", content: "[{\"title\":\"Test\"}]")

    let selfConversionCases: [(String, ClipItem, RadialMorphAction)] = [
        (".avif", ClipItem(contentHash: "sc-avif", kind: .file, plainTextPreview: "hero.avif", fileURLStrings: [avifFile.absoluteString]), .imageConvertAVIF),
        (".heic", ClipItem(contentHash: "sc-heic", kind: .file, plainTextPreview: "snap.heic", fileURLStrings: [heicFile.absoluteString]), .imageConvertHEIC),
        (".tiff", ClipItem(contentHash: "sc-tiff", kind: .file, plainTextPreview: "scan.tiff", fileURLStrings: [tiffFile.absoluteString]), .imageConvertTIFF),
        (".md", mdChainedFile, .fileConvertToMarkdown),
        (".docx", ClipItem(contentHash: "sc-docx", kind: .file, plainTextPreview: "draft.docx", fileURLStrings: [docxFile.absoluteString]), .fileConvertToDOCX),
        (".html", ClipItem(contentHash: "sc-html", kind: .file, plainTextPreview: "index.html", fileURLStrings: [htmlFile.absoluteString]), .fileConvertToHTML),
        (".m4a", ClipItem(contentHash: "sc-m4a", kind: .file, plainTextPreview: "voice.m4a", fileURLStrings: [m4aFile.absoluteString]), .fileAudioConvertM4A),
        (".wav", ClipItem(contentHash: "sc-wav", kind: .file, plainTextPreview: "master.wav", fileURLStrings: [wavFile.absoluteString]), .fileAudioConvertWAV),
        (".ris", fixtures.first(where: { $0.label == "citationSingle" })!.item, .citationToRIS),
        (".bib", ClipItem(contentHash: "sc-bib", kind: .file, plainTextPreview: "scholar.bib", fileURLStrings: [bibFile.absoluteString]), .citationToBibTeX),
        (".csljson", ClipItem(contentHash: "sc-csl", kind: .file, plainTextPreview: "ref.csljson", fileURLStrings: [cslFile.absoluteString]), .citationToCSLJSON),
        (".enw", ClipItem(contentHash: "sc-enw", kind: .file, plainTextPreview: "ref.enw", fileURLStrings: [enwFile.absoluteString]), .citationToENW)
    ]
    var selfConvViolations: [String] = []
    for (extLabel, clip, redundantAction) in selfConversionCases {
        if RadialActionCapabilityResolver.isEligible(redundantAction, for: clip) {
            selfConvViolations.append("\(extLabel):\(redundantAction.rawValue)")
        }
    }
    check(selfConvViolations.isEmpty, "Matrix Contract E: zero self-conversion actions eligible across 12 file formats (violations: \(selfConvViolations))")

    let mdL1 = config.resolvedSlices(for: mdChainedFile)
    let mdSubs = config.resolvedSubSlices(for: .fileConvertToDOCX, item: mdChainedFile)
    check(!mdL1.contains(.fileConvertToMarkdown) && mdL1.contains(.fileConvertToDOCX), "Matrix Contract E: .md L1 excludes To .md and promotes To .docx")
    check(mdSubs == [.fileConvertToDOCX, .fileConvertToHTML], "Matrix Contract E: .md promoted To .docx inherits L2 [To .docx, To .html]")

    let risClip = fixtures.first(where: { $0.label == "citationSingle" })!.item
    let risL1 = config.resolvedSlices(for: risClip)
    let risSubs = config.resolvedSubSlices(for: .citationToBibTeX, item: risClip)
    check(!risL1.contains(.citationToRIS) && risL1.contains(.citationToBibTeX), "Matrix Contract E: .ris L1 excludes To .ris and promotes To .bib")
    check(risSubs == [.citationToBibTeX, .citationToEndNoteXML, .citationToCSLJSON, .citationReadingNoteMD], "Matrix Contract E: .ris promoted To .bib inherits eligible L2 citation formats")

    let richTextItem = fixtures.first(where: { $0.label == "richText" })!.item
    check(!config.resolvedSlices(for: proseItem).contains(.textPlain), "Matrix Contract E: plain text excludes redundant Strip Formatting (textPlain)")
    check(config.resolvedSlices(for: richTextItem).contains(.textPlain), "Matrix Contract E: rich text retains Strip Formatting (textPlain)")

    print("✅ Suite 10 (Shake Wheel End-to-End Input × Action Matrix — \(fixtures.count) profiles, \(totalL1Checked) L1 / \(totalL2Checked) L2 slots, \(deterministicExecuted) transforms): PASS")
}
