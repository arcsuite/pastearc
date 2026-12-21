import AppKit
import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision
import ContentIntelligence

/// SRP Background Engine for offline macOS-native file transformations triggered by the Shake Wheel
/// (PDF Compress / PNG / OCR, Video 720p Compress / Mute, Audio M4A / WAV / Info, Folder Tree,
/// Tabular CSV/TSV/XLSX → JSON & XLSX → CSV, and streaming SHA-256 checksum).
public enum RadialFileTransformEngine {

    public enum AudioExportFormat: Sendable {
        case m4a
        case wav

        public var fileExtension: String {
            switch self {
            case .m4a: "m4a"
            case .wav: "wav"
            }
        }

        public var displayBadge: String {
            switch self {
            case .m4a: "M4A"
            case .wav: "WAV"
            }
        }
    }

    // MARK: - Streaming SHA-256 Checksum

    public nonisolated static func computeSHA256(for url: URL) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 1_048_576 // 1 MB constant-memory streaming
        while autoreleasepool(invoking: {
            let chunk = (try? handle.read(upToCount: chunkSize)) ?? Data()
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Folder Structure Tree (Markdown / ASCII)

    public nonisolated static func buildFolderTree(for url: URL, maxDepth: Int = 4, maxEntries: Int = 400) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let fm = FileManager.default
        var lines: [String] = ["\(url.lastPathComponent)/"]
        var count = 0
        var truncated = false

        func walk(_ dirURL: URL, prefix: String, depth: Int) {
            guard depth < maxDepth else { return }
            guard let rawChildren = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            let children = rawChildren
                .filter { $0.lastPathComponent != ".DS_Store" && $0.lastPathComponent != "__MACOSX" }
                .sorted { lhs, rhs in
                    let lVals = try? lhs.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    let rVals = try? rhs.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    let lDir = (lVals?.isDirectory == true) && (lVals?.isSymbolicLink != true)
                    let rDir = (rVals?.isDirectory == true) && (rVals?.isSymbolicLink != true)
                    if lDir != rDir { return lDir }
                    return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
                }

            for (idx, child) in children.enumerated() {
                if count >= maxEntries {
                    truncated = true
                    return
                }
                count += 1
                let isLast = (idx == children.count - 1)
                let connector = isLast ? "└── " : "├── "
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isSymlink = vals?.isSymbolicLink == true
                let childIsDir = (vals?.isDirectory == true) && !isSymlink
                let suffix = isSymlink ? " →" : (childIsDir ? "/" : "")
                lines.append("\(prefix)\(connector)\(child.lastPathComponent)\(suffix)")
                if childIsDir {
                    let nextPrefix = prefix + (isLast ? "    " : "│   ")
                    walk(child, prefix: nextPrefix, depth: depth + 1)
                }
            }
        }

        walk(url, prefix: "", depth: 0)
        if truncated {
            lines.append("… (truncated at \(maxEntries) items)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Shared Rotation-Aware PDF Page Rasterizer

    private nonisolated static func orientedPageDisplaySize(for page: PDFPage) -> CGSize {
        let raw = page.bounds(for: .mediaBox)
        let rot = ((page.rotation % 360) + 360) % 360
        if rot == 90 || rot == 270 {
            return CGSize(width: max(raw.height, 1), height: max(raw.width, 1))
        }
        return CGSize(width: max(raw.width, 1), height: max(raw.height, 1))
    }

    private nonisolated static func renderPDFPage(
        _ page: PDFPage,
        scale: CGFloat,
        maxPixelDim: Int,
        opaqueRGB: Bool
    ) -> (image: CGImage, displaySize: CGSize)? {
        let displaySize = orientedPageDisplaySize(for: page)
        let maxSide = max(displaySize.width, displaySize.height, 1)
        let effectiveScale = min(scale, CGFloat(maxPixelDim) / maxSide)
        let pixelW = max(1, Int((displaySize.width * effectiveScale).rounded()))
        let pixelH = max(1, Int((displaySize.height * effectiveScale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = opaqueRGB
            ? CGImageAlphaInfo.noneSkipLast.rawValue
            : CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.scaleBy(x: CGFloat(pixelW) / displaySize.width, y: CGFloat(pixelH) / displaySize.height)
        ctx.concatenate(page.transform(for: .mediaBox))
        page.draw(with: .mediaBox, to: ctx)

        guard let cgImage = ctx.makeImage() else { return nil }
        return (cgImage, displaySize)
    }

    // MARK: - PDF Compress (Quartz JPEG-Stream Re-Encoding)

    public nonisolated static func compressPDF(
        from url: URL,
        outputDir: URL,
        stem: String
    ) -> (pdfURL: URL, originalBytes: Int, newBytes: Int)? {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else { return nil }
        let originalBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let outURL = outputDir.appendingPathComponent("\(stem)-Compressed.pdf")

        guard let firstPage = doc.page(at: 0) else { return nil }
        var mediaBox = CGRect(origin: .zero, size: orientedPageDisplaySize(for: firstPage))
        guard let pdfCtx = CGContext(outURL as CFURL, mediaBox: &mediaBox, nil) else { return nil }

        let scale: CGFloat = 144.0 / 72.0
        var renderedPages = 0

        for pageIndex in 0..<doc.pageCount {
            autoreleasepool {
                guard let page = doc.page(at: pageIndex),
                      let rendered = renderPDFPage(page, scale: scale, maxPixelDim: 3200, opaqueRGB: true) else { return }

                let jpegData = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil) else { return }
                let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.68]
                CGImageDestinationAddImage(dest, rendered.image, opts as CFDictionary)
                guard CGImageDestinationFinalize(dest),
                      let provider = CGDataProvider(data: jpegData as CFData),
                      let jpegImage = CGImage(
                        jpegDataProviderSource: provider,
                        decode: nil,
                        shouldInterpolate: true,
                        intent: .defaultIntent
                      ) else { return }

                var box = CGRect(origin: .zero, size: rendered.displaySize)
                let pageInfo: [CFString: Any] = [
                    kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)
                ]
                pdfCtx.beginPDFPage(pageInfo as CFDictionary)
                pdfCtx.draw(jpegImage, in: box)
                pdfCtx.endPDFPage()
                renderedPages += 1
            }
        }
        pdfCtx.closePDF()

        guard renderedPages > 0, FileManager.default.fileExists(atPath: outURL.path) else { return nil }
        let newBytes = (try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard newBytes > 0 else { return nil }
        return (outURL, originalBytes, newBytes)
    }

    // MARK: - PDF → PNG Pages

    public nonisolated static func renderPDFToPNG(
        from url: URL,
        outputDir: URL,
        stem: String,
        maxPages: Int = 30
    ) -> (outputURL: URL, pageCount: Int, totalBytes: Int)? {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else { return nil }
        let pagesToRender = min(doc.pageCount, maxPages)
        let fm = FileManager.default
        let scale: CGFloat = 2.0 // 144 DPI crisp Retina export

        let containerURL: URL
        if pagesToRender == 1 {
            containerURL = outputDir
        } else {
            containerURL = outputDir.appendingPathComponent("\(stem)-Pages", isDirectory: true)
            do {
                try fm.createDirectory(at: containerURL, withIntermediateDirectories: true)
            } catch {
                return nil
            }
        }

        var totalBytes = 0
        var writtenCount = 0
        var singleFileURL: URL?

        for i in 0..<pagesToRender {
            autoreleasepool {
                guard let page = doc.page(at: i),
                      let rendered = renderPDFPage(page, scale: scale, maxPixelDim: 4096, opaqueRGB: false) else { return }

                let fileName = pagesToRender == 1
                    ? "\(stem).png"
                    : String(format: "Page-%02d.png", i + 1)
                let fileURL = containerURL.appendingPathComponent(fileName)
                guard let dest = CGImageDestinationCreateWithURL(fileURL as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
                CGImageDestinationAddImage(dest, rendered.image, nil)
                if CGImageDestinationFinalize(dest) {
                    writtenCount += 1
                    totalBytes += (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    if pagesToRender == 1 {
                        singleFileURL = fileURL
                    }
                }
            }
        }

        guard writtenCount > 0 else { return nil }
        let target = singleFileURL ?? containerURL
        return (target, writtenCount, totalBytes)
    }

    // MARK: - OCR Scanned PDF (Apple Vision)

    public nonisolated static func ocrPDF(from url: URL, maxPages: Int = 20) -> (text: String, pageCount: Int)? {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else { return nil }
        let pagesToScan = min(doc.pageCount, maxPages)
        let scale: CGFloat = 2.0
        var pageTexts: [String] = []

        for i in 0..<pagesToScan {
            autoreleasepool {
                guard let page = doc.page(at: i),
                      let rendered = renderPDFPage(page, scale: scale, maxPixelDim: 3200, opaqueRGB: false) else { return }

                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                if #available(macOS 13.0, *) {
                    request.automaticallyDetectsLanguage = true
                }
                let handler = VNImageRequestHandler(cgImage: rendered.image, options: [:])
                if (try? handler.perform([request])) != nil,
                   let observations = request.results {
                    let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                    let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty {
                        pageTexts.append(pagesToScan > 1 ? "--- Page \(i + 1) ---\n\(joined)" : joined)
                    }
                }
            }
        }

        let combined = pageTexts.joined(separator: "\n\n")
        guard !combined.isEmpty else { return nil }
        return (combined, pagesToScan)
    }

    // MARK: - Video Compress (720p MP4)

    public nonisolated static func compressVideo720p(
        from url: URL,
        outputDir: URL,
        stem: String
    ) async -> (videoURL: URL, originalBytes: Int, newBytes: Int)? {
        let originalBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
            return nil
        }
        let outURL = outputDir.appendingPathComponent("\(stem)-720p.mp4")
        session.outputURL = outURL
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        await session.export()
        guard session.status == .completed, FileManager.default.fileExists(atPath: outURL.path) else {
            return nil
        }
        let newBytes = (try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return (outURL, originalBytes, newBytes)
    }

    // MARK: - Mute Video (Lossless Video-Only Passthrough)

    public nonisolated static func muteVideo(
        from url: URL,
        outputDir: URL,
        stem: String
    ) async -> (videoURL: URL, byteSize: Int)? {
        let asset = AVURLAsset(url: url)
        guard let videoTracks = try? await asset.loadTracks(withMediaType: .video),
              let sourceVideo = videoTracks.first,
              let duration = try? await asset.load(.duration),
              duration.isValid, duration.seconds > 0 else {
            return nil
        }

        let composition = AVMutableComposition()
        guard let destTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { return nil }

        do {
            try destTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceVideo, at: .zero)
            if let transform = try? await sourceVideo.load(.preferredTransform) {
                destTrack.preferredTransform = transform
            }
        } catch {
            return nil
        }

        let preset = AVAssetExportPresetPassthrough
        guard let session = AVAssetExportSession(asset: composition, presetName: preset) else {
            return nil
        }
        let supportsMP4 = session.supportedFileTypes.contains(.mp4)
        let fileType: AVFileType = supportsMP4 ? .mp4 : .mov
        let ext = supportsMP4 ? "mp4" : "mov"
        let outURL = outputDir.appendingPathComponent("\(stem)-Muted.\(ext)")
        session.outputURL = outURL
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true
        await session.export()
        guard session.status == .completed, FileManager.default.fileExists(atPath: outURL.path) else {
            return nil
        }
        let size = (try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return (outURL, size)
    }

    // MARK: - Audio Format Conversion (macOS Native afconvert)

    public nonisolated static func convertAudio(
        from url: URL,
        outputDir: URL,
        stem: String,
        format: AudioExportFormat
    ) -> (audioURL: URL, byteSize: Int)? {
        let outURL = outputDir.appendingPathComponent("\(stem).\(format.fileExtension)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        switch format {
        case .m4a:
            process.arguments = ["-f", "m4af", "-d", "aac", "-b", "192000", url.path, outURL.path]
        case .wav:
            process.arguments = ["-f", "WAVE", "-d", "LEI16", url.path, outURL.path]
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: outURL.path) else {
                return nil
            }
            let size = (try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return (outURL, size)
        } catch {
            return nil
        }
    }

    // MARK: - Audio Metadata Summary

    public nonisolated static func inspectAudioInfo(for url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        let durationSec = (try? await asset.load(.duration).seconds) ?? 0
        guard durationSec.isFinite, durationSec > 0 else { return nil }

        let totalSec = Int(durationSec.rounded())
        let mins = totalSec / 60
        let secs = totalSec % 60
        let durationStr = String(format: "%02d:%02d", mins, secs)

        var parts: [String] = [url.lastPathComponent, durationStr]

        if let tracks = try? await asset.loadTracks(withMediaType: .audio), let track = tracks.first {
            if let descriptions = try? await track.load(.formatDescriptions),
               let desc = descriptions.first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                let khz = asbd.mSampleRate / 1000.0
                parts.append(String(format: "%.1f kHz", khz))
                let chLabel = asbd.mChannelsPerFrame == 1 ? "Mono" : (asbd.mChannelsPerFrame == 2 ? "Stereo" : "\(asbd.mChannelsPerFrame)ch")
                parts.append(chLabel)
            }
            if let rate = try? await track.load(.estimatedDataRate), rate > 0 {
                parts.append("\(Int((rate / 1000.0).rounded())) kbps")
            }
        }

        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Tabular (CSV / TSV / XLSX) → JSON & XLSX → CSV

    public nonisolated static func convertTabularToJSON(
        from url: URL,
        outputDir: URL,
        stem: String
    ) -> (jsonURL: URL, rowCount: Int, byteSize: Int)? {
        let ext = url.pathExtension.lowercased()
        let rows: [[String]]?
        if ext == "xlsx" {
            rows = XLSXTableExtractor.extractRows(from: url)
        } else if ext == "csv" || ext == "tsv" {
            let decoded = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, encoding: .utf16))
                ?? (try? String(contentsOf: url, encoding: .isoLatin1))
            guard var raw = decoded else { return nil }
            if raw.hasPrefix("\u{FEFF}") {
                raw.removeFirst()
            }
            let delimiter: Character = (ext == "tsv") ? "\t" : ","
            rows = parseDelimitedRows(raw, delimiter: delimiter)
        } else {
            return nil
        }

        guard let rows, rows.count >= 2 else { return nil }
        let headers = rows[0].enumerated().map { idx, h -> String in
            let cleaned = h.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? "column_\(idx + 1)" : cleaned
        }

        var objects: [[String: String]] = []
        objects.reserveCapacity(rows.count - 1)
        for row in rows.dropFirst() {
            var dict: [String: String] = [:]
            for (idx, header) in headers.enumerated() {
                dict[header] = idx < row.count ? row[idx] : ""
            }
            objects.append(dict)
        }

        guard let jsonData = try? JSONSerialization.data(
            withJSONObject: objects,
            options: [.prettyPrinted, .sortedKeys]
        ) else { return nil }

        let outURL = outputDir.appendingPathComponent("\(stem).json")
        do {
            try jsonData.write(to: outURL, options: [.atomic])
            return (outURL, objects.count, jsonData.count)
        } catch {
            return nil
        }
    }

    public nonisolated static func convertXLSXToCSV(
        from url: URL,
        outputDir: URL,
        stem: String
    ) -> (csvURL: URL, rowCount: Int, byteSize: Int)? {
        guard url.pathExtension.lowercased() == "xlsx",
              let rows = XLSXTableExtractor.extractRows(from: url),
              !rows.isEmpty else {
            return nil
        }
        let csvLines = rows.map { row in
            row.map { escapeCSVCell($0) }.joined(separator: ",")
        }
        let csvString = csvLines.joined(separator: "\n") + "\n"
        guard let data = csvString.data(using: .utf8) else { return nil }
        let outURL = outputDir.appendingPathComponent("\(stem).csv")
        do {
            try data.write(to: outURL, options: [.atomic])
            return (outURL, rows.count, data.count)
        } catch {
            return nil
        }
    }

    private nonisolated static func escapeCSVCell(_ raw: String) -> String {
        if raw.contains(",") || raw.contains("\"") || raw.contains("\n") || raw.contains("\r") {
            let doubled = raw.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(doubled)\""
        }
        return raw
    }

    private nonisolated static func parseDelimitedRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var pendingChar: Character? = nil

        while let ch = pendingChar ?? iterator.next() {
            pendingChar = nil
            if inQuotes {
                if ch == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" {
                            currentField.append("\"")
                        } else {
                            inQuotes = false
                            pendingChar = next
                        }
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" {
                    inQuotes = true
                } else if ch == delimiter {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\n" || ch == "\r\n" {
                    currentRow.append(currentField)
                    if currentRow.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else if ch == "\r" {
                    currentRow.append(currentField)
                    if currentRow.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(ch)
                }
            }
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            if currentRow.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                rows.append(currentRow)
            }
        }
        return rows
    }
}
