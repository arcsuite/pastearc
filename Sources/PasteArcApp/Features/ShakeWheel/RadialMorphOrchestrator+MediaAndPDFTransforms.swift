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

extension RadialMorphOrchestrator {
    // MARK: - Extended Offline File, PDF, Media & Tabular Transforms

    func makeFileURLResult(
        url: URL,
        byteSize: Int,
        deltaSummary: String,
        feedback: String,
        sourceItem: ClipItem
    ) -> RadialMorphExecutionResult {
        PasteboardCoordinator.shared.writeFileURLs([url])
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
        showTransientFeedback(feedback)
        let chained = ClipItem(
            contentHash: "chain-\(UUID().uuidString)",
            kind: .file,
            title: url.lastPathComponent,
            plainTextPreview: url.lastPathComponent,
            sourceBundleID: sourceItem.sourceBundleID,
            sourceAppName: sourceItem.sourceAppName,
            payloadByteSize: byteSize,
            fileURLStrings: [url.absoluteString]
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: deltaSummary,
            previewSnippet: url.lastPathComponent,
            chainedItem: chained,
            payloadOverride: .fileURLs([url])
        )
    }

    func copyFileSHA256Async(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            showTransientFeedback("File no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }
        let hashes: [String] = await Task.detached(priority: .userInitiated) {
            var lines: [String] = []
            for url in urls.prefix(8) {
                if let hex = RadialFileTransformEngine.computeSHA256(for: url) {
                    lines.append(urls.count > 1 ? "\(hex)  \(url.lastPathComponent)" : hex)
                }
            }
            return lines
        }.value
        guard !hashes.isEmpty else {
            showTransientFeedback("SHA-256 requires a regular file")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Not a file")
        }
        let output = hashes.joined(separator: "\n")
        copyCustomText(output, label: hashes.count > 1 ? "Copied \(hashes.count) SHA-256 Checksums" : "Copied SHA-256 Checksum")
        return Self.makeTextResult(output, sourceItem: item, fallbackTitle: "SHA-256")
    }

    func copyFolderTreeAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("Folder no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Folder unavailable")
        }
        let tree: String? = await Task.detached(priority: .userInitiated) {
            RadialFileTransformEngine.buildFolderTree(for: first)
        }.value
        guard let tree else {
            showTransientFeedback("Folder Tree requires a directory")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Not a folder")
        }
        let lineCount = tree.components(separatedBy: .newlines).count
        copyCustomText(tree, label: "Copied Folder Tree (\(lineCount) lines)")
        return Self.makeTextResult(tree, sourceItem: item, fallbackTitle: "Folder Tree")
    }

    func ocrPDFAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first, first.pathExtension.lowercased() == "pdf" else {
            showTransientFeedback("OCR PDF requires a PDF file")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Not a PDF")
        }
        showTransientFeedback("Running Vision OCR on PDF…")
        let ocrResult = await Task.detached(priority: .userInitiated) {
            RadialFileTransformEngine.ocrPDF(from: first)
        }.value
        guard let ocrResult else {
            showTransientFeedback("No readable text recognized in PDF")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No text found")
        }
        copyCustomText(ocrResult.text, label: "OCR'd \(ocrResult.pageCount)p PDF (\(ocrResult.text.count) chars)")
        return Self.makeTextResult(ocrResult.text, sourceItem: item, fallbackTitle: "PDF OCR Text")
    }

    func compressPDFAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first, first.pathExtension.lowercased() == "pdf" else {
            showTransientFeedback("Compress PDF requires a PDF file")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Not a PDF")
        }
        showTransientFeedback("Compressing PDF…")
        Self.pruneStaleTempFiles()
        let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Document")
        let result = await Task.detached(priority: .userInitiated) { () -> (pdfURL: URL, originalBytes: Int, newBytes: Int)? in
            let outDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)) != nil else { return nil }
            return RadialFileTransformEngine.compressPDF(from: first, outputDir: outDir, stem: stem)
        }.value
        guard let result else {
            showTransientFeedback("Could not compress PDF")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Compress PDF failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(result.newBytes), countStyle: .file)
        let delta = RadialMorphDeltaFormatter.formatByteDelta(before: result.originalBytes, after: result.newBytes)
        return makeFileURLResult(
            url: result.pdfURL,
            byteSize: result.newBytes,
            deltaSummary: delta,
            feedback: "Compressed \(result.pdfURL.lastPathComponent) (\(sizeStr))",
            sourceItem: item
        )
    }

    func exportPDFToPNGAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first, first.pathExtension.lowercased() == "pdf" else {
            showTransientFeedback("PDF → PNG requires a PDF file")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Not a PDF")
        }
        showTransientFeedback("Rendering PDF Pages to PNG…")
        Self.pruneStaleTempFiles()
        let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Page")
        let result = await Task.detached(priority: .userInitiated) { () -> (outputURL: URL, pageCount: Int, totalBytes: Int)? in
            let outDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)) != nil else { return nil }
            return RadialFileTransformEngine.renderPDFToPNG(from: first, outputDir: outDir, stem: stem)
        }.value
        guard let result else {
            showTransientFeedback("Could not render PDF pages")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "PDF → PNG failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(result.totalBytes), countStyle: .file)
        let badge = result.pageCount == 1 ? "PNG · \(sizeStr)" : "\(result.pageCount) PNGs · \(sizeStr)"
        return makeFileURLResult(
            url: result.outputURL,
            byteSize: result.totalBytes,
            deltaSummary: badge,
            feedback: "Exported \(result.pageCount)p → \(result.outputURL.lastPathComponent)",
            sourceItem: item
        )
    }

    func convertTabularToJSONAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("File no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }
        Self.pruneStaleTempFiles()
        let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Data")
        let result = await Task.detached(priority: .userInitiated) { () -> (jsonURL: URL, rowCount: Int, byteSize: Int)? in
            let outDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)) != nil else { return nil }
            return RadialFileTransformEngine.convertTabularToJSON(from: first, outputDir: outDir, stem: stem)
        }.value
        guard let result else {
            showTransientFeedback("Cannot convert this file to JSON")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "JSON conversion failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(result.byteSize), countStyle: .file)
        return makeFileURLResult(
            url: result.jsonURL,
            byteSize: result.byteSize,
            deltaSummary: "JSON · \(result.rowCount) rows",
            feedback: "Converted \(result.rowCount) rows → \(result.jsonURL.lastPathComponent) (\(sizeStr))",
            sourceItem: item
        )
    }

    func convertXLSXToCSVAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first, first.pathExtension.lowercased() == "xlsx" else {
            showTransientFeedback("XLSX → CSV requires an .xlsx spreadsheet")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Not an .xlsx file")
        }
        Self.pruneStaleTempFiles()
        let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Sheet")
        let result = await Task.detached(priority: .userInitiated) { () -> (csvURL: URL, rowCount: Int, byteSize: Int)? in
            let outDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)) != nil else { return nil }
            return RadialFileTransformEngine.convertXLSXToCSV(from: first, outputDir: outDir, stem: stem)
        }.value
        guard let result else {
            showTransientFeedback("Could not convert .xlsx to CSV")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "CSV conversion failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(result.byteSize), countStyle: .file)
        return makeFileURLResult(
            url: result.csvURL,
            byteSize: result.byteSize,
            deltaSummary: "CSV · \(result.rowCount) rows",
            feedback: "Converted → \(result.csvURL.lastPathComponent) (\(sizeStr))",
            sourceItem: item
        )
    }

    func compressVideo720pAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("Video file no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }
        showTransientFeedback("Compressing Video to 720p…")
        Self.pruneStaleTempFiles()
        let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Video")
        let result = await Task.detached(priority: .userInitiated) { () async -> (videoURL: URL, originalBytes: Int, newBytes: Int)? in
            let outDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)) != nil else { return nil }
            return await RadialFileTransformEngine.compressVideo720p(from: first, outputDir: outDir, stem: stem)
        }.value
        guard let result else {
            showTransientFeedback("Could not compress video")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Video compress failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(result.newBytes), countStyle: .file)
        let delta = RadialMorphDeltaFormatter.formatByteDelta(before: result.originalBytes, after: result.newBytes)
        return makeFileURLResult(
            url: result.videoURL,
            byteSize: result.newBytes,
            deltaSummary: delta,
            feedback: "Compressed 720p → \(result.videoURL.lastPathComponent) (\(sizeStr))",
            sourceItem: item
        )
    }

    func muteVideoAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("Video file no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }
        showTransientFeedback("Stripping Audio Track…")
        Self.pruneStaleTempFiles()
        let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Video")
        let result = await Task.detached(priority: .userInitiated) { () async -> (videoURL: URL, byteSize: Int)? in
            let outDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)) != nil else { return nil }
            return await RadialFileTransformEngine.muteVideo(from: first, outputDir: outDir, stem: stem)
        }.value
        guard let result else {
            showTransientFeedback("Could not mute video")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Mute video failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(result.byteSize), countStyle: .file)
        return makeFileURLResult(
            url: result.videoURL,
            byteSize: result.byteSize,
            deltaSummary: "Muted · \(sizeStr)",
            feedback: "Muted → \(result.videoURL.lastPathComponent) (\(sizeStr))",
            sourceItem: item
        )
    }

    func convertAudioAsync(
        for item: ClipItem,
        format: RadialFileTransformEngine.AudioExportFormat
    ) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("Audio file no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }
        showTransientFeedback("Converting Audio to \(format.displayBadge)…")
        Self.pruneStaleTempFiles()
        let stem = Self.sanitizedFilenameStem(from: first.deletingPathExtension().lastPathComponent, fallback: "Audio")
        let result = await Task.detached(priority: .userInitiated) { () -> (audioURL: URL, byteSize: Int)? in
            let outDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)) != nil else { return nil }
            return RadialFileTransformEngine.convertAudio(from: first, outputDir: outDir, stem: stem, format: format)
        }.value
        guard let result else {
            showTransientFeedback("Could not convert audio to \(format.displayBadge)")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Audio convert failed")
        }
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(result.byteSize), countStyle: .file)
        return makeFileURLResult(
            url: result.audioURL,
            byteSize: result.byteSize,
            deltaSummary: "\(format.displayBadge) · \(sizeStr)",
            feedback: "Converted → \(result.audioURL.lastPathComponent) (\(sizeStr))",
            sourceItem: item
        )
    }

    func copyAudioInfoAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first else {
            showTransientFeedback("Audio file no longer exists on disk")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "File unavailable")
        }
        let info = await Task.detached(priority: .userInitiated) {
            await RadialFileTransformEngine.inspectAudioInfo(for: first)
        }.value
        guard let info else {
            showTransientFeedback("Audio metadata unavailable")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Metadata unavailable")
        }
        copyCustomText(info, label: "Copied Audio Info")
        return Self.makeTextResult(info, sourceItem: item, fallbackTitle: "Audio Info")
    }

    nonisolated static func readReadableText(from url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        // Cap individual file reads at 15 MB to prevent UI/memory spikes on huge logs
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 15_000_000 {
            return nil
        }
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else { return nil }
            return doc.string
        }
        if ext == "xlsx" {
            return XLSXTableExtractor.extractPlainText(from: url)
        }
        let richDocExts: Set<String> = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm"]
        if richDocExts.contains(ext) {
            if let attr = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) {
                return attr.string
            }
        }
        // Only decode plain UTF-8 files that do not contain binary NUL bytes (prevents .xls/.numbers/binary garbage)
        guard let rawData = try? Data(contentsOf: url, options: .mappedIfSafe),
              !rawData.prefix(4096).contains(0),
              let utf8 = String(data: rawData, encoding: .utf8) else {
            return nil
        }
        return utf8
    }

    nonisolated static func sanitizedFilenameStem(from raw: String, fallback: String) -> String {
        let firstLine = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? fallback
        let strippedMarkdown = firstLine.trimmingCharacters(in: CharacterSet(charactersIn: "#*-`> "))
        let illegal = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = strippedMarkdown
            .components(separatedBy: illegal)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(cleaned.prefix(42)).trimmingCharacters(in: CharacterSet(charactersIn: ". -"))
        return prefix.isEmpty ? fallback : prefix
    }

}
