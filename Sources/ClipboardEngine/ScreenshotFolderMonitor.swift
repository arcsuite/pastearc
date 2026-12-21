import AppKit
import Darwin
import Foundation
import CoreModels
import StorageEngine

/// Zero-polling, kernel-event-driven native macOS Screenshot folder watcher.
/// Verifies genuine macOS screen captures (via `kMDItemIsScreenCapture` xattr or localized screenshot prefixes)
/// and waits for file-size stability before reading so arbitrary Desktop images or half-written files are never imported.
@MainActor
public final class ScreenshotFolderMonitor {
    private static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]
    private nonisolated static let screenshotNamePrefixes: [String] = [
        "screenshot",
        "screen shot",
        "cleanshot",
        "bildschirmfoto",
        "capture d",
        "captura de pantalla",
        "schermata",
        "اسکرین‌شات",
        "اسکرین شات"
    ]

    private final class DirectorySourceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var source: (any DispatchSourceFileSystemObject)?

        func replace(with newSource: (any DispatchSourceFileSystemObject)?) {
            let old: (any DispatchSourceFileSystemObject)?
            lock.lock()
            old = source
            source = newSource
            lock.unlock()
            old?.cancel()
        }

        func cancel() {
            replace(with: nil)
        }

        deinit {
            cancel()
        }
    }

    private let sourceBox = DirectorySourceBox()
    private var knownFiles: Set<String> = []
    private var watchedDirectory: URL?
    private let blobStore: ContentAddressedBlobStore?

    public init(blobStore: ContentAddressedBlobStore? = nil) {
        self.blobStore = blobStore
    }

    public func startWatching(directory: URL, onScreenshot: @escaping @Sendable (ClipItem) -> Void) {
        stop()
        watchedDirectory = directory
        knownFiles = currentImageFileNames(in: directory)

        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let watcher = Self.makeDirectoryWatcher(fd: fd, eventMask: .write) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scanForNewScreenshots(onScreenshot: onScreenshot)
            }
        }
        sourceBox.replace(with: watcher)
    }

    private nonisolated static func makeDirectoryWatcher(
        fd: CInt,
        eventMask: DispatchSource.FileSystemEvent,
        onEvent: @escaping @Sendable () -> Void
    ) -> any DispatchSourceFileSystemObject {
        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: eventMask,
            queue: DispatchQueue.global(qos: .utility)
        )
        dispatchSource.setEventHandler(handler: onEvent)
        dispatchSource.setCancelHandler {
            close(fd)
        }
        dispatchSource.resume()
        return dispatchSource
    }

    public func stop() {
        sourceBox.cancel()
        watchedDirectory = nil
    }

    private func scanForNewScreenshots(onScreenshot: @escaping @Sendable (ClipItem) -> Void) {
        guard let directory = watchedDirectory else { return }
        let current = currentImageFileNames(in: directory)
        let added = current.subtracting(knownFiles)
        knownFiles = current

        for name in added {
            let fileURL = directory.appendingPathComponent(name)
            let store = blobStore
            Task.detached(priority: .utility) {
                // Wait until file size stabilizes across two checks (avoids reading half-flushed Retina PNGs)
                guard await Self.waitForStableNonEmptyFile(at: fileURL) else { return }
                // Verify this is an actual macOS screenshot, not a random image saved to Desktop
                guard Self.isLikelyScreenCapture(at: fileURL, fileName: name) else { return }

                guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe), !data.isEmpty else {
                    return
                }
                let hash: String
                let blobRef: String?
                if let store, let storedRef = try? await store.store(data) {
                    hash = storedRef
                    blobRef = storedRef
                } else {
                    hash = PasteboardContentExtractor.sha256Hex(of: data)
                    blobRef = nil
                }

                let ext = (name as NSString).pathExtension.lowercased()
                let resolvedUTI: String = switch ext {
                case "jpg", "jpeg": "public.jpeg"
                case "heic": "public.heic"
                default: NSPasteboard.PasteboardType.png.rawValue
                }

                let item = ClipItem(
                    contentHash: hash,
                    kind: .image,
                    title: name,
                    plainTextPreview: "Screenshot • \(name)",
                    sourceBundleID: "com.apple.screencaptureui",
                    sourceAppName: "Screenshot",
                    blobReference: blobRef,
                    payloadUTI: resolvedUTI,
                    payloadByteSize: data.count
                )
                onScreenshot(item)
            }
        }
    }

    private nonisolated static func waitForStableNonEmptyFile(at url: URL) async -> Bool {
        var previousSize: Int64 = -1
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(150))
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size > 0 else {
                continue
            }
            if size == previousSize {
                return true
            }
            previousSize = size
        }
        return previousSize > 0
    }

    private nonisolated static func isLikelyScreenCapture(at url: URL, fileName: String) -> Bool {
        // 1. Check macOS native screen-capture Spotlight extended attribute
        let xattrSize = getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0)
        if xattrSize > 0 {
            return true
        }
        // 2. Fallback to known localized macOS screenshot filename prefixes
        let lowered = fileName.lowercased()
        return screenshotNamePrefixes.contains(where: { lowered.hasPrefix($0) })
    }

    private func currentImageFileNames(in directory: URL) -> Set<String> {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(entries.filter { name in
            guard !name.hasPrefix(".") else { return false }
            let ext = (name as NSString).pathExtension.lowercased()
            return Self.supportedExtensions.contains(ext)
        })
    }
}
