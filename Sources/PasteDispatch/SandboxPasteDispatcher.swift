import AppKit
import Foundation
import CoreModels
import StorageEngine

/// Protocol abstraction over NSPasteboard writes for 100% deterministic unit & CI testing.
@MainActor
public protocol PasteboardWriting: AnyObject {
    func clearAll()
    func writeString(_ string: String, forType type: NSPasteboard.PasteboardType)
    func writeData(_ data: Data, forType type: NSPasteboard.PasteboardType)
    func writeFileURLs(_ urls: [URL])
    func writeFileWithImageFallback(url: URL, imageData: Data, imageType: NSPasteboard.PasteboardType) -> Bool
    func writeMultiRepresentationBundle(_ bundle: PasteboardRepresentationBundle) -> Bool
}

public extension PasteboardWriting {
    func writeFileWithImageFallback(url: URL, imageData: Data, imageType: NSPasteboard.PasteboardType) -> Bool { false }
    func writeMultiRepresentationBundle(_ bundle: PasteboardRepresentationBundle) -> Bool { false }
}

extension NSPasteboard: PasteboardWriting {
    public func clearAll() {
        clearContents()
    }

    public func writeString(_ string: String, forType type: NSPasteboard.PasteboardType) {
        if types?.contains(type) != true {
            addTypes([type], owner: nil)
        }
        setString(string, forType: type)
    }

    public func writeData(_ data: Data, forType type: NSPasteboard.PasteboardType) {
        if types?.contains(type) != true {
            addTypes([type], owner: nil)
        }
        setData(data, forType: type)
    }

    public func writeFileURLs(_ urls: [URL]) {
        writeObjects(urls as [NSURL])
    }

    public func writeFileWithImageFallback(url: URL, imageData: Data, imageType: NSPasteboard.PasteboardType) -> Bool {
        let pbItem = NSPasteboardItem()
        pbItem.setString(url.absoluteString, forType: .fileURL)
        pbItem.setPropertyList([url.path], forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))
        pbItem.setData(imageData, forType: imageType)
        return writeObjects([pbItem])
    }

    public func writeMultiRepresentationBundle(_ bundle: PasteboardRepresentationBundle) -> Bool {
        guard !bundle.items.isEmpty else { return false }
        var pbItems: [NSPasteboardItem] = []
        for snapshot in bundle.items {
            let pbItem = NSPasteboardItem()
            for (uti, data) in snapshot.representations {
                pbItem.setData(data, forType: NSPasteboard.PasteboardType(uti))
            }
            pbItems.append(pbItem)
        }
        return writeObjects(pbItems)
    }
}

/// Mac App Store Guideline 2.4.5 compliant dispatcher with full multi-type macOS fidelity:
/// Restores multi-UTI bundles (Figma/Keynote/Excel/Vector PDF & SVG/RTFD/WebArchive/NSColor/Rich Links),
/// real files (with dual image payload for single image files), PNG images, RTF/HTML + plain-text fallback, or strict plain text.
@MainActor
public final class SandboxPasteDispatcher: PasteDispatching {
    public static let internalMarkerType = NSPasteboard.PasteboardType("com.pastearc.internal")
    public static let transientMarkerType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let imageFileExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "gif"]
    private static let maxDualImageFileBytes = 20 * 1024 * 1024

    private let pasteboard: any PasteboardWriting
    private let blobStore: ContentAddressedBlobStore?
    private var dispatchGeneration: UInt64 = 0

    public init(pasteboard: any PasteboardWriting = NSPasteboard.general, blobStore: ContentAddressedBlobStore? = nil) {
        self.pasteboard = pasteboard
        self.blobStore = blobStore
    }

    public func dispatch(_ request: PasteRequest) {
        dispatchGeneration &+= 1
        if request.overrideText == nil, request.item.kind != .file,
           let blobRef = request.item.blobReference, let blobStore,
           let blobURL = blobStore.safeBlobURL(for: blobRef) {
            if let data = try? Data(contentsOf: blobURL, options: .mappedIfSafe) {
                if writeBlobPayload(data: data, request: request) {
                    return
                }
            }
        }
        writeSynchronous(request)
    }

    public func dispatchAsync(_ request: PasteRequest) async {
        dispatchGeneration &+= 1
        let token = dispatchGeneration

        if let overrideText = request.overrideText {
            pasteboard.clearAll()
            pasteboard.writeString(overrideText, forType: .string)
            tagPasteboard(isSensitive: request.item.sensitivity == .sensitiveSecret)
            return
        }

        if request.asPlainText && request.item.kind != .image {
            if request.item.kind == .file {
                let paths = resolvedFilePaths(for: request.item)
                guard token == dispatchGeneration else { return }
                pasteboard.clearAll()
                pasteboard.writeString(paths.isEmpty ? request.item.plainTextPreview : paths.joined(separator: "\n"), forType: .string)
                tagPasteboard(isSensitive: false)
                return
            }
            if let blobRef = request.item.blobReference,
               request.item.payloadUTI == NSPasteboard.PasteboardType.string.rawValue,
               let blobStore,
               let data = try? await blobStore.load(reference: blobRef),
               let fullText = String(data: data, encoding: .utf8) {
                guard token == dispatchGeneration else { return }
                pasteboard.clearAll()
                pasteboard.writeString(fullText, forType: .string)
                tagPasteboard(isSensitive: request.item.sensitivity == .sensitiveSecret)
                return
            }
            guard token == dispatchGeneration else { return }
            pasteboard.clearAll()
            pasteboard.writeString(request.item.plainTextPreview, forType: .string)
            tagPasteboard(isSensitive: request.item.sensitivity == .sensitiveSecret)
            return
        }

        if request.item.kind == .file, !request.item.fileURLStrings.isEmpty {
            let urls = request.item.fileURLStrings.compactMap(URL.init(string:))
            if !urls.isEmpty {
                guard token == dispatchGeneration else { return }
                writeFilePayload(urls: urls)
                return
            }
        }

        if let blobRef = request.item.blobReference, let blobStore,
           let data = try? await blobStore.load(reference: blobRef) {
            guard token == dispatchGeneration else { return }
            if writeBlobPayload(data: data, request: request) {
                return
            }
        }

        guard token == dispatchGeneration else { return }
        writeSynchronous(request)
    }

    private func resolvedFilePaths(for item: ClipItem) -> [String] {
        item.fileURLStrings.compactMap { URL(string: $0)?.path }
    }

    private func writeFilePayload(urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        let effectiveURLs = existing.isEmpty ? urls : existing
        pasteboard.clearAll()
        if effectiveURLs.count == 1,
           let only = effectiveURLs.first,
           existing.count == 1,
           let (imageData, imageType) = loadSingleImageFileDataIfSmall(only) {
            if pasteboard.writeFileWithImageFallback(url: only, imageData: imageData, imageType: imageType) {
                tagPasteboard(isSensitive: false)
                return
            }
        }
        pasteboard.writeFileURLs(effectiveURLs)
        tagPasteboard(isSensitive: false)
    }

    private func loadSingleImageFileDataIfSmall(_ url: URL) -> (Data, NSPasteboard.PasteboardType)? {
        let ext = url.pathExtension.lowercased()
        guard Self.imageFileExtensions.contains(ext) else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int,
              fileSize > 0, fileSize <= Self.maxDualImageFileBytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        switch ext {
        case "png":
            return (data, .png)
        case "tiff", "tif":
            return (data, .tiff)
        case "jpg", "jpeg":
            return (data, NSPasteboard.PasteboardType("public.jpeg"))
        case "heic":
            return (data, NSPasteboard.PasteboardType("public.heic"))
        default:
            if let rep = NSBitmapImageRep(data: data),
               let png = rep.representation(using: .png, properties: [:]) {
                return (png, .png)
            }
            return nil
        }
    }

    private func writeBlobPayload(data: Data, request: PasteRequest) -> Bool {
        let isSensitive = request.item.sensitivity == .sensitiveSecret

        // Oversized plain text offloaded to blobStore -> restore full UTF-8 string even in plainText mode
        if request.item.payloadUTI == NSPasteboard.PasteboardType.string.rawValue,
           let fullText = String(data: data, encoding: .utf8) {
            pasteboard.clearAll()
            pasteboard.writeString(fullText, forType: .string)
            tagPasteboard(isSensitive: isSensitive)
            return true
        }

        if request.item.kind == .image {
            pasteboard.clearAll()
            let type = request.item.payloadUTI.map { NSPasteboard.PasteboardType($0) } ?? .png
            pasteboard.writeData(data, forType: type)
            tagPasteboard(isSensitive: isSensitive)
            return true
        }

        guard !request.asPlainText else { return false }

        // Full multi-representation / multi-item macOS bundle (Figma, Keynote, Excel, PDF/SVG, RTFD, WebArchive, NSColor, Rich Links)
        if request.item.payloadUTI == PasteboardRepresentationBundle.uti,
           let bundle = PasteboardRepresentationBundle.decode(from: data) {
            pasteboard.clearAll()
            if pasteboard.writeMultiRepresentationBundle(bundle) {
                tagPasteboard(isSensitive: isSensitive)
                return true
            }
            return false
        }

        pasteboard.clearAll()
        if let uti = request.item.payloadUTI {
            pasteboard.writeData(data, forType: NSPasteboard.PasteboardType(uti))
            pasteboard.writeString(request.item.plainTextPreview, forType: .string)
        } else {
            pasteboard.writeString(request.item.plainTextPreview, forType: .string)
        }
        tagPasteboard(isSensitive: isSensitive)
        return true
    }

    private func writeSynchronous(_ request: PasteRequest) {
        let isSensitive = request.item.sensitivity == .sensitiveSecret
        if let overrideText = request.overrideText {
            pasteboard.clearAll()
            pasteboard.writeString(overrideText, forType: .string)
            tagPasteboard(isSensitive: isSensitive)
            return
        }
        if request.asPlainText && request.item.kind != .image {
            if request.item.kind == .file {
                let paths = resolvedFilePaths(for: request.item)
                pasteboard.clearAll()
                pasteboard.writeString(paths.isEmpty ? request.item.plainTextPreview : paths.joined(separator: "\n"), forType: .string)
                tagPasteboard(isSensitive: false)
                return
            }
            pasteboard.clearAll()
            pasteboard.writeString(request.item.plainTextPreview, forType: .string)
            tagPasteboard(isSensitive: isSensitive)
            return
        }
        if request.item.kind == .file, !request.item.fileURLStrings.isEmpty {
            let urls = request.item.fileURLStrings.compactMap(URL.init(string:))
            if !urls.isEmpty {
                writeFilePayload(urls: urls)
                return
            }
        }
        // Never silently paste "Image 1920×1080" or a missing file's bare name as plain text
        if request.item.kind == .image || request.item.kind == .file {
            return
        }
        pasteboard.clearAll()
        pasteboard.writeString(request.item.plainTextPreview, forType: .string)
        tagPasteboard(isSensitive: isSensitive)
    }

    private func tagPasteboard(isSensitive: Bool) {
        pasteboard.writeData(Data([1]), forType: Self.internalMarkerType)
        if isSensitive {
            pasteboard.writeData(Data([1]), forType: Self.transientMarkerType)
        }
    }
}
