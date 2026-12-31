import AppKit
import Foundation
import AppCore
import CoreModels
import StorageEngine

/// Native macOS Share Sheet (`NSSharingServicePicker`) helper for AirDrop, Messages, Mail, Notes, and Reminders.
@MainActor
public enum NativeShareHelper {
    public static func share(_ item: ClipItem, blobStore: ContentAddressedBlobStore?) {
        let shareableItems = resolveShareItems(for: item, blobStore: blobStore)
        guard !shareableItems.isEmpty else { return }

        let mouseInScreen = NSEvent.mouseLocation
        guard let targetWindow = PasteArcWindowRegistry.shared.interactiveWindow(containing: mouseInScreen)
            ?? NSApp.keyWindow
            ?? NSApp.windows.first(where: { $0.isVisible && !$0.ignoresMouseEvents && $0.contentView != nil }),
              let contentView = targetWindow.contentView else {
            return
        }

        let mouseInWindow = targetWindow.convertPoint(fromScreen: mouseInScreen)
        let mouseInView = contentView.convert(mouseInWindow, from: nil)
        let anchorRect = NSRect(
            x: min(max(mouseInView.x, 16), max(16, contentView.bounds.width - 16)),
            y: min(max(mouseInView.y, 16), max(16, contentView.bounds.height - 16)),
            width: 1,
            height: 1
        )

        let picker = NSSharingServicePicker(items: shareableItems)
        picker.show(relativeTo: anchorRect, of: contentView, preferredEdge: .minY)
    }

    private static func resolveShareItems(for item: ClipItem, blobStore: ContentAddressedBlobStore?) -> [Any] {
        if item.kind == .file {
            let existing = item.fileURLStrings
                .compactMap { URL(string: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty { return existing }
        }

        if item.kind == .image, let blobRef = item.blobReference, let blobStore,
           let url = blobStore.safeBlobURL(for: blobRef),
           FileManager.default.fileExists(atPath: url.path) {
            return [url]
        }

        if item.kind == .url,
           let url = URL(string: item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return [url]
        }

        if !item.plainTextPreview.isEmpty {
            return [item.plainTextPreview]
        }
        return []
    }
}
