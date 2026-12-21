import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import AppCore
import CoreModels
import ContentIntelligence
import PasteDispatch
import StorageEngine
import PlatformServices

/// Lightweight main-actor cache preserving HTML source for transient external rich-text drags
/// so `CSV → MD` and `To .md File` work seamlessly without touching SQLite.

@MainActor
enum ExternalDragHTMLCache {
    private static var entries: [String: String] = [:]
    private static var order: [String] = []
    private static let maxEntries = 8

    static func store(_ html: String, forHash hash: String) {
        entries[hash] = html
        order.removeAll { $0 == hash }
        order.append(hash)
        while order.count > maxEntries {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }

    static func html(forHash hash: String) -> String? {
        entries[hash]
    }
}

/// SRP Module: Shake-to-Morph Radial Wheel Action Dispatch & External macOS Drag Classification.
/// All deterministic URL, Code, Color, Text, and File-size transforms live in `ContentIntelligence.RadialActionEngine`.
/// Every synchronous and asynchronous action completes through `executeRadialMorphActionAsync` so the Shake Wheel
/// drop barrier never fires `⌘V` with stale clipboard data.

/// Dedicated SRP orchestrator for Shake Wheel radial morph execution, external drag classification,
/// and live payload transformations (decoupled from AppCoordinator).
@MainActor
public final class RadialMorphOrchestrator {
    unowned let coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    var analyzer: any ContentAnalyzing { coordinator.analyzer }
    var blobStore: ContentAddressedBlobStore? { coordinator.blobStore }
    var ocrEngine: VisionOCREngine { coordinator.ocrEngine }
    var store: any ClipStoring { coordinator.store }
    var pasteQueue: PasteQueueController { coordinator.pasteQueue }
    var soundFeedbackEnabled: Bool { coordinator.soundFeedbackEnabled }
    var activeDraggedItems: [ClipItem] { coordinator.activeDraggedItems }
    var paletteCache: [String: [ColorValue]] {
        get { coordinator.paletteCache }
        set { coordinator.paletteCache = newValue }
    }
    var onSequenceStateChanged: (() -> Void)? { coordinator.onSequenceStateChanged }

    func showTransientFeedback(_ message: String, keepUndo: Bool = false) {
        coordinator.showTransientFeedback(message, keepUndo: keepUndo)
    }
    func reloadItems(resetToStart: Bool = false, animateScroll: Bool = true) async {
        await coordinator.reloadItems(resetToStart: resetToStart, animateScroll: animateScroll)
    }
    func togglePin(_ item: ClipItem) { coordinator.togglePin(item) }
    func enqueueClipsIntoSequence(_ clips: [ClipItem], insertBefore targetStepID: UUID? = nil, openDrawer: Bool = false) -> Int {
        coordinator.enqueueClipsIntoSequence(clips, insertBefore: targetStepID, openDrawer: openDrawer)
    }
    @discardableResult
    func copyProtectedAware(_ item: ClipItem, asPlainText: Bool, applyDefaultPlainText: Bool = false, triggerAutoPaste: Bool = false) -> Bool {
        coordinator.copyProtectedAware(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText, triggerAutoPaste: triggerAutoPaste)
    }
    func handleSmartSelect(_ item: ClipItem, asPlainText: Bool = false, applyDefaultPlainText: Bool = true) -> Bool {
        coordinator.handleSmartSelect(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
    }
    func selectAndCopy(_ item: ClipItem, asPlainText: Bool = false, applyDefaultPlainText: Bool = false) {
        coordinator.selectAndCopy(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
    }
    func copyCustomText(_ text: String, label: String = "Copied") {
        coordinator.copyCustomText(text, label: label)
    }
    func dragFileURL(for item: ClipItem) -> URL? {
        coordinator.dragFileURL(for: item)
    }
    func previewWithQuickLook(_ item: ClipItem) { coordinator.previewWithQuickLook(item) }
    func shareClip(_ item: ClipItem) { coordinator.shareClip(item) }
    func toggleSpeakClip(_ item: ClipItem) { coordinator.toggleSpeakClip(item) }
    func triggerGentlemanShimmer(for clipID: UUID) { coordinator.triggerGentlemanShimmer(for: clipID) }
    func openURLIfValid(_ item: ClipItem) { coordinator.openURLIfValid(item) }

    static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "avif", "webp", "tiff", "tif", "gif", "bmp"
    ]

    /// Async-barrier entry point guaranteeing clipboard & `DynamicDragPayload` completion across all sync and async actions.
    public func executeRadialMorphActionAsync(
        _ action: RadialMorphAction,
        on item: ClipItem
    ) async -> RadialMorphExecutionResult {
        // 1. Deterministic URL / Code / Color transforms via modular RadialActionEngine
        if let outcome = RadialActionEngine.transformURL(action: action, rawText: item.plainTextPreview, title: item.title, analyzer: analyzer)
            ?? RadialActionEngine.transformCode(action: action, rawText: item.plainTextPreview, analyzer: analyzer)
            ?? RadialActionEngine.transformColor(action: action, rawText: item.plainTextPreview, analyzer: analyzer) {
            return applyRadialOutcome(outcome, sourceItem: item)
        }

        // Rich Text / HTML -> Markdown support for `.textCSVToMarkdown` (both stored clips & external drags)
        if action == .textCSVToMarkdown, item.kind == .richText {
            var htmlStr = ExternalDragHTMLCache.html(forHash: item.contentHash)
            if htmlStr == nil, let blobRef = item.blobReference, let blobStore {
                let blobData = try? await blobStore.load(reference: blobRef)
                htmlStr = blobData.flatMap { String(data: $0, encoding: .utf8) }
            }
            if let outcome = RadialActionEngine.transformText(
                action: action,
                rawText: item.plainTextPreview,
                htmlSource: htmlStr,
                analyzer: analyzer
            ) {
                return applyRadialOutcome(outcome, sourceItem: item)
            }
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Not a convertible table")
        }

        if let outcome = RadialActionEngine.transformText(action: action, rawText: item.plainTextPreview, analyzer: analyzer) {
            return applyRadialOutcome(outcome, sourceItem: item)
        }

        // 2. Side-effecting Image, File, Export, Spell-Check & Universal actions
        switch action {
        // MARK: - Image Actions (all awaited cleanly)
        case .imageResize50:
            return await transformAndCopyImageAsync(item, scaleFactor: 0.5, format: .png, quality: 0.90, crop: .original, label: "Resized 50%")
        case .imageResize25:
            return await transformAndCopyImageAsync(item, scaleFactor: 0.25, format: .png, quality: 0.90, crop: .original, label: "Resized 25%")
        case .imageCompressJPEG:
            return await transformAndCopyImageAsync(item, scaleFactor: 1.0, format: .jpeg, quality: 0.70, crop: .original, label: "Compressed JPEG 70%")
        case .imageConvertPNG:
            return await transformAndCopyImageAsync(item, scaleFactor: 1.0, format: .png, quality: 1.0, crop: .original, label: "Converted to PNG")
        case .imageConvertAVIF:
            return await transformAndCopyImageAsync(item, scaleFactor: 1.0, format: .avif, quality: 0.78, crop: .original, label: "Converted to AVIF")
        case .imageConvertHEIC:
            return await transformAndCopyImageAsync(item, scaleFactor: 1.0, format: .heic, quality: 0.82, crop: .original, label: "Converted to HEIC")
        case .imageConvertTIFF:
            return await transformAndCopyImageAsync(item, scaleFactor: 1.0, format: .tiff, quality: 1.0, crop: .original, label: "Converted to TIFF")
        case .imageExportPDF:
            return await exportImageToPDFDropFileAsync(item)
        case .imageSquareCrop:
            return await transformAndCopyImageAsync(item, scaleFactor: 1.0, format: .png, quality: 0.92, crop: .square, label: "Cropped 1:1 Square")
        case .imageCopyOCR:
            return await executeImageOCRAsync(for: item)
        case .imageRemoveBackground:
            return await removeBackgroundAndCopyAsync(item)
        case .imageScanQR:
            return await scanQRAndCopyAsync(item)
        case .imageExtractPalette:
            return await executeImagePaletteExtractionAsync(for: item)
        case .imageCopyBase64:
            return await executeImageBase64CopyAsync(for: item)
        case .imageSaveAs:
            executeImageSaveAs(for: item)
            return RadialMorphExecutionResult(succeeded: true, producesClipboardPayload: false, previewSnippet: "Saved Image")

        // MARK: - URL Open, Text Side-Effects & Text-to-File Export
        case .urlOpenBrowser:
            openURLIfValid(item)
            return RadialMorphExecutionResult(succeeded: true, producesClipboardPayload: false, previewSnippet: "Opened in Browser")
        case .textPlain:
            let plain = item.plainTextPreview
            if item.contentHash.hasPrefix("external-drag-") {
                copyCustomText(plain, label: "Copied Plain Text")
            } else {
                selectAndCopy(item, asPlainText: true)
            }
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                previewSnippet: Self.compactSnippet(plain, fallback: action.detailTitle),
                chainedItem: item,
                payloadOverride: .text(plain)
            )
        case .textFixSpelling:
            return await fixSpellingAndCopyAsync(item)
        case .textSaveAsMarkdown:
            return await exportTextToDropFileAsync(item, fileExtension: "md")
        case .textSaveAsTxt:
            return await exportTextToDropFileAsync(item, fileExtension: "txt")

        // MARK: - File Actions (Full Multi-File, Content-Aware & Folder Support)
        case .fileCopyPath:
            let urls = resolvedFileURLs(for: item)
            let output = urls.isEmpty ? item.plainTextPreview : urls.map(\.path).joined(separator: "\n")
            copyCustomText(output, label: urls.count > 1 ? "Copied \(urls.count) File Paths" : "Copied File Path")
            return Self.makeTextResult(output, sourceItem: item, fallbackTitle: action.detailTitle)
        case .fileCopyQuotedPath:
            let urls = resolvedFileURLs(for: item)
            let output = urls.isEmpty
                ? RadialActionEngine.shellEscapedPath(item.plainTextPreview)
                : urls.map { RadialActionEngine.shellEscapedPath($0.path) }.joined(separator: " ")
            copyCustomText(output, label: urls.count > 1 ? "Copied \(urls.count) Shell Paths" : "Copied Shell-Escaped Path")
            return Self.makeTextResult(output, sourceItem: item, fallbackTitle: action.detailTitle)
        case .fileCopyName:
            let urls = resolvedFileURLs(for: item)
            let output = urls.isEmpty ? item.plainTextPreview : urls.map(\.lastPathComponent).joined(separator: "\n")
            copyCustomText(output, label: urls.count > 1 ? "Copied \(urls.count) Filenames" : "Copied Filename")
            return Self.makeTextResult(output, sourceItem: item, fallbackTitle: action.detailTitle)
        case .fileCopyParentFolder:
            let urls = resolvedFileURLs(for: item)
            var seenFolders = Set<String>()
            let folders = urls.compactMap { url -> String? in
                let path = url.deletingLastPathComponent().path
                return (!path.isEmpty && seenFolders.insert(path).inserted) ? path : nil
            }
            if !folders.isEmpty {
                let output = folders.joined(separator: "\n")
                copyCustomText(output, label: folders.count > 1 ? "Copied \(folders.count) Parent Folders" : "Copied Parent Folder Path")
                return Self.makeTextResult(output, sourceItem: item, fallbackTitle: action.detailTitle)
            } else {
                showTransientFeedback("Parent folder unavailable")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Parent folder unavailable")
            }
        case .fileCopyFileURL:
            let urls = resolvedFileURLs(for: item)
            let output = urls.isEmpty ? item.plainTextPreview : urls.map(\.absoluteString).joined(separator: "\n")
            copyCustomText(output, label: urls.count > 1 ? "Copied \(urls.count) file:// URIs" : "Copied file:// URI")
            return Self.makeTextResult(output, sourceItem: item, fallbackTitle: action.detailTitle)
        case .fileCopyFileSize:
            let urls = resolvedFileURLs(for: item)
            guard !urls.isEmpty else {
                showTransientFeedback("File metadata unavailable")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File metadata unavailable")
            }
            let summary: (text: String, sizeStr: String, cappedSuffix: String) = await Task.detached(priority: .userInitiated) {
                let result = RadialActionEngine.computeTotalSizeBytes(for: urls)
                let sizeStr = ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file)
                let cappedSuffix = result.capped ? "+" : ""
                let text: String
                if urls.count == 1, let first = urls.first {
                    let typeLabel = result.hasDirectory
                        ? "Folder"
                        : (first.pathExtension.isEmpty ? "File" : first.pathExtension.uppercased())
                    text = "\(first.lastPathComponent) · \(sizeStr)\(cappedSuffix) · \(typeLabel)"
                } else {
                    text = "\(urls.count) items · \(sizeStr)\(cappedSuffix)"
                }
                return (text, sizeStr, cappedSuffix)
            }.value
            copyCustomText(summary.text, label: "Copied File Info (\(summary.sizeStr)\(summary.cappedSuffix))")
            return Self.makeTextResult(summary.text, sourceItem: item, fallbackTitle: action.detailTitle)
        case .fileCopySHA256:
            return await copyFileSHA256Async(for: item)
        case .fileCopyFolderTree:
            return await copyFolderTreeAsync(for: item)
        case .fileExtractText:
            return await extractTextFromFilesAsync(for: item)
        case .fileOCRPDF:
            return await ocrPDFAsync(for: item)
        case .filePDFExtractDOI:
            return await extractDOIFromPDFAsync(for: item)
        case .fileCompressPDF:
            return await compressPDFAsync(for: item)
        case .filePDFToPNG:
            return await exportPDFToPNGAsync(for: item)
        case .fileConvertToMarkdown:
            return await convertFileToMarkdownDropFileAsync(for: item)
        case .fileConvertToDOCX:
            return await convertDocumentWithTextutilAsync(for: item, targetFormat: "docx", fileExtension: "docx")
        case .fileConvertToHTML:
            return await convertDocumentWithTextutilAsync(for: item, targetFormat: "html", fileExtension: "html")
        case .fileConvertToJSON:
            return await convertTabularToJSONAsync(for: item)
        case .fileConvertXLSXToCSV:
            return await convertXLSXToCSVAsync(for: item)
        case .fileCompressZIP:
            return await compressFilesToZIPAsync(for: item)
        case .fileUnzipArchive:
            return await unzipArchiveAsync(for: item)
        case .fileCombineToPDF:
            return await combineFilesToPDFAsync(for: item)
        case .fileVideoExtractAudio:
            return await extractAudioFromVideoAsync(for: item)
        case .fileVideoThumbnail:
            return await extractVideoThumbnailAsync(for: item)
        case .fileVideoCompress:
            return await compressVideo720pAsync(for: item)
        case .fileVideoMute:
            return await muteVideoAsync(for: item)
        case .fileAudioConvertM4A:
            return await convertAudioAsync(for: item, format: .m4a)
        case .fileAudioConvertWAV:
            return await convertAudioAsync(for: item, format: .wav)
        case .fileAudioInfo:
            return await copyAudioInfoAsync(for: item)
        case .fileRevealFinder:
            let existing = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(existing)
                showTransientFeedback(existing.count > 1 ? "Revealed \(existing.count) Files in Finder" : "Revealed in Finder")
            } else {
                showTransientFeedback("File no longer exists on disk")
            }
            return RadialMorphExecutionResult(succeeded: !existing.isEmpty, producesClipboardPayload: false, previewSnippet: action.detailTitle)
        case .fileOpenDefaultApp:
            let existing = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !existing.isEmpty else {
                showTransientFeedback("File no longer exists on disk")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
            }
            let batch = Array(existing.prefix(12))
            for url in batch {
                NSWorkspace.shared.open(url)
            }
            showTransientFeedback(batch.count > 1 ? "Opened \(batch.count) Files" : "Opened \(batch[0].lastPathComponent)")
            return RadialMorphExecutionResult(succeeded: true, producesClipboardPayload: false, previewSnippet: action.detailTitle)

        // MARK: - Universal Actions
        case .universalMakeQR:
            return await copyQRCodePNGAsync(for: item.plainTextPreview)
        case .universalPinToAir:
            guard coordinator.airClipConfig.isEnabled else {
                showTransientFeedback("Pin to Air is disabled in Settings")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Pin to Air Off")
            }
            if item.contentHash.hasPrefix("external-drag-") {
                coordinator.saveExternalDraggedClipAndPinToAir(item, at: NSEvent.mouseLocation)
            } else {
                coordinator.pinToAir(item, at: NSEvent.mouseLocation)
            }
            return RadialMorphExecutionResult(succeeded: true, producesClipboardPayload: false, previewSnippet: "Pinned to Air")
        case .universalPin:
            if item.contentHash.hasPrefix("external-drag-") {
                let imgURL = item.kind == .image ? resolveImageURL(for: item) : nil
                let targetBlobStore = blobStore
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    var storedRef: String? = item.blobReference
                    var storedUTI: String? = item.payloadUTI
                    var storedBytes = item.payloadByteSize
                    if let imgURL, let targetBlobStore, let rawData = try? Data(contentsOf: imgURL) {
                        do {
                            let ref = try await targetBlobStore.store(rawData)
                            storedRef = ref
                            storedBytes = rawData.count
                            storedUTI = imgURL.pathExtension.lowercased() == "tiff" ? "public.tiff" : "public.png"
                        } catch {
                            await LocalDiagnosticLogger.shared.log("Storage", "Failed to store pinned external image blob: \(error.localizedDescription)")
                        }
                    }
                    let pinned = ClipItem(
                        id: item.id,
                        contentHash: item.contentHash,
                        kind: item.kind,
                        title: item.title,
                        plainTextPreview: item.plainTextPreview,
                        sourceBundleID: item.sourceBundleID,
                        sourceAppName: item.sourceAppName,
                        isPinned: true,
                        blobReference: storedRef,
                        payloadUTI: storedUTI,
                        payloadByteSize: storedBytes,
                        fileURLStrings: storedRef != nil ? [] : item.fileURLStrings
                    )
                    let ok = await self.coordinator.performStorageMutation("save pinned external clip") {
                        try await self.store.save(pinned)
                    }
                    await self.reloadItems()
                    if ok {
                        self.showTransientFeedback("Saved & Pinned to PasteArc")
                    }
                }
            } else {
                togglePin(item)
                showTransientFeedback(item.isPinned ? "Unpinned Clip" : "Pinned Permanently")
            }
            return RadialMorphExecutionResult(succeeded: true, producesClipboardPayload: false, previewSnippet: "Pinned")
        case .universalQueue:
            guard coordinator.pasteSequenceEnabled else {
                showTransientFeedback("Paste Sequence is disabled in Settings")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Sequence Off")
            }
            // Persist transient external image drags into blobStore so they never expire after 30 minutes in Queue.
            var queuedItem = item
            if item.contentHash.hasPrefix("external-drag-"),
               item.kind == .image,
               let imgURL = resolveImageURL(for: item),
               let targetBlobStore = blobStore,
               let rawData = try? Data(contentsOf: imgURL) {
                do {
                    let ref = try await targetBlobStore.store(rawData)
                    queuedItem = ClipItem(
                        id: item.id,
                        contentHash: item.contentHash,
                        kind: item.kind,
                        title: item.title,
                        plainTextPreview: item.plainTextPreview,
                        sourceBundleID: item.sourceBundleID,
                        sourceAppName: item.sourceAppName,
                        blobReference: ref,
                        payloadUTI: imgURL.pathExtension.lowercased() == "tiff" ? "public.tiff" : "public.png",
                        payloadByteSize: rawData.count,
                        fileURLStrings: []
                    )
                } catch {
                    await LocalDiagnosticLogger.shared.log("Storage", "Failed to store queued external image blob: \(error.localizedDescription)")
                }
            }
            pasteQueue.enqueue(queuedItem)
            showTransientFeedback("Added to Paste Sequence")
            return RadialMorphExecutionResult(succeeded: true, producesClipboardPayload: false, previewSnippet: "Queued")

        // MARK: - Citations Actions (100% Offline Engine + Browser Handoff)
        case .citationAPA, .citationVancouver, .citationAMA, .citationIEEE,
             .citationHarvard, .citationChicago, .citationInText, .citationPandocKey,
             .citationToRIS, .citationToBibTeX, .citationToEndNoteXML, .citationToCSLJSON,
             .citationToENW, .citationReadingNoteMD, .citationToCSV, .citationMarkdownTable,
             .citationCopyDOIs, .citationExtractAbstracts, .citationAuditStats,
             .citationOpenArticle, .citationOpenPDF, .citationSearchScholar,
             .citationMergeRIS, .citationMergeBibTeX, .citationMergeCSV, .citationPRISMAReport:
            return await executeCitationActionAsync(action, on: item)

        default:
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Action unsupported")
        }
    }

    func applyRadialOutcome(
        _ outcome: RadialTransformOutcome,
        sourceItem: ClipItem
    ) -> RadialMorphExecutionResult {
        if let text = outcome.text, !outcome.isError {
            copyCustomText(text, label: outcome.feedbackLabel)
            let delta = RadialMorphDeltaFormatter.formatCharDelta(before: sourceItem.plainTextPreview.count, after: text.count)
            let chained = ClipItem(
                contentHash: "chain-\(UUID().uuidString)",
                kind: sourceItem.kind,
                title: sourceItem.title,
                plainTextPreview: text,
                sourceBundleID: sourceItem.sourceBundleID,
                sourceAppName: sourceItem.sourceAppName,
                payloadByteSize: text.utf8.count
            )
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: delta,
                previewSnippet: Self.compactSnippet(text, fallback: outcome.feedbackLabel),
                chainedItem: chained,
                payloadOverride: .text(text)
            )
        } else if !outcome.isError {
            showTransientFeedback(outcome.feedbackLabel)
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: false,
                previewSnippet: outcome.feedbackLabel
            )
        } else {
            showTransientFeedback(outcome.feedbackLabel)
            return RadialMorphExecutionResult(
                succeeded: false,
                producesClipboardPayload: false,
                previewSnippet: outcome.feedbackLabel
            )
        }
    }

    static func makeTextResult(_ text: String, sourceItem: ClipItem, fallbackTitle: String) -> RadialMorphExecutionResult {
        let chained = ClipItem(
            contentHash: "chain-\(UUID().uuidString)",
            kind: .plainText,
            title: sourceItem.title,
            plainTextPreview: text,
            sourceBundleID: sourceItem.sourceBundleID,
            sourceAppName: sourceItem.sourceAppName,
            payloadByteSize: text.utf8.count
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            previewSnippet: compactSnippet(text, fallback: fallbackTitle),
            chainedItem: chained,
            payloadOverride: .text(text)
        )
    }

    static func compactSnippet(_ text: String, fallback: String) -> String {
        let clean = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? fallback : String(clean.prefix(42))
    }

    /// Builds a classified transient ClipItem from any external macOS drag pasteboard (`NSPasteboard(name: .drag)`).
    /// Supports Finder files, Finder image files, browser/Preview raw dragged images, rich text (preserving HTML),
    /// URLs, colors, code, and plain text.
    public func makeExternalDraggedClip(from dragPasteboard: NSPasteboard) -> ClipItem? {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = frontApp?.localizedName
        let bundleID = frontApp?.bundleIdentifier

        // 1. File & Folder URLs dragged from Finder / desktop / apps
        // Convert macOS Finder `file:///.file/id=...` File Reference URLs into canonical POSIX `file://` URLs
        // and fall back to `NSFilenamesPboardType` so folders and files always classify accurately.
        let draggedFileURLs: [URL] = {
            if let rawURLs = dragPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !rawURLs.isEmpty {
                return rawURLs.map { ($0 as NSURL).filePathURL ?? $0.standardizedFileURL }
            }
            if let paths = dragPasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String],
               !paths.isEmpty {
                return paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
            }
            return []
        }()

        if !draggedFileURLs.isEmpty {
            let urls = draggedFileURLs
            let preview = urls.map(\.lastPathComponent).joined(separator: ", ")
            if urls.count == 1,
               let single = urls.first,
               Self.supportedImageExtensions.contains(single.pathExtension.lowercased()),
               FileManager.default.fileExists(atPath: single.path) {
                let byteSize = (try? single.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? preview.utf8.count
                return ClipItem(
                    contentHash: "external-drag-\(UUID().uuidString)",
                    kind: .image,
                    title: single.lastPathComponent,
                    plainTextPreview: single.lastPathComponent,
                    sourceBundleID: bundleID,
                    sourceAppName: appName,
                    payloadByteSize: byteSize,
                    fileURLStrings: [single.absoluteString]
                )
            }
            return ClipItem(
                contentHash: "external-drag-\(UUID().uuidString)",
                kind: .file,
                title: urls.first?.lastPathComponent,
                plainTextPreview: preview,
                sourceBundleID: bundleID,
                sourceAppName: appName,
                payloadByteSize: preview.utf8.count,
                fileURLStrings: urls.map(\.absoluteString)
            )
        }

        // 2. Raw image / vector data dragged from Safari, Chrome, Preview, Photos, Figma, or Illustrator
        let candidateImageTypes: [(NSPasteboard.PasteboardType, String)] = [
            (.png, "png"),
            (NSPasteboard.PasteboardType("public.jpeg"), "jpg"),
            (NSPasteboard.PasteboardType("public.heic"), "heic"),
            (NSPasteboard.PasteboardType("public.avif"), "avif"),
            (NSPasteboard.PasteboardType("org.webmproject.webp"), "webp"),
            (NSPasteboard.PasteboardType("com.compuserve.gif"), "gif"),
            (.tiff, "tiff")
        ]
        for (pbType, ext) in candidateImageTypes {
            if let rawImageData = dragPasteboard.data(forType: pbType), !rawImageData.isEmpty {
                Self.pruneStaleTempFiles()
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("PasteArc-Drag-\(UUID().uuidString.prefix(8)).\(ext)")
                if (try? rawImageData.write(to: tempURL, options: [.atomic])) != nil {
                    return ClipItem(
                        contentHash: "external-drag-\(UUID().uuidString)",
                        kind: .image,
                        title: appName.map { "Image from \($0)" } ?? "Dragged Image",
                        plainTextPreview: "Dragged Image",
                        sourceBundleID: bundleID,
                        sourceAppName: appName,
                        payloadByteSize: rawImageData.count,
                        fileURLStrings: [tempURL.absoluteString]
                    )
                }
            }
        }

        // 2B. Raw vector SVG data dragged from Figma, Illustrator, Sketch, or browsers
        if let svgData = dragPasteboard.data(forType: NSPasteboard.PasteboardType("public.svg-image")), !svgData.isEmpty {
            Self.pruneStaleTempFiles()
            let tempURL = Self.makeCleanTempImageURL(stem: appName.map { "Vector-\($0)" } ?? "Vector", ext: "svg")
            if (try? svgData.write(to: tempURL, options: [.atomic])) != nil {
                return ClipItem(
                    contentHash: "external-drag-\(UUID().uuidString)",
                    kind: .file,
                    title: tempURL.lastPathComponent,
                    plainTextPreview: tempURL.lastPathComponent,
                    sourceBundleID: bundleID,
                    sourceAppName: appName,
                    payloadByteSize: svgData.count,
                    fileURLStrings: [tempURL.absoluteString]
                )
            }
        }

        // 3. Explicit Web URL dragged from Safari, Chrome, Arc, Notion, Slack, or Obsidian
        // Check `.URL` before `.string` so link drags carrying the page title in `.string` and
        // the real `https://...` address in `.URL` classify accurately as `.url` with preserved title.
        let rawStringText = dragPasteboard.string(forType: .string)
            ?? dragPasteboard.string(forType: NSPasteboard.PasteboardType("public.utf8-plain-text"))
        let explicitURLString: String? = {
            if let urlStr = dragPasteboard.string(forType: .URL)?.trimmingCharacters(in: .whitespacesAndNewlines),
               (urlStr.hasPrefix("http://") || urlStr.hasPrefix("https://")) {
                return urlStr
            }
            if let nsURL = NSURL(from: dragPasteboard) as URL?,
               let scheme = nsURL.scheme?.lowercased(),
               (scheme == "http" || scheme == "https") {
                return nsURL.absoluteString
            }
            return nil
        }()
        if let explicitURLString {
            let urlName = dragPasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let stringCandidate = rawStringText?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle: String? = {
                if let urlName, !urlName.isEmpty, urlName != explicitURLString { return urlName }
                if let stringCandidate, !stringCandidate.isEmpty, stringCandidate != explicitURLString,
                   !stringCandidate.hasPrefix("http://"), !stringCandidate.hasPrefix("https://") {
                    return stringCandidate
                }
                return nil
            }()
            return ClipItem(
                contentHash: "external-drag-\(UUID().uuidString)",
                kind: .url,
                title: resolvedTitle,
                plainTextPreview: explicitURLString,
                sourceBundleID: bundleID,
                sourceAppName: appName,
                payloadByteSize: explicitURLString.utf8.count
            )
        }

        // 4. Text / Rich Text / URL / Color / Code
        let rawText = rawStringText ?? dragPasteboard.string(forType: .URL)
        guard let text = rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }

        let htmlData = dragPasteboard.data(forType: .html)
        let hasRichFormatting = dragPasteboard.data(forType: .rtf) != nil || htmlData != nil

        let kind: ClipContentKind
        if analyzer.detectColor(in: text) != nil {
            kind = .color
        } else if text.hasPrefix("http://") || text.hasPrefix("https://") {
            kind = .url
        } else if analyzer.inspect(text).detectedLanguage != .unknown {
            kind = .code
        } else if hasRichFormatting {
            kind = .richText
        } else {
            kind = .plainText
        }

        let hash = "external-drag-\(UUID().uuidString)"
        if let htmlData, let htmlStr = String(data: htmlData, encoding: .utf8), !htmlStr.isEmpty {
            ExternalDragHTMLCache.store(htmlStr, forHash: hash)
        }

        return ClipItem(
            contentHash: hash,
            kind: kind,
            plainTextPreview: rawText ?? text,
            sourceBundleID: bundleID,
            sourceAppName: appName,
            payloadByteSize: (rawText ?? text).utf8.count
        )
    }


    // MARK: - Public Utility Entry Points (also called from Context Menus & Inspector)

    public func fixSpellingAndCopy(_ item: ClipItem) {
        Task { @MainActor [weak self] in
            _ = await self?.fixSpellingAndCopyAsync(item)
        }
    }

    public func copyQRCodePNG(for text: String, onCompleted: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        Task { @MainActor [weak self] in
            guard let self else {
                onCompleted?(false)
                return
            }
            let result = await self.copyQRCodePNGAsync(for: text)
            onCompleted?(result.succeeded)
        }
    }

    public func removeBackgroundAndCopy(
        _ item: ClipItem,
        onMorphResult: (@MainActor @Sendable (_ deltaSummary: String?, _ chainedItem: ClipItem?) -> Void)? = nil
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.removeBackgroundAndCopyAsync(item)
            if result.deltaSummary != nil || result.chainedItem != nil {
                onMorphResult?(result.deltaSummary, result.chainedItem)
            }
        }
    }

    public func scanQRAndCopy(_ item: ClipItem) {
        Task { @MainActor [weak self] in
            _ = await self?.scanQRAndCopyAsync(item)
        }
    }

}
