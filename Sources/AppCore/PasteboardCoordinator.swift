import AppKit
import Foundation
import CoreModels
import PasteDispatch

/// Single Authoritative Gateway for all `NSPasteboard.general` reads and writes across PasteArc.
/// Guarantees every programmatic write carries `com.pastearc.internal` (preventing capture echo loops)
/// and `org.nspasteboard.TransientType` for sensitive secrets.
@MainActor
public final class PasteboardCoordinator {
    public static let shared = PasteboardCoordinator()

    private let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var changeCount: Int {
        pasteboard.changeCount
    }

    public func readCurrentString() -> String? {
        pasteboard.string(forType: .string)
    }

    public func clear() {
        pasteboard.clearContents()
    }

    /// Appends transient/concealed markers (e.g. for Burn Copy) without clearing existing rich representations.
    public func addTransientConcealedMarkers(_ typeIdentifiers: [String]) {
        guard !typeIdentifiers.isEmpty else { return }
        let markerTypes = typeIdentifiers.map { NSPasteboard.PasteboardType($0) }
        pasteboard.addTypes(markerTypes, owner: nil)
        for marker in markerTypes {
            pasteboard.setData(Data(), forType: marker)
        }
    }

    public func writeData(
        _ data: Data,
        forType type: NSPasteboard.PasteboardType,
        plainTextFallback: String? = nil,
        isSensitive: Bool = false
    ) {
        pasteboard.clearContents()
        pasteboard.setData(data, forType: type)
        if let plainTextFallback {
            pasteboard.setString(plainTextFallback, forType: .string)
        }
        tagInternal(isSensitive: isSensitive)
    }

    public func writeFileURLs(_ urls: [URL], isSensitive: Bool = false) {
        guard !urls.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        tagInternal(isSensitive: isSensitive)
    }

    /// Writes transformed image bytes with rich multi-representation compatibility:
    /// - Primary UTI (`public.png`, `public.jpeg`, `public.heic`, `public.tiff`)
    /// - Alpha-preserving `.tiff` fallback for native macOS apps (Mail, Notes, Keynote, Preview)
    /// - Optional `fileURL` pointing to the materialized temp file so Finder `⌘V` and HEIC-unaware apps also work cleanly.
    public func writeImageData(
        _ data: Data,
        uti: String,
        tempFileURL: URL? = nil,
        isSensitive: Bool = false
    ) {
        pasteboard.clearContents()
        let primaryType = NSPasteboard.PasteboardType(uti)
        var types: [NSPasteboard.PasteboardType] = [primaryType]
        let tiffFallback: Data? = (uti != NSPasteboard.PasteboardType.tiff.rawValue)
            ? NSImage(data: data)?.tiffRepresentation
            : nil
        if tiffFallback != nil {
            types.append(.tiff)
        }
        if tempFileURL != nil {
            types.append(.fileURL)
        }
        pasteboard.declareTypes(types, owner: nil)
        pasteboard.setData(data, forType: primaryType)
        if let tiffFallback {
            pasteboard.setData(tiffFallback, forType: .tiff)
        }
        if let tempFileURL {
            pasteboard.setString(tempFileURL.absoluteString, forType: .fileURL)
        }
        tagInternal(isSensitive: isSensitive)
    }

    private func tagInternal(isSensitive: Bool) {
        var markerTypes: [NSPasteboard.PasteboardType] = [SandboxPasteDispatcher.internalMarkerType]
        if isSensitive {
            markerTypes.append(SandboxPasteDispatcher.transientMarkerType)
        }
        pasteboard.addTypes(markerTypes, owner: nil)
        pasteboard.setData(Data([1]), forType: SandboxPasteDispatcher.internalMarkerType)
        if isSensitive {
            pasteboard.setData(Data([1]), forType: SandboxPasteDispatcher.transientMarkerType)
        }
    }
}
