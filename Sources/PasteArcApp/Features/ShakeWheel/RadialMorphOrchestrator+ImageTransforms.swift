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

extension RadialMorphOrchestrator {
    // MARK: - Private Async Image & Utility Helpers

    func resolveImageURL(for item: ClipItem) -> URL? {
        if let blobRef = item.blobReference, let blobStore {
            let url = blobStore.blobURL(for: blobRef)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        if let first = item.fileURLStrings.first, let url = URL(string: first),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    func resolvedFileURLs(for item: ClipItem) -> [URL] {
        item.fileURLStrings.compactMap { URL(string: $0) }
    }

    func fixSpellingAndCopyAsync(_ item: ClipItem) async -> RadialMorphExecutionResult {
        guard item.sensitivity != .sensitiveSecret else {
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Protected secret clip")
        }
        let sourceText = item.plainTextPreview
        let result = await NativeSpellFixer.fixSpellingAsync(in: sourceText)
        if result.fixCount > 0 {
            let plural = result.fixCount == 1 ? "typo" : "typos"
            copyCustomText(result.correctedText, label: "Fixed \(result.fixCount) \(plural) & Copied")
            let delta = RadialMorphDeltaFormatter.formatCharDelta(before: sourceText.count, after: result.correctedText.count)
            let chained = ClipItem(
                contentHash: "chain-\(UUID().uuidString)",
                kind: item.kind,
                title: item.title,
                plainTextPreview: result.correctedText,
                sourceBundleID: item.sourceBundleID,
                sourceAppName: item.sourceAppName,
                payloadByteSize: result.correctedText.utf8.count
            )
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: delta,
                previewSnippet: Self.compactSnippet(result.correctedText, fallback: "Fixed \(result.fixCount) \(plural)"),
                chainedItem: chained,
                payloadOverride: .text(result.correctedText)
            )
        } else {
            showTransientFeedback("No spelling issues found")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No spelling issues found")
        }
    }

    func copyQRCodePNGAsync(for text: String) async -> RadialMorphExecutionResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showTransientFeedback("Nothing to encode as QR code")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Nothing to encode as QR")
        }
        let byteCount = trimmed.utf8.count
        guard byteCount <= QRCodeGenerator.maxPayloadBytes else {
            let msg = "Too long for QR (\(byteCount) B · max \(QRCodeGenerator.maxPayloadBytes))"
            showTransientFeedback(msg)
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: msg)
        }
        let pngData = await Task.detached(priority: .userInitiated) {
            QRCodeGenerator.generatePNGData(from: trimmed, dimension: 512)
        }.value
        guard let pngData else {
            showTransientFeedback("Could not generate QR code")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Could not generate QR")
        }
        Self.pruneStaleTempFiles()
        let tempURL = Self.makeCleanTempImageURL(stem: "QR-Code", ext: "png")
        try? pngData.write(to: tempURL, options: [.atomic])
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(pngData.count), countStyle: .file)
        let savedClip = await coordinator.commitGeneratedImage(
            pngData,
            uti: UTType.png.identifier,
            title: tempURL.lastPathComponent,
            tempFileURL: tempURL,
            sourceItem: nil,
            feedback: "Copied QR Code PNG (512×512 · \(sizeStr))",
            plainTextPreview: "QR Code · \(trimmed.prefix(80))"
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: "QR 512×512 · \(sizeStr)",
            previewSnippet: "QR Code PNG (\(sizeStr))",
            chainedItem: savedClip,
            payloadOverride: .imageData(pngData, uti: UTType.png.identifier)
        )
    }

    func removeBackgroundAndCopyAsync(_ item: ClipItem) async -> RadialMorphExecutionResult {
        guard let imageURL = resolveImageURL(for: item) else {
            showTransientFeedback("Image data unavailable")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Image data unavailable")
        }
        coordinator.beginTransform(for: item.id)
        defer { coordinator.endTransform(for: item.id) }
        let originalBytes = (try? imageURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? item.payloadByteSize
        showTransientFeedback("Removing Background…")
        let visionResult = await Task.detached(priority: .userInitiated) {
            VisionImageIntelligence.removeBackgroundResult(from: imageURL)
        }.value
        let pngData: Data
        switch visionResult {
        case .success(let data):
            pngData = data
        case .failure(let error):
            let message = error.localizedDescription
            await LocalDiagnosticLogger.shared.log("Vision", "removeBackground failed: \(message)")
            showTransientFeedback(message)
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: message)
        }
        Self.pruneStaleTempFiles()
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(pngData.count), countStyle: .file)
        let delta = RadialMorphDeltaFormatter.formatByteDelta(before: originalBytes, after: pngData.count)
        let baseStem = item.title.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "Image"
        let tempURL = Self.makeCleanTempImageURL(stem: "\(baseStem)-nobg", ext: "png")
        try? pngData.write(to: tempURL, options: [.atomic])
        let savedClip = await coordinator.commitGeneratedImage(
            pngData,
            uti: UTType.png.identifier,
            title: tempURL.lastPathComponent,
            tempFileURL: tempURL,
            sourceItem: item,
            feedback: "Removed Background & Saved (PNG · \(sizeStr))",
            plainTextPreview: item.plainTextPreview.isEmpty ? tempURL.lastPathComponent : item.plainTextPreview
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: delta,
            previewSnippet: "BG Removed · \(sizeStr)",
            chainedItem: savedClip,
            payloadOverride: .imageData(pngData, uti: UTType.png.identifier)
        )
    }

    func scanQRAndCopyAsync(_ item: ClipItem) async -> RadialMorphExecutionResult {
        guard let imageURL = resolveImageURL(for: item) else {
            showTransientFeedback("Image data unavailable")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Image data unavailable")
        }
        coordinator.beginTransform(for: item.id)
        defer { coordinator.endTransform(for: item.id) }
        let result = await Task.detached(priority: .userInitiated) {
            VisionImageIntelligence.detectBarcodesResult(in: imageURL)
        }.value
        let payloads: [String]
        switch result {
        case .success(let decoded):
            payloads = decoded
        case .failure(let error):
            let message = error.localizedDescription
            await LocalDiagnosticLogger.shared.log("Vision", "detectBarcodes failed: \(message)")
            showTransientFeedback(message)
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: message)
        }
        let joined = payloads.joined(separator: "\n")
        let label = payloads.count > 1 ? "Copied \(payloads.count) QR / Barcode Payloads" : "Copied QR Code Payload"
        copyCustomText(joined, label: label)
        return Self.makeTextResult(joined, sourceItem: item, fallbackTitle: label)
    }

    func executeImageOCRAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        if let ocr = item.ocrText, !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copyCustomText(ocr, label: "Copied OCR Text")
            return Self.makeTextResult(ocr, sourceItem: item, fallbackTitle: "OCR Text")
        }
        guard let imageURL = resolveImageURL(for: item) else {
            showTransientFeedback("Image data unavailable")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Image data unavailable")
        }
        let engine = ocrEngine
        let clipStore = store
        let isStoredClip = !item.contentHash.hasPrefix("external-drag-")
        let clipID = item.id
        showTransientFeedback("Extracting OCR Text…")
        let recognized = await Task.detached(priority: .userInitiated) {
            let text = (try? await engine.recognizeText(at: imageURL))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if isStoredClip, !text.isEmpty {
                do {
                    try await clipStore.updateOCRText(id: clipID, ocrText: text)
                } catch {
                    await LocalDiagnosticLogger.shared.log("Storage", "Failed to persist Shake Wheel OCR text: \(error.localizedDescription)")
                }
            }
            return text
        }.value
        if recognized.isEmpty {
            showTransientFeedback("No readable text found in image")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No text found in image")
        }
        copyCustomText(recognized, label: "Copied OCR Text")
        return Self.makeTextResult(recognized, sourceItem: item, fallbackTitle: "OCR Text")
    }

    func executeImagePaletteExtractionAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        if let blobRef = item.blobReference, let cached = paletteCache[blobRef], !cached.isEmpty {
            let hexList = cached.map(\.hexString).joined(separator: ", ")
            copyCustomText(hexList, label: "Copied Palette (\(cached.count) colors)")
            return Self.makeTextResult(hexList, sourceItem: item, fallbackTitle: "Color Palette")
        }
        guard let imageURL = resolveImageURL(for: item) else {
            showTransientFeedback("Image data unavailable")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Image data unavailable")
        }
        let blobRef = item.blobReference
        let colors = await Task.detached(priority: .userInitiated) {
            ImageColorExtractor.extractDominantColors(from: imageURL, maxColors: 6)
        }.value
        if let blobRef {
            paletteCache[blobRef] = colors
        }
        guard !colors.isEmpty else {
            showTransientFeedback("Could not extract color palette")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Could not extract palette")
        }
        let hexList = colors.map(\.hexString).joined(separator: ", ")
        copyCustomText(hexList, label: "Copied Palette (\(colors.count) colors)")
        return Self.makeTextResult(hexList, sourceItem: item, fallbackTitle: "Color Palette")
    }

    func executeImageBase64CopyAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        guard let imageURL = resolveImageURL(for: item) else {
            showTransientFeedback("Image data unavailable")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Image data unavailable")
        }
        let encoded: (uri: String, sizeStr: String)? = await Task.detached(priority: .userInitiated) {
            guard let raw = try? Data(contentsOf: imageURL, options: .mappedIfSafe) else { return nil }
            let hasAlpha: Bool = {
                guard let src = CGImageSourceCreateWithData(raw as CFData, nil),
                      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
                    return false
                }
                return (props[kCGImagePropertyHasAlpha] as? Bool) == true
            }()

            let mime: String
            let payload: Data
            if raw.count > 256_000 {
                if hasAlpha,
                   let resizedPNG = MediaSquisher.transform(data: raw, scaleFactor: 1.0, maxDimension: 1280, format: .png, quality: 1.0, crop: .original) {
                    mime = "image/png"
                    payload = resizedPNG.data
                } else if let compressed = MediaSquisher.transform(data: raw, scaleFactor: 1.0, format: .jpeg, quality: 0.82, crop: .original) {
                    mime = "image/jpeg"
                    payload = compressed.data
                } else {
                    mime = "image/png"
                    payload = raw
                }
            } else {
                let ext = imageURL.pathExtension.lowercased()
                mime = (!hasAlpha && (ext == "jpg" || ext == "jpeg")) ? "image/jpeg" : "image/png"
                payload = raw
            }
            let uri = "data:\(mime);base64,\(payload.base64EncodedString())"
            let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(uri.utf8.count), countStyle: .file)
            return (uri, sizeStr)
        }.value
        guard let encoded else {
            showTransientFeedback("Image data unavailable")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Image data unavailable")
        }
        copyCustomText(encoded.uri, label: "Copied Base64 Data URI (\(encoded.sizeStr))")
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: "Base64 · \(encoded.sizeStr)",
            previewSnippet: "Base64 URI (\(encoded.sizeStr))",
            payloadOverride: .text(encoded.uri)
        )
    }

    func executeImageSaveAs(for item: ClipItem) {
        guard let sourceURL = resolveImageURL(for: item),
              let data = try? Data(contentsOf: sourceURL) else {
            showTransientFeedback("Image data unavailable")
            return
        }
        let createdAt = item.createdAt
        // Defer NSSavePanel presentation briefly so any active drag-release & .screenSaver overlay finishes first.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSSavePanel()
            var allowedTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .pdf]
            if let avifType = UTType(ImageOutputFormat.avif.uti) {
                allowedTypes.insert(avifType, at: 2)
            }
            panel.allowedContentTypes = allowedTypes
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd-HHmmss"
            panel.nameFieldStringValue = "PasteArc-\(formatter.string(from: createdAt)).png"
            ModalPresentationHelper.beginSavePanel(panel) { response in
                guard response == .OK, let dest = panel.url else { return }
                let ext = dest.pathExtension.lowercased()
                let targetFormat: ImageOutputFormat
                switch ext {
                case "jpg", "jpeg": targetFormat = .jpeg
                case "heic", "heif": targetFormat = .heic
                case "avif": targetFormat = .avif
                case "tif", "tiff": targetFormat = .tiff
                case "pdf": targetFormat = .pdf
                default: targetFormat = .png
                }
                do {
                    if let converted = MediaSquisher.transform(data: data, scaleFactor: 1.0, format: targetFormat, quality: targetFormat.isLossy ? 0.90 : 1.0, crop: .original) {
                        try converted.data.write(to: dest, options: [.atomic])
                    } else {
                        try data.write(to: dest, options: [.atomic])
                    }
                    Task { @MainActor [weak self] in
                        self?.showTransientFeedback("Saved \(dest.lastPathComponent)")
                    }
                } catch {
                    Task { @MainActor [weak self] in
                        self?.showTransientFeedback("Failed to save image")
                    }
                }
            }
        }
    }

    func transformAndCopyImageAsync(
        _ item: ClipItem,
        scaleFactor: Double,
        format: ImageOutputFormat,
        quality: Double,
        crop: MediaCropAspect,
        label: String
    ) async -> RadialMorphExecutionResult {
        let isImageCapable = (item.kind == .image)
            || (item.kind == .file && RadialFileSubType.classify(fileURLStrings: item.fileURLStrings) == .imageSingle)
        guard isImageCapable, let url = resolveImageURL(for: item) else {
            showTransientFeedback("Image data unavailable")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Image data unavailable")
        }
        struct TransformedImagePayload: Sendable {
            let data: Data
            let uti: String
            let width: Int
            let height: Int
            let rawCount: Int
            let tempURL: URL
        }
        let sourceStem: String = {
            if let title = item.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let withoutExt = URL(fileURLWithPath: title).deletingPathExtension().lastPathComponent
                return Self.sanitizedFilenameStem(from: withoutExt, fallback: "Image")
            }
            let urlStem = url.deletingPathExtension().lastPathComponent
            if !urlStem.hasPrefix("PasteArc-") && urlStem.count < 36 {
                return Self.sanitizedFilenameStem(from: urlStem, fallback: "Image")
            }
            return "Image"
        }()
        let suffix: String = {
            if crop == .square { return "-1x1" }
            if scaleFactor <= 0.26 { return "-25%" }
            if scaleFactor <= 0.51 { return "-50%" }
            return ""
        }()
        let transformed: TransformedImagePayload? = await Task.detached(priority: .userInitiated) {
            guard let raw = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let result = MediaSquisher.transform(
                    data: raw,
                    scaleFactor: scaleFactor,
                    format: format,
                    quality: quality,
                    crop: crop
                  ) else {
                return nil
            }
            let ext = ImageOutputFormat.fileExtension(forUTI: result.uti)
            let tempURL = Self.makeCleanTempImageURL(stem: sourceStem + suffix, ext: ext)
            try? result.data.write(to: tempURL, options: [.atomic])
            return TransformedImagePayload(
                data: result.data,
                uti: result.uti,
                width: result.width,
                height: result.height,
                rawCount: raw.count,
                tempURL: tempURL
            )
        }.value

        guard let transformed else {
            showTransientFeedback("Could not transform image")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Could not transform image")
        }
        Self.pruneStaleTempFiles()
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(transformed.data.count), countStyle: .file)
        let delta = RadialMorphDeltaFormatter.formatByteDelta(before: transformed.rawCount, after: transformed.data.count)
        let actualLabel: String
        if (format == .heic || format == .avif) && transformed.uti == ImageOutputFormat.jpeg.uti {
            actualLabel = "Converted to JPEG (\(format.displayName) unavailable)"
        } else {
            actualLabel = label
        }
        let savedClip = await coordinator.commitGeneratedImage(
            transformed.data,
            uti: transformed.uti,
            title: transformed.tempURL.lastPathComponent,
            tempFileURL: transformed.tempURL,
            sourceItem: item,
            feedback: "\(actualLabel) · \(transformed.width)×\(transformed.height) (\(sizeStr))",
            plainTextPreview: item.plainTextPreview.isEmpty ? transformed.tempURL.lastPathComponent : item.plainTextPreview
        )
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: delta,
            previewSnippet: "\(transformed.width)×\(transformed.height) · \(sizeStr)",
            chainedItem: savedClip,
            payloadOverride: .imageData(transformed.data, uti: transformed.uti)
        )
    }

    /// Creates a clean, human-readable temporary image path inside a collision-free `PasteArc-Export-*`
    /// directory (automatically pruned after 30 minutes) so apps that read `.fileURL` receive a tidy filename.
    nonisolated static func makeCleanTempImageURL(stem: String, ext: String) -> URL {
        let fm = FileManager.default
        let safeStem = sanitizedFilenameStem(from: stem, fallback: "Image")
        let exportDir = fm.temporaryDirectory
            .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
        if (try? fm.createDirectory(at: exportDir, withIntermediateDirectories: true)) != nil {
            return exportDir.appendingPathComponent("\(safeStem).\(ext)")
        }
        return fm.temporaryDirectory.appendingPathComponent("\(safeStem)-\(UUID().uuidString.prefix(6)).\(ext)")
    }

    /// Periodically removes stale PasteArc ShakeWheel temporary drag/chain/export files older than 30 minutes.
    static func pruneStaleTempFiles(olderThanSeconds: TimeInterval = 1_800) {
        Task.detached(priority: .utility) {
            Self.pruneStaleTempFilesSync(olderThanSeconds: olderThanSeconds)
        }
    }

    /// Synchronously removes PasteArc ShakeWheel temporary drag/chain/export files (used by Factory Reset).
    nonisolated static func pruneStaleTempFilesSync(olderThanSeconds: TimeInterval = 0) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let contents = try? fm.contentsOfDirectory(
            at: tmp,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-max(0, olderThanSeconds))
        for url in contents {
            let name = url.lastPathComponent
            guard name.hasPrefix("PasteArc-Drag-")
                || name.hasPrefix("PasteArc-Chain-")
                || name.hasPrefix("PasteArc-Export-") else { continue }
            if olderThanSeconds <= 0 {
                try? fm.removeItem(at: url)
                continue
            }
            if let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate),
               modDate < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }
}
