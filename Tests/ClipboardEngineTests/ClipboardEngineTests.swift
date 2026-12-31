import AppKit
import Foundation
import Testing
@testable import CoreModels
@testable import ClipboardEngine
@testable import PasteDispatch

@MainActor
private final class MockPasteboard: PasteboardReading, PasteboardWriting {
    var storedURLs: [URL] = []
    var storedData: [NSPasteboard.PasteboardType: Data] = [:]
    var storedStrings: [NSPasteboard.PasteboardType: String] = [:]
    var storedTypes: [NSPasteboard.PasteboardType] = []
    var storedItems: [NSPasteboardItem] = []

    /// Tracks which pasteboard types had their data or items eagerly materialized during `extract(...)`.
    var requestedDataTypes: [NSPasteboard.PasteboardType] = []
    var didReadRawItems: Bool = false
    var didReadFileURLs: Bool = false

    func fileURLs() -> [URL] {
        didReadFileURLs = true
        return storedURLs
    }

    func data(forType type: NSPasteboard.PasteboardType) -> Data? {
        requestedDataTypes.append(type)
        return storedData[type]
    }

    func string(forType type: NSPasteboard.PasteboardType) -> String? {
        storedStrings[type]
    }

    func rawPasteboardItems() -> [NSPasteboardItem] {
        didReadRawItems = true
        return storedItems
    }

    func rawPasteboardTypes() -> [NSPasteboard.PasteboardType] {
        if !storedTypes.isEmpty { return storedTypes }
        return Array(Set(Array(storedData.keys) + Array(storedStrings.keys)))
    }

    func clearAll() {
        storedURLs.removeAll()
        storedData.removeAll()
        storedStrings.removeAll()
        storedTypes.removeAll()
        storedItems.removeAll()
        requestedDataTypes.removeAll()
        didReadRawItems = false
        didReadFileURLs = false
    }

    func writeString(_ string: String, forType type: NSPasteboard.PasteboardType) {
        storedStrings[type] = string
    }

    func writeData(_ data: Data, forType type: NSPasteboard.PasteboardType) {
        storedData[type] = data
    }

    func writeFileURLs(_ urls: [URL]) {
        storedURLs = urls
    }
}

@Suite("ClipboardEngine & SandboxPasteDispatcher Tests")
struct ClipboardEngineTests {
    @Test("Classifies color, URL, code, and plain text accurately")
    func classifiesContentKinds() {
        #expect(PasteboardContentExtractor.classifyText("#1E90FF") == .color)
        #expect(PasteboardContentExtractor.classifyText("https://apple.com/macos") == .url)
        #expect(PasteboardContentExtractor.classifyText("func greet() {\n    return\n}") == .code)
        #expect(PasteboardContentExtractor.classifyText("Just a regular sentence.") == .plainText)
    }

    @Test("Extracts and restores real file URLs without degrading to plain text")
    @MainActor
    func preservesRealFileURLs() {
        let pb = MockPasteboard()
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("pastearc-sample.txt")
        pb.storedURLs = [tempFile]

        let extracted = PasteboardContentExtractor.extract(
            from: pb,
            sourceBundleID: "com.apple.finder",
            sourceAppName: "Finder"
        )
        #expect(extracted?.kind == .file)
        #expect(extracted?.fileURLStrings == [tempFile.absoluteString])

        let clip = ClipItem(
            contentHash: "file-hash",
            kind: .file,
            plainTextPreview: extracted?.plainTextPreview ?? "",
            fileURLStrings: extracted?.fileURLStrings ?? []
        )

        let dispatcher = SandboxPasteDispatcher(pasteboard: pb)
        pb.clearAll()
        dispatcher.dispatch(PasteRequest(item: clip, asPlainText: false))

        #expect(pb.storedURLs == [tempFile])
    }

    @Test("Extracts RTF payload while keeping plain text search preview")
    @MainActor
    func extractsRichTextWithPlainPreview() {
        let pb = MockPasteboard()
        let attributed = NSAttributedString(string: "Formatted PasteArc Heading")
        let rtfData = try? attributed.data(
            from: NSRange(location: 0, length: attributed.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )

        pb.storedData[.rtf] = rtfData
        pb.storedStrings[.string] = "Formatted PasteArc Heading"

        let extracted = PasteboardContentExtractor.extract(
            from: pb,
            sourceBundleID: "com.apple.TextEdit",
            sourceAppName: "TextEdit"
        )
        #expect(extracted?.kind == .richText)
        #expect(extracted?.plainTextPreview == "Formatted PasteArc Heading")
        #expect(extracted?.binaryData != nil)
    }

    @Test("AppCompatibilityDefaults maps Adobe & Excel to Safe Mode and VMs/JetBrains to 65ms auto-paste delay")
    func compatibilityProfilesWorkCorrectly() {
        #expect(AppCompatibilityDefaults.defaultCaptureMode(forBundleID: "com.adobe.illustrator", safeModeForCreativeApps: true) == .safeTextOnly)
        #expect(AppCompatibilityDefaults.defaultCaptureMode(forBundleID: "com.adobe.Photoshop", safeModeForCreativeApps: true) == .safeTextOnly)
        #expect(AppCompatibilityDefaults.defaultCaptureMode(forBundleID: "com.microsoft.Excel", safeModeForCreativeApps: true) == .safeTextOnly)
        #expect(AppCompatibilityDefaults.defaultCaptureMode(forBundleID: "com.adobe.illustrator", safeModeForCreativeApps: false) == .full)
        #expect(AppCompatibilityDefaults.defaultCaptureMode(forBundleID: "com.apple.Notes", safeModeForCreativeApps: true) == .full)

        #expect(AppCompatibilityDefaults.recommendedAutoPasteDelayMs(forBundleID: "com.parallels.desktop.console") == 65)
        #expect(AppCompatibilityDefaults.recommendedAutoPasteDelayMs(forBundleID: "com.jetbrains.intellij") == 65)
        #expect(AppCompatibilityDefaults.recommendedAutoPasteDelayMs(forBundleID: "com.utmapp.UTM") == 65)
        #expect(AppCompatibilityDefaults.recommendedAutoPasteDelayMs(forBundleID: "com.apple.Safari") == 18)
    }

    @Test("Safe Mode for Adobe & Excel never materializes lazy PDF/TIFF/PNG/AICB representations")
    @MainActor
    func safeModeNeverMaterializesLazyProviders() {
        let pb = MockPasteboard()
        let aicbType = NSPasteboard.PasteboardType("com.adobe.illustrator.aicb")
        pb.storedTypes = [aicbType, .pdf, .tiff, .png, .string]
        pb.storedData[aicbType] = Data(repeating: 0xAA, count: 1024)
        pb.storedData[.pdf] = Data(repeating: 0xBB, count: 1024)
        pb.storedData[.tiff] = Data(repeating: 0xCC, count: 1024)
        pb.storedData[.png] = Data(repeating: 0xDD, count: 1024)
        pb.storedStrings[.string] = "Vector Layer Label"

        let extracted = PasteboardContentExtractor.extract(
            from: pb,
            sourceBundleID: "com.adobe.illustrator",
            sourceAppName: "Adobe Illustrator",
            captureMode: .safeTextOnly
        )

        #expect(extracted?.kind == .plainText)
        #expect(extracted?.plainTextPreview == "Vector Layer Label")
        #expect(pb.didReadRawItems == false)
        #expect(pb.didReadFileURLs == false)
        #expect(!pb.requestedDataTypes.contains(aicbType))
        #expect(!pb.requestedDataTypes.contains(.pdf))
        #expect(!pb.requestedDataTypes.contains(.tiff))
        #expect(!pb.requestedDataTypes.contains(.png))
    }

    @Test("Oversized proprietary Figma payload aborts partial bundle and falls back cleanly to plain text")
    @MainActor
    func oversizedProprietaryBundleFallsBackCleanly() {
        let pb = MockPasteboard()
        let figmaType = NSPasteboard.PasteboardType("com.figma.clipboard")
        let item = NSPasteboardItem()
        // Exceeds maxSingleTypeBytes (8 MB) so atomic proprietary check must abort multi-UTI bundle
        item.setData(Data(repeating: 0x5A, count: 9 * 1024 * 1024), forType: figmaType)
        item.setString("Figma Frame Fallback", forType: .string)

        pb.storedTypes = [figmaType, .string]
        pb.storedItems = [item]
        pb.storedStrings[.string] = "Figma Frame Fallback"

        let extracted = PasteboardContentExtractor.extract(
            from: pb,
            sourceBundleID: "com.figma.Desktop",
            sourceAppName: "Figma",
            captureMode: .full
        )

        #expect(extracted?.kind == .plainText)
        #expect(extracted?.plainTextPreview == "Figma Frame Fallback")
        #expect(extracted?.payloadUTI == NSPasteboard.PasteboardType.string.rawValue)
    }
}
