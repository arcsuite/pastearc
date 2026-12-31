import AppKit
import Foundation
import UniformTypeIdentifiers
import AppCore
import CoreModels
import ContentIntelligence
import PlatformServices

extension AppCoordinator {
    // MARK: - Internal & External Drag Payloads (Dynamic Lazy Providers)

    public static let internalDropTypes: [UTType] = [
        .item, .data, .plainText, .utf8PlainText, .url, .fileURL, .image
    ]

    /// Single Source of Truth for which clips are carried by a drag starting from `item`.
    /// If `item` is part of an active multi-selection (2+ clips), drags the entire ordered selection.
    public func resolvedDragItems(startingFrom item: ClipItem) -> [ClipItem] {
        if selectedClipIDs.contains(item.id) && selectedClipIDs.count > 1 {
            let ordered = orderedSelectedClips()
            if !ordered.isEmpty { return ordered }
        }
        return [item]
    }

    public func beginInternalDrag(_ item: ClipItem) {
        let payload = resolvedDragItems(startingFrom: item)
        if requireTouchIDForSecrets && payload.contains(where: { $0.sensitivity == .sensitiveSecret }) {
            dragSession.begin(items: [])
            return
        }
        dragSession.begin(items: payload)
    }

    public func endInternalDrag() {
        dragSession.end()
    }

    public func peekDraggedClipsForInternalDrop() -> [ClipItem] {
        dragSession.peekForInternalDrop()
    }

    public func peekDraggedClipForInternalDrop() -> ClipItem? {
        peekDraggedClipsForInternalDrop().first
    }

    public func consumeInternalDropItems() -> [ClipItem] {
        dragSession.consumeInternalDrop()
    }

    /// Single Source of Truth for external & internal drag payload generation across all views
    /// (Split List, Grid, and Compact List). Enforces Touch ID on secrets, supports multi-select
    /// batches, and uses Lazy Dynamic `NSItemProvider`s backed by `DynamicDragPayloadRegistry` so Shake-to-Morph
    /// transformations deliver natively on drop without fragile post-drop `⌘Z` replacement.
    public func makeDragItemProvider(for item: ClipItem) -> NSItemProvider {
        let dragged = resolvedDragItems(startingFrom: item)
        if requireTouchIDForSecrets && dragged.contains(where: { $0.sensitivity == .sensitiveSecret }) {
            showTransientFeedback("Unlock with Touch ID before copying or dragging secrets")
            return NSItemProvider()
        }

        let flags = NSEvent.modifierFlags
        let morph: DragMorphModifier = flags.contains(.option)
            ? .optionSmartMorph
            : (flags.contains(.shift) ? .shiftPlainText : .none)

        if dragged.count > 1 {
            if dragged.allSatisfy({ $0.kind == .file || $0.kind == .image }) {
                let existingURLs = materializedURLsForMultiDrag(clips: dragged)
                if !existingURLs.isEmpty {
                    return makeLazyFileItemProvider(initialURLs: existingURLs)
                }
                showTransientFeedback("Selected files or images are unavailable on disk")
                return NSItemProvider()
            }
            let merged = dragged
                .filter { $0.kind != .image && $0.kind != .file }
                .map { DragMorphEngine.morphedText(for: $0, modifier: morph) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            return makeLazyTextItemProvider(initialText: merged)
        }

        if item.kind == .file {
            let allURLs = FileVisualMetadataCache.shared.urls(for: item)
            let existingURLs = allURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existingURLs.isEmpty {
                return makeLazyFileItemProvider(initialURLs: existingURLs)
            }
            if !allURLs.isEmpty {
                showTransientFeedback("Original file no longer exists on disk — dragged path instead")
            }
            return makeLazyTextItemProvider(initialText: item.title ?? item.plainTextPreview)
        }

        if let fileURL = dragFileURL(for: item), FileManager.default.fileExists(atPath: fileURL.path) {
            if item.kind == .image, let initialData = try? Data(contentsOf: fileURL, options: .mappedIfSafe) {
                let initialUTI = item.payloadUTI ?? UTType.png.identifier
                return makeLazyImageItemProvider(initialData: initialData, initialUTI: initialUTI, fallbackURL: fileURL)
            }
            return NSItemProvider(contentsOf: fileURL) ?? makeLazyTextItemProvider(initialText: DragMorphEngine.morphedText(for: item, modifier: morph))
        }
        return makeLazyTextItemProvider(initialText: DragMorphEngine.morphedText(for: item, modifier: morph))
    }

    /// Native AppKit `NSPasteboardItem` builder backed by `DynamicDragPayloadRegistry` for custom
    /// `NSDraggingSession` card drags (supporting both single and multi-select clips, Shake Wheel live morphs,
    /// and internal Pinboard/Sequence `.onDrop` targets).
    public func makeDragPasteboardItems(for item: ClipItem) -> [NSPasteboardItem] {
        let dragged = resolvedDragItems(startingFrom: item)
        if requireTouchIDForSecrets && dragged.contains(where: { $0.sensitivity == .sensitiveSecret }) {
            showTransientFeedback("Unlock with Touch ID before copying or dragging secrets")
            return []
        }

        let flags = NSEvent.modifierFlags
        let morph: DragMorphModifier = flags.contains(.option)
            ? .optionSmartMorph
            : (flags.contains(.shift) ? .shiftPlainText : .none)

        if dragged.count > 1 {
            if dragged.allSatisfy({ $0.kind == .file || $0.kind == .image }) {
                let existingURLs = materializedURLsForMultiDrag(clips: dragged)
                guard !existingURLs.isEmpty else {
                    showTransientFeedback("Selected files or images are unavailable on disk")
                    return []
                }
                return makeLazyFilePasteboardItems(initialURLs: existingURLs)
            }
            let merged = dragged
                .filter { $0.kind != .image && $0.kind != .file }
                .map { DragMorphEngine.morphedText(for: $0, modifier: morph) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            guard !merged.isEmpty else { return [] }
            return [makeLazyTextPasteboardItem(initialText: merged, isURL: false)]
        }

        if item.kind == .file {
            let allURLs = FileVisualMetadataCache.shared.urls(for: item)
            let existingURLs = allURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existingURLs.isEmpty {
                return makeLazyFilePasteboardItems(initialURLs: existingURLs)
            }
            if !allURLs.isEmpty {
                showTransientFeedback("Original file no longer exists on disk — dragged path instead")
            }
            return [makeLazyTextPasteboardItem(initialText: item.title ?? item.plainTextPreview, isURL: false)]
        }

        if let fileURL = dragFileURL(for: item), FileManager.default.fileExists(atPath: fileURL.path) {
            if item.kind == .image, let initialData = try? Data(contentsOf: fileURL, options: .mappedIfSafe) {
                let initialUTI = item.payloadUTI ?? UTType.png.identifier
                return [makeLazyImagePasteboardItem(initialData: initialData, initialUTI: initialUTI)]
            }
        }
        return [makeLazyTextPasteboardItem(initialText: DragMorphEngine.morphedText(for: item, modifier: morph), isURL: item.kind == .url)]
    }

    private func makeLazyFilePasteboardItems(initialURLs: [URL]) -> [NSPasteboardItem] {
        let sessionID = DynamicDragPayloadRegistry.shared.beginSession(initialPayload: .fileURLs(initialURLs))
        activeDragPayloadSessionID = sessionID

        let provider = DynamicDragPasteboardDataProvider { type in
            let registry = DynamicDragPayloadRegistry.shared
            // Never leak the stale unmorphed file while an async Shake Wheel morph is still running on a background thread.
            if Thread.isMainThread && registry.isMorphInFlight(for: sessionID) {
                return nil
            }
            let payload = registry.awaitCurrentPayload(for: sessionID, timeoutSeconds: 4.0)
            let didMorph = registry.hasMorphedOverride(for: sessionID)

            if type == .string {
                if case .text(let liveText) = payload {
                    registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                    return liveText.data(using: .utf8)
                }
                return nil
            }

            let liveURLs: [URL]
            if case .fileURLs(let urls) = payload, !urls.isEmpty {
                if didMorph {
                    registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                }
                liveURLs = urls
            } else if didMorph {
                return nil
            } else {
                liveURLs = initialURLs
            }
            if type == .fileURL {
                return liveURLs.first?.dataRepresentation
            }
            if type.rawValue == "NSFilenamesPboardType" {
                return try? PropertyListSerialization.data(
                    fromPropertyList: liveURLs.map(\.path),
                    format: .xml,
                    options: 0
                )
            }
            return nil
        }

        let pbItem = NSPasteboardItem()
        pbItem.setDataProvider(provider, forTypes: [.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType"), .string])
        if initialURLs.count > 1 {
            var allItems = [pbItem]
            for (offset, extraURL) in initialURLs.dropFirst().enumerated() {
                let extraIndex = offset + 1
                let extraProvider = DynamicDragPasteboardDataProvider { type in
                    guard type == .fileURL else { return nil }
                    let registry = DynamicDragPayloadRegistry.shared
                    if Thread.isMainThread && registry.isMorphInFlight(for: sessionID) {
                        return nil
                    }
                    let payload = registry.awaitCurrentPayload(for: sessionID, timeoutSeconds: 4.0)
                    let didMorph = registry.hasMorphedOverride(for: sessionID)
                    if didMorph {
                        if case .fileURLs(let liveURLs) = payload, liveURLs.indices.contains(extraIndex) {
                            return liveURLs[extraIndex].dataRepresentation
                        }
                        return nil
                    }
                    return extraURL.dataRepresentation
                }
                let extra = NSPasteboardItem()
                extra.setDataProvider(extraProvider, forTypes: [.fileURL])
                allItems.append(extra)
            }
            return allItems
        }
        return [pbItem]
    }

    private func makeLazyTextPasteboardItem(initialText: String, isURL: Bool) -> NSPasteboardItem {
        let sessionID = DynamicDragPayloadRegistry.shared.beginSession(initialPayload: .text(initialText))
        activeDragPayloadSessionID = sessionID

        let provider = DynamicDragPasteboardDataProvider { type in
            let registry = DynamicDragPayloadRegistry.shared
            if Thread.isMainThread && registry.isMorphInFlight(for: sessionID) {
                return nil
            }
            let payload = registry.awaitCurrentPayload(for: sessionID, timeoutSeconds: 4.0)
            let didMorph = registry.hasMorphedOverride(for: sessionID)

            let liveText: String
            if case .text(let t) = payload {
                if didMorph {
                    registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                }
                liveText = t
            } else if didMorph {
                return nil
            } else {
                liveText = initialText
            }
            if type == .string || type == .URL {
                return liveText.data(using: .utf8)
            }
            return nil
        }

        let pbItem = NSPasteboardItem()
        var types: [NSPasteboard.PasteboardType] = [.string]
        if isURL {
            types.append(.URL)
        }
        pbItem.setDataProvider(provider, forTypes: types)
        return pbItem
    }

    private func makeLazyImagePasteboardItem(initialData: Data, initialUTI: String) -> NSPasteboardItem {
        let primaryUTI = initialUTI.isEmpty ? UTType.png.identifier : initialUTI
        let sessionID = DynamicDragPayloadRegistry.shared.beginSession(initialPayload: .imageData(initialData, uti: primaryUTI))
        activeDragPayloadSessionID = sessionID

        let provider = DynamicDragPasteboardDataProvider { type in
            let registry = DynamicDragPayloadRegistry.shared
            if Thread.isMainThread && registry.isMorphInFlight(for: sessionID) {
                return nil
            }
            let payload = registry.awaitCurrentPayload(for: sessionID, timeoutSeconds: 4.0)
            let didMorph = registry.hasMorphedOverride(for: sessionID)

            if type == .string {
                if case .text(let liveText) = payload {
                    registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                    return liveText.data(using: .utf8)
                }
                return nil
            }

            let requestedUTI = type.rawValue
            let liveData: Data
            let liveUTI: String
            if case .imageData(let data, let uti) = payload {
                if didMorph {
                    registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                }
                liveData = data
                liveUTI = uti
            } else if didMorph {
                return nil
            } else {
                liveData = initialData
                liveUTI = primaryUTI
            }
            if liveUTI == requestedUTI {
                return liveData
            }
            let targetFormat: ImageOutputFormat
            switch requestedUTI {
            case UTType.jpeg.identifier: targetFormat = .jpeg
            case UTType.heic.identifier: targetFormat = .heic
            case ImageOutputFormat.avif.uti: targetFormat = .avif
            case UTType.tiff.identifier: targetFormat = .tiff
            case ImageOutputFormat.pdf.uti: targetFormat = .pdf
            default: targetFormat = .png
            }
            if let converted = MediaSquisher.transform(
                data: liveData,
                scaleFactor: 1.0,
                format: targetFormat,
                quality: targetFormat.isLossy ? 0.88 : 1.0,
                crop: .original
            ) {
                return converted.data
            }
            return liveData
        }

        var types: [NSPasteboard.PasteboardType] = [.png, .tiff]
        let primaryType = NSPasteboard.PasteboardType(primaryUTI)
        if !types.contains(primaryType) {
            types.append(primaryType)
        }
        types.append(.string)
        let pbItem = NSPasteboardItem()
        pbItem.setDataProvider(provider, forTypes: types)
        return pbItem
    }

    private func makeLazyFileItemProvider(initialURLs: [URL]) -> NSItemProvider {
        let sessionID = DynamicDragPayloadRegistry.shared.beginSession(initialPayload: .fileURLs(initialURLs))
        activeDragPayloadSessionID = sessionID
        let provider = NSItemProvider()
        provider.suggestedName = initialURLs.first?.lastPathComponent

        let resolveURLs: @Sendable () -> [URL]? = {
            let registry = DynamicDragPayloadRegistry.shared
            let payload = registry.awaitCurrentPayload(for: sessionID, timeoutSeconds: 8.0)
            let didMorph = registry.hasMorphedOverride(for: sessionID)
            if case .fileURLs(let liveURLs) = payload, !liveURLs.isEmpty {
                if didMorph {
                    registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                }
                return liveURLs
            }
            return didMorph ? nil : initialURLs
        }

        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(resolveURLs()?.first?.dataRepresentation, nil)
            return nil
        }
        provider.registerDataRepresentation(forTypeIdentifier: "NSFilenamesPboardType", visibility: .all) { completion in
            guard let urls = resolveURLs() else {
                completion(nil, nil)
                return nil
            }
            let plistData = try? PropertyListSerialization.data(
                fromPropertyList: urls.map(\.path),
                format: .xml,
                options: 0
            )
            completion(plistData, nil)
            return nil
        }
        provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { completion in
            let registry = DynamicDragPayloadRegistry.shared
            if case .text(let liveText) = registry.awaitCurrentPayload(for: sessionID, timeoutSeconds: 8.0) {
                registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                completion(liveText.data(using: .utf8), nil)
            } else {
                completion(nil, nil)
            }
            return nil
        }
        return provider
    }

    private func makeLazyTextItemProvider(initialText: String) -> NSItemProvider {
        let sessionID = DynamicDragPayloadRegistry.shared.beginSession(initialPayload: .text(initialText))
        activeDragPayloadSessionID = sessionID
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { completion in
            let registry = DynamicDragPayloadRegistry.shared
            let payload = registry.awaitCurrentPayload(for: sessionID, timeoutSeconds: 4.0)
            let didMorph = registry.hasMorphedOverride(for: sessionID)
            if case .text(let liveText) = payload {
                if didMorph {
                    registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                }
                completion(liveText.data(using: .utf8), nil)
            } else if didMorph {
                completion(nil, nil)
            } else {
                completion(initialText.data(using: .utf8), nil)
            }
            return nil
        }
        return provider
    }

    private func makeLazyImageItemProvider(initialData: Data, initialUTI: String, fallbackURL: URL) -> NSItemProvider {
        let primaryUTI = initialUTI.isEmpty ? UTType.png.identifier : initialUTI
        let sessionID = DynamicDragPayloadRegistry.shared.beginSession(initialPayload: .imageData(initialData, uti: primaryUTI))
        activeDragPayloadSessionID = sessionID
        let provider = NSItemProvider()
        provider.suggestedName = fallbackURL.lastPathComponent

        // Transcode on-demand if a ShakeWheel morph changed the image format (e.g., JPEG -> Remove BG PNG,
        // or PNG -> HEIC/AVIF/TIFF/JPEG) so target apps NEVER receive mismatched UTI-vs-bytes.
        let resolveBytes: @Sendable (String) -> Data? = { requestedUTI in
            let registry = DynamicDragPayloadRegistry.shared
            let payload = registry.awaitCurrentPayload(for: sessionID, timeoutSeconds: 8.0)
            let didMorph = registry.hasMorphedOverride(for: sessionID)
            let liveData: Data
            let liveUTI: String
            if case .imageData(let data, let uti) = payload {
                if didMorph {
                    registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                }
                liveData = data
                liveUTI = uti
            } else if didMorph {
                return nil
            } else {
                liveData = initialData
                liveUTI = primaryUTI
            }
            if liveUTI == requestedUTI {
                return liveData
            }
            let targetFormat: ImageOutputFormat
            switch requestedUTI {
            case UTType.jpeg.identifier: targetFormat = .jpeg
            case UTType.heic.identifier: targetFormat = .heic
            case ImageOutputFormat.avif.uti: targetFormat = .avif
            case UTType.tiff.identifier: targetFormat = .tiff
            case ImageOutputFormat.pdf.uti: targetFormat = .pdf
            default: targetFormat = .png
            }
            if let converted = MediaSquisher.transform(
                data: liveData,
                scaleFactor: 1.0,
                format: targetFormat,
                quality: targetFormat.isLossy ? 0.88 : 1.0,
                crop: .original
            ) {
                return converted.data
            }
            return liveData
        }

        // Register PNG first so transparent morphs (like Remove Background) preserve alpha by default,
        // followed by TIFF (lossless alpha-preserving macOS fallback) and the original UTI if distinct.
        var registeredUTIs: [String] = [UTType.png.identifier, UTType.tiff.identifier]
        if !registeredUTIs.contains(primaryUTI) {
            registeredUTIs.append(primaryUTI)
        }
        for uti in registeredUTIs {
            provider.registerDataRepresentation(forTypeIdentifier: uti, visibility: .all) { completion in
                completion(resolveBytes(uti), nil)
                return nil
            }
        }
        provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { completion in
            let registry = DynamicDragPayloadRegistry.shared
            if case .text(let liveText) = registry.awaitCurrentPayload(for: sessionID, timeoutSeconds: 8.0) {
                registry.markMorphedPayloadDeliveredNatively(for: sessionID)
                completion(liveText.data(using: .utf8), nil)
            } else {
                completion(nil, nil)
            }
            return nil
        }
        return provider
    }
}

/// Lazy AppKit pasteboard data provider backed by `DynamicDragPayloadRegistry` for native `NSDraggingSession` drags.
private final class DynamicDragPasteboardDataProvider: NSObject, NSPasteboardItemDataProvider {
    private let resolver: (NSPasteboard.PasteboardType) -> Data?

    init(resolver: @escaping (NSPasteboard.PasteboardType) -> Data?) {
        self.resolver = resolver
        super.init()
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let data = resolver(type) {
            item.setData(data, forType: type)
        }
    }
}
