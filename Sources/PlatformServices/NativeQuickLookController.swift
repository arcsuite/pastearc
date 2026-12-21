import AppKit
import Foundation
import QuickLookUI
import CoreModels
import StorageEngine

/// Native macOS Quick Look (`QLPreviewPanel`) controller for PasteArc.
/// Supports multi-page PDFs, videos, audio, Keynote/Pages/Word docs, 3D USDZ models, images, and text/code clips
/// with zero extra RAM overhead.
@MainActor
public final class NativeQuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = NativeQuickLookController()

    private var previewURLs: [URL] = []
    private var temporaryPreviewURL: URL?
    private var currentItemID: UUID?
    private var panelCloseObserver: (any NSObjectProtocol)?

    public var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    public func togglePreview(for item: ClipItem, blobStore: ContentAddressedBlobStore?) {
        if isVisible && currentItemID == item.id {
            close()
            return
        }
        showPreview(for: item, blobStore: blobStore)
    }

    public func showPreview(for item: ClipItem, blobStore: ContentAddressedBlobStore?) {
        cleanupTempFile()
        let urls = resolvePreviewURLs(for: item, blobStore: blobStore)
        guard !urls.isEmpty else { return }

        currentItemID = item.id
        previewURLs = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        installCloseObserverIfNeeded(for: panel)
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    public func closeIfPreviewing(anyOf ids: Set<UUID>) {
        guard let currentItemID, ids.contains(currentItemID) else { return }
        close()
    }

    public func close() {
        if QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared().orderOut(nil)
        }
        currentItemID = nil
        cleanupTempFile()
    }

    private func installCloseObserverIfNeeded(for panel: QLPreviewPanel) {
        guard panelCloseObserver == nil else { return }
        panelCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.currentItemID = nil
                self?.cleanupTempFile()
            }
        }
    }

    private func resolvePreviewURLs(for item: ClipItem, blobStore: ContentAddressedBlobStore?) -> [URL] {
        // 1. Real files on disk (PDF, video, audio, Keynote, USDZ, images, etc.)
        if item.kind == .file {
            let existing = item.fileURLStrings
                .compactMap { URL(string: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty { return existing }
        }

        // 2. Stored image blob (strictly validated against rootDirectory)
        if item.kind == .image, let blobRef = item.blobReference, let blobStore,
           let url = blobStore.safeBlobURL(for: blobRef),
           FileManager.default.fileExists(atPath: url.path) {
            return [url]
        }

        // 3. Text / Code / URL / Rich Text -> write ephemeral preview file in temp directory
        guard item.sensitivity != .sensitiveSecret else { return [] }
        let ext: String = switch item.kind {
        case .code: "txt"
        case .url: "txt"
        default: "txt"
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasteArc-QuickLook-\(item.id.uuidString.prefix(8)).\(ext)")
        if (try? item.plainTextPreview.write(to: tempURL, atomically: true, encoding: .utf8)) != nil {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            temporaryPreviewURL = tempURL
            return [tempURL]
        }
        return []
    }

    private func cleanupTempFile() {
        if let temp = temporaryPreviewURL {
            try? FileManager.default.removeItem(at: temp)
            temporaryPreviewURL = nil
        }
    }

    // MARK: - QLPreviewPanelDataSource

    public nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { previewURLs.count }
    }

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url: URL? = MainActor.assumeIsolated {
            guard previewURLs.indices.contains(index) else { return nil }
            return previewURLs[index]
        }
        return url.map { $0 as NSURL }
    }
}
