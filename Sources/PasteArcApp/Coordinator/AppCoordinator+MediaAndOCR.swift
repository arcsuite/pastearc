import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers
import AppCore
import CoreModels
import ContentIntelligence
import PasteDispatch
import PlatformServices
import StorageEngine

/// Per-key observable cells so async thumbnail, palette, and Color DNA decoding invalidates
/// ONLY the single card displaying that media item — zero grid-wide SwiftUI re-render storms.
@MainActor
@Observable
final class MediaThumbnailCell {
    var revision: Int = 0
}

@MainActor
@Observable
final class MediaPaletteCell {
    var colors: [ColorValue]
    init(_ colors: [ColorValue] = []) {
        self.colors = colors
    }
}

@MainActor
@Observable
final class MediaColorDNACell {
    var report: ColorDNAReport
    init(_ report: ColorDNAReport = ColorDNAReport(swatches: [], gradients: [])) {
        self.report = report
    }
}

/// SRP Module: Content Lens Inspection, Off-Main-Thread Thumbnails, Color DNA Palette, Media Squisher & Vision OCR.
extension AppCoordinator {

    public func inspect(_ item: ClipItem) -> ContentLensReport {
        analyzer.inspect(item.plainTextPreview)
    }

    /// Non-blocking thumbnail lookup: returns instant RAM cache hit on MainActor and decodes off-main-thread on cache miss.
    /// Uses per-key observable cells so finishing a decode re-renders ONLY the requesting card.
    public func thumbnail(for item: ClipItem, maxPixelSize: Int = 320) -> NSImage? {
        guard item.kind == .image, let blobRef = item.blobReference, let blobStore,
              let url = blobStore.safeBlobURL(for: blobRef) else { return nil }
        let key = "\(blobRef)_\(maxPixelSize)"
        let cell: MediaThumbnailCell
        if let existing = thumbnailCells[key] {
            cell = existing
        } else {
            let created = MediaThumbnailCell()
            thumbnailCells[key] = created
            if thumbnailCells.count > 180,
               let victim = thumbnailCells.keys.first(where: { $0 != key }) {
                thumbnailCells.removeValue(forKey: victim)
            }
            cell = created
        }
        _ = cell.revision
        if let cached = thumbnailCache.cachedThumbnail(for: url, maxPixelSize: maxPixelSize) {
            return cached
        }
        if !inFlightThumbnailKeys.contains(key) {
            inFlightThumbnailKeys.insert(key)
            let cache = thumbnailCache
            Task.detached(priority: .userInitiated) { [weak self] in
                let decoded = MemoryAwareThumbnailCache.decodeThumbnailCGImage(for: url, maxPixelSize: maxPixelSize)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.inFlightThumbnailKeys.remove(key)
                    if let decoded {
                        let img = NSImage(
                            cgImage: decoded.cgImage,
                            size: NSSize(width: decoded.cgImage.width, height: decoded.cgImage.height)
                        )
                        cache.store(img, estimatedCost: decoded.estimatedCost, for: url, maxPixelSize: maxPixelSize)
                        self.thumbnailCells[key]?.revision &+= 1
                    }
                }
            }
        }
        return nil
    }

    /// Downsamples Retina 5K images to max 1600px via ImageIO before allocating Lightbox backing buffers,
    /// cutting peak Lightbox RAM + VRAM by ~85-90% with crisp on-screen clarity.
    public func fullImage(for item: ClipItem) -> NSImage? {
        guard item.kind == .image, let blobRef = item.blobReference, let blobStore,
              let url = blobStore.safeBlobURL(for: blobRef) else { return nil }
        if let decoded = MemoryAwareThumbnailCache.decodeThumbnailCGImage(for: url, maxPixelSize: 1600) {
            return NSImage(
                cgImage: decoded.cgImage,
                size: NSSize(width: decoded.cgImage.width, height: decoded.cgImage.height)
            )
        }
        return NSImage(contentsOf: url)
    }

    /// Unified image save dialog delegating to the 6-format non-modal `executeImageSaveAs` pipeline.
    public func saveImageAs(_ item: ClipItem) {
        radialMorphOrchestrator.executeImageSaveAs(for: item)
    }

    /// Returns the on-disk file URL for dragging actual images or files out of PasteArc (zero main-thread disk stat during scroll).
    public func dragFileURL(for item: ClipItem) -> URL? {
        if item.kind == .image, let blobRef = item.blobReference, let blobStore {
            return blobStore.safeBlobURL(for: blobRef)
        }
        if item.kind == .file, let first = item.fileURLStrings.first {
            return URL(string: first)
        }
        return nil
    }

    /// Non-blocking palette lookup: serves cached swatches immediately and extracts dominant colors off-main-thread on miss.
    public func extractPalette(for item: ClipItem) -> [ColorValue] {
        guard item.kind == .image, let blobRef = item.blobReference, let blobStore,
              let url = blobStore.safeBlobURL(for: blobRef) else { return [] }
        let cell: MediaPaletteCell
        if let existing = paletteCells[blobRef] {
            cell = existing
        } else {
            let created = MediaPaletteCell(paletteCache[blobRef] ?? [])
            paletteCells[blobRef] = created
            if paletteCells.count > 120,
               let victim = paletteCells.keys.first(where: { $0 != blobRef }) {
                paletteCells.removeValue(forKey: victim)
            }
            cell = created
        }
        let current = cell.colors
        if !current.isEmpty || paletteCache[blobRef] != nil {
            return current
        }
        if !inFlightPaletteRefs.contains(blobRef) {
            inFlightPaletteRefs.insert(blobRef)
            Task.detached(priority: .utility) { [weak self] in
                let colors = ImageColorExtractor.extractDominantColors(from: url, maxColors: 6)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.inFlightPaletteRefs.remove(blobRef)
                    self.paletteCache[blobRef] = colors
                    if self.paletteCache.count > 120,
                       let victim = self.paletteCache.keys.first(where: { $0 != blobRef }) {
                        self.paletteCache.removeValue(forKey: victim)
                    }
                    if let targetCell = self.paletteCells[blobRef] {
                        targetCell.colors = colors
                    } else {
                        self.paletteCells[blobRef] = MediaPaletteCell(colors)
                    }
                }
            }
        }
        return current
    }

    /// Non-blocking Color DNA lookup: returns cached studio report immediately and computes off-main-thread on miss.
    public func extractColorDNA(for item: ClipItem) -> ColorDNAReport {
        guard item.kind == .image, let blobRef = item.blobReference, let blobStore,
              let url = blobStore.safeBlobURL(for: blobRef) else {
            return ColorDNAReport(swatches: [], gradients: [])
        }
        let cell: MediaColorDNACell
        if let existing = colorDNACells[blobRef] {
            cell = existing
        } else {
            let created = MediaColorDNACell(colorDNACache[blobRef] ?? ColorDNAReport(swatches: [], gradients: []))
            colorDNACells[blobRef] = created
            if colorDNACells.count > 80,
               let victim = colorDNACells.keys.first(where: { $0 != blobRef }) {
                colorDNACells.removeValue(forKey: victim)
            }
            cell = created
        }
        let current = cell.report
        if colorDNACache[blobRef] != nil {
            return current
        }
        if !inFlightColorDNARefs.contains(blobRef) {
            inFlightColorDNARefs.insert(blobRef)
            Task.detached(priority: .utility) { [weak self] in
                let dna = ImageColorExtractor.extractColorDNA(from: url, maxColors: 6)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.inFlightColorDNARefs.remove(blobRef)
                    self.colorDNACache[blobRef] = dna
                    if self.colorDNACache.count > 80,
                       let victim = self.colorDNACache.keys.first(where: { $0 != blobRef }) {
                        self.colorDNACache.removeValue(forKey: victim)
                    }
                    if let targetCell = self.colorDNACells[blobRef] {
                        targetCell.report = dna
                    } else {
                        self.colorDNACells[blobRef] = MediaColorDNACell(dna)
                    }
                }
            }
        }
        return current
    }

    public func saveColorToClipboard(_ color: ColorValue, sourceImage: ClipItem?) {
        let hex = color.hexString
        let originApp = sourceImage?.sourceAppName ?? "Image"
        let clip = ClipItem(
            contentHash: "color-dna-\(hex)-\(UUID().uuidString.prefix(8))",
            kind: .color,
            title: "Color DNA · \(hex)",
            plainTextPreview: hex,
            sourceBundleID: Bundle.main.bundleIdentifier,
            sourceAppName: "Color DNA · \(originApp)",
            payloadByteSize: hex.utf8.count
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("save color to clipboard") {
                try await self.store.save(clip)
            }
            await self.reloadItems()
            if ok {
                self.showTransientFeedback("Added \(hex) to Clipboard")
            }
        }
    }

    public func savePaletteToClipboard(_ report: ColorDNAReport, sourceImage: ClipItem?) {
        guard !report.swatches.isEmpty else { return }
        let originApp = sourceImage?.sourceAppName ?? "Image"
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performStorageMutation("save color palette to clipboard") {
                for swatch in report.swatches {
                    let hex = swatch.color.hexString
                    let clip = ClipItem(
                        contentHash: "color-dna-\(hex)-\(UUID().uuidString.prefix(8))",
                        kind: .color,
                        title: "\(swatch.roleName) · \(hex)",
                        plainTextPreview: hex,
                        sourceBundleID: Bundle.main.bundleIdentifier,
                        sourceAppName: "Color DNA · \(originApp)",
                        payloadByteSize: hex.utf8.count
                    )
                    try await self.store.save(clip)
                }
            }
            await self.reloadItems()
            if ok {
                self.showTransientFeedback("Added \(report.swatches.count) Color DNA swatches to Clipboard")
            }
        }
    }

    public func estimateSquishedSizeAsync(
        for item: ClipItem,
        quality: Double,
        crop: MediaCropAspect,
        format: ImageOutputFormat = .jpeg,
        scaleFactor: Double = 1.0
    ) async -> Int? {
        guard item.kind == .image, let blobRef = item.blobReference, let blobStore,
              let url = blobStore.safeBlobURL(for: blobRef) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let raw = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let squished = MediaSquisher.transform(
                    data: raw,
                    scaleFactor: scaleFactor,
                    format: format,
                    quality: quality,
                    crop: crop
                  ) else {
                return nil
            }
            return squished.data.count
        }.value
    }

    /// Unified image compression/conversion delegating to `RadialMorphOrchestrator.transformAndCopyImageAsync`
    /// so compressed images get `.tiff` + `.fileURL` compatibility, error reporting, and durable history persistence.
    public func copySquishedImage(
        for item: ClipItem,
        quality: Double,
        crop: MediaCropAspect,
        format: ImageOutputFormat = .jpeg,
        scaleFactor: Double = 1.0
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.beginTransform(for: item.id)
            defer { self.endTransform(for: item.id) }
            _ = await self.radialMorphOrchestrator.transformAndCopyImageAsync(
                item,
                scaleFactor: scaleFactor,
                format: format,
                quality: quality,
                crop: crop,
                label: "Compressed \(format.displayName)"
            )
        }
    }

    /// Runs on-device Vision OCR on demand for an existing image clip with explicit error logging and feedback.
    public func runOCRNow(for item: ClipItem) {
        guard item.kind == .image, let blobRef = item.blobReference, let blobStore,
              let imageURL = blobStore.safeBlobURL(for: blobRef) else {
            showTransientFeedback("Image data unavailable")
            return
        }
        guard !ocrInProgressIDs.contains(item.id) else { return }
        let clipID = item.id
        let engine = ocrEngine
        let clipStore = store
        ocrInProgressIDs.insert(clipID)
        Task.detached(priority: .userInitiated) { [weak self] in
            var ocrErrorMessage: String?
            let cleaned: String
            do {
                let recognized = try await engine.recognizeText(at: imageURL)
                cleaned = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                cleaned = ""
                ocrErrorMessage = error.localizedDescription
                await LocalDiagnosticLogger.shared.log("Vision", "OCR failed: \(error.localizedDescription)")
            }
            var saveFailed = false
            if !cleaned.isEmpty {
                do {
                    try await clipStore.updateOCRText(id: clipID, ocrText: cleaned)
                } catch {
                    saveFailed = true
                    await LocalDiagnosticLogger.shared.log("Storage", "Failed to save OCR text: \(error.localizedDescription)")
                }
            }
            await self?.reloadItems()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.ocrInProgressIDs.remove(clipID)
                if let ocrErrorMessage {
                    self.showTransientFeedback("OCR error: \(ocrErrorMessage)")
                    return
                }
                guard let refreshed = self.items.first(where: { $0.id == clipID }) else { return }
                if saveFailed {
                    self.showTransientFeedback("Storage error: could not save OCR text")
                } else {
                    self.showTransientFeedback(cleaned.isEmpty ? "No readable text found in image" : "Extracted OCR Text")
                }
                if self.inspectedItem?.id == clipID {
                    self.inspectedItem = refreshed
                }
            }
        }
    }
}
