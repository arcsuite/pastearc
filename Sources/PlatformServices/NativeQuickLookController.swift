import AppKit
import Foundation
import QuickLookUI
import AppCore
import CoreModels
import StorageEngine

/// Native macOS Quick Look (`QLPreviewPanel`) controller for PasteArc.
/// Supports multi-page PDFs, videos, audio, Keynote/Pages/Word docs, 3D USDZ models, images, and text/code clips
/// with zero extra RAM overhead. Always elevates cleanly above PasteArc's `.statusBar` / `.popUpMenu` floating panels.
@MainActor
public final class NativeQuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = NativeQuickLookController()

    private var previewURLs: [URL] = []
    private var temporaryPreviewURL: URL?
    private var currentItemID: UUID?
    private var panelCloseObserver: (any NSObjectProtocol)?
    private var hideInScreenSharing: Bool = false

    public var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    public func updateScreenSharingProtection(_ hide: Bool) {
        hideInScreenSharing = hide
        if QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared().sharingType = hide ? .none : .readOnly
        }
    }

    public func togglePreview(for item: ClipItem, blobStore: ContentAddressedBlobStore?, hideInScreenSharing: Bool? = nil) {
        if let hideInScreenSharing {
            self.hideInScreenSharing = hideInScreenSharing
        }
        if isVisible && currentItemID == item.id {
            close()
            return
        }
        showPreview(for: item, blobStore: blobStore, hideInScreenSharing: hideInScreenSharing)
    }

    private static let maxQuickLookTextBytes = 10_000_000 // 10 MB cap for offloaded text preview

    public func showPreview(for item: ClipItem, blobStore: ContentAddressedBlobStore?, hideInScreenSharing: Bool? = nil) {
        if let hideInScreenSharing {
            self.hideInScreenSharing = hideInScreenSharing
        }
        cleanupTempFile()
        Self.pruneStaleTempFiles()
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

        // Elevate strictly above Main Stage (.statusBar), Menu Bar (.statusBar), and Revolver (.popUpMenu)
        // across all Spaces & Full-Screen apps, and re-assert level after makeKeyAndOrderFront
        // because QuickLookUI can reset QLPreviewPanel's window level back to .normal during activation.
        let targetLevel = PasteArcWindowRegistry.shared.elevateAuxiliaryWindow(
            panel,
            role: .transientOverlay,
            hideInScreenSharing: self.hideInScreenSharing,
            activateApp: true
        )
        panel.makeKeyAndOrderFront(nil)
        panel.level = targetLevel
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak panel] in
            guard let panel, panel.isVisible else { return }
            if panel.level.rawValue < targetLevel.rawValue {
                panel.level = targetLevel
            }
            panel.orderFrontRegardless()
        }
    }

    public func closeIfPreviewing(anyOf ids: Set<UUID>) {
        guard let currentItemID, ids.contains(currentItemID) else { return }
        close()
    }

    public func close() {
        if QLPreviewPanel.sharedPreviewPanelExists() {
            let panel = QLPreviewPanel.shared()
            panel?.orderOut(nil)
        }
        currentItemID = nil
        cleanupTempFile()
    }

    /// Removes orphaned `PasteArc-QuickLook-*` temp files left behind by prior sessions or crashes.
    public static func pruneStaleTempFiles(olderThanSeconds: TimeInterval = 3600) {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
        guard let entries = try? fm.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-max(0, olderThanSeconds))
        for url in entries where url.lastPathComponent.hasPrefix("PasteArc-QuickLook-") {
            if olderThanSeconds <= 0 {
                try? fm.removeItem(at: url)
                continue
            }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// Resolves full preview text for an item, loading offloaded UTF-8 text blobs when present.
    public static func resolvePreviewText(for item: ClipItem, blobStore: ContentAddressedBlobStore?) -> String {
        if item.payloadUTI == "public.utf8-plain-text",
           let blobRef = item.blobReference,
           let blobStore,
           let url = blobStore.safeBlobURL(for: blobRef),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           data.count <= maxQuickLookTextBytes,
           let fullText = String(data: data, encoding: .utf8),
           !fullText.isEmpty {
            return fullText
        }
        return item.plainTextPreview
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
        let fullText = Self.resolvePreviewText(for: item, blobStore: blobStore)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasteArc-QuickLook-\(item.id.uuidString.prefix(8)).txt")
        if (try? fullText.write(to: tempURL, atomically: true, encoding: .utf8)) != nil {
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
