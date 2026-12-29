import AppKit
import Foundation
import UniformTypeIdentifiers
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices
import StorageEngine

/// Single Authoritative Action Commit Gateway separating:
/// - **Replay** of an existing history clip (`PasteboardCoordinator.shared.write...`, no re-capture)
/// - **Generation** of a brand-new derived asset (stored durably in `blobStore` + `store`,
///   written to `NSPasteboard` with `com.pastearc.internal` to prevent echo duplicates,
///   and surfaced immediately in PasteArc's clipboard history list).
extension AppCoordinator {

    /// Marks an async transform/intelligence action as running on a specific clip so preview UI can show progress.
    public func beginTransform(for clipID: UUID) {
        transformInProgressIDs.insert(clipID)
    }

    /// Clears the running transform state for a clip once the action finishes or fails.
    public func endTransform(for clipID: UUID) {
        transformInProgressIDs.remove(clipID)
    }

    /// Atomically persists a newly generated image (background removal, QR PNG, resize, convert, crop)
    /// into `blobStore` + SQLite `store`, copies it with multi-representation compatibility (`.tiff` + `.fileURL`),
    /// plays copy feedback, and refreshes the visible clipboard list so the result appears immediately.
    @discardableResult
    public func commitGeneratedImage(
        _ data: Data,
        uti: String,
        title: String,
        tempFileURL: URL?,
        sourceItem: ClipItem?,
        feedback: String,
        plainTextPreview: String? = nil,
        shouldReload: Bool = true
    ) async -> ClipItem? {
        // Always write to the system pasteboard immediately with full macOS compatibility.
        PasteboardCoordinator.shared.writeImageData(data, uti: uti, tempFileURL: tempFileURL)
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)

        var storedBlobRef: String?
        if let blobStore {
            do {
                storedBlobRef = try await blobStore.store(data)
            } catch {
                await LocalDiagnosticLogger.shared.log(
                    "Storage",
                    "Failed to persist generated image blob (\(title)): \(error.localizedDescription)"
                )
            }
        }

        let resolvedHash = "gen-\(UUID().uuidString)"
        let savedClip = ClipItem(
            contentHash: resolvedHash,
            kind: .image,
            title: title,
            plainTextPreview: plainTextPreview ?? title,
            sourceBundleID: Bundle.main.bundleIdentifier,
            sourceAppName: sourceItem?.sourceAppName ?? "PasteArc",
            pinboardID: selectedPinboardID,
            blobReference: storedBlobRef,
            payloadUTI: uti,
            payloadByteSize: data.count,
            fileURLStrings: storedBlobRef != nil ? [] : (tempFileURL.map { [$0.absoluteString] } ?? [])
        )

        var didPersist = false
        if storedBlobRef != nil {
            didPersist = await performStorageMutation("save generated image (\(title))", showErrorBanner: false) {
                try await self.store.save(savedClip)
            }
        }

        if didPersist && shouldReload {
            let wasAtFront = (selectedIndex == 0 && timeMachineMinutesBack == 0 && searchText.isEmpty && !showRecentlyDeleted)
            await reloadItems(resetToStart: wasAtFront, animateScroll: true)
            triggerCaptureAmbientPulse(for: savedClip)
        } else if !didPersist {
            showTransientFeedback("\(feedback) (not saved to history)")
            return nil
        }

        showTransientFeedback(feedback)
        return savedClip
    }

    /// Commits a newly generated file URL (PDF export, ZIP, converted doc/video/audio) to clipboard
    /// and records it in history when it isn't a secret.
    @discardableResult
    public func commitGeneratedFileURL(
        _ url: URL,
        byteSize: Int,
        sourceItem: ClipItem?,
        feedback: String
    ) async -> ClipItem? {
        PasteboardCoordinator.shared.writeFileURLs([url])
        FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)

        let savedClip = ClipItem(
            contentHash: "gen-file-\(UUID().uuidString)",
            kind: .file,
            title: url.lastPathComponent,
            plainTextPreview: url.lastPathComponent,
            sourceBundleID: Bundle.main.bundleIdentifier,
            sourceAppName: sourceItem?.sourceAppName ?? "PasteArc",
            pinboardID: selectedPinboardID,
            payloadByteSize: byteSize,
            fileURLStrings: [url.absoluteString]
        )

        let didPersist = await performStorageMutation("save generated file (\(url.lastPathComponent))", showErrorBanner: false) {
            try await self.store.save(savedClip)
        }
        if didPersist {
            let wasAtFront = (selectedIndex == 0 && timeMachineMinutesBack == 0 && searchText.isEmpty && !showRecentlyDeleted)
            await reloadItems(resetToStart: wasAtFront, animateScroll: true)
        }
        showTransientFeedback(feedback)
        return didPersist ? savedClip : nil
    }
}
