import AppKit
import Foundation

/// True 0%-idle-CPU kernel-event-driven self-relaunch watcher for Direct Distribution builds.
/// Uses `DispatchSourceFileSystemObject` on `Contents/MacOS` instead of a polling Timer.
@MainActor
public final class AutoRelaunchWatcher {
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
    private let initialModDate: Date?
    private let initialInode: UInt64?
    private let bundleURL: URL
    private let executablePath: String
    private var isRelaunching: Bool = false

    public init() {
        self.bundleURL = Bundle.main.bundleURL
        self.executablePath = Bundle.main.executableURL?.path ?? ""
        let attrs = try? FileManager.default.attributesOfItem(atPath: executablePath)
        self.initialModDate = attrs?[.modificationDate] as? Date
        self.initialInode = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    public func start() {
        guard bundleURL.pathExtension == "app", !executablePath.isEmpty else { return }
        stop()

        let watchDir = URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
        let fd = open(watchDir, O_EVTONLY)
        guard fd >= 0 else { return }

        let watcher = Self.makeDirectoryWatcher(
            fd: fd,
            eventMask: [.write, .rename, .delete]
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.checkForUpdatedBinary()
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
    }

    private func checkForUpdatedBinary(retryAttempt: Int = 0) {
        guard !isRelaunching else { return }
        guard FileManager.default.fileExists(atPath: executablePath),
              let attrs = try? FileManager.default.attributesOfItem(atPath: executablePath) else {
            // `bundle_app.sh` removes and recreates the `.app` bundle directory before copying the new binary.
            // Retry briefly so we still catch the newly installed executable after `rm -rf` + `cp` + `codesign`.
            if retryAttempt < 6 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(700))
                    self?.checkForUpdatedBinary(retryAttempt: retryAttempt + 1)
                }
            }
            return
        }
        let currentModDate = attrs[.modificationDate] as? Date
        let currentInode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value

        let modChanged = (currentModDate != nil && initialModDate != nil && currentModDate! > initialModDate!.addingTimeInterval(1.0))
        let inodeChanged = (currentInode != nil && initialInode != nil && currentInode != initialInode)

        guard modChanged || inodeChanged else {
            if retryAttempt < 4 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(700))
                    self?.checkForUpdatedBinary(retryAttempt: retryAttempt + 1)
                }
            }
            return
        }

        isRelaunching = true
        stop()

        let appURL = self.bundleURL
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.activates = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
                if error == nil {
                    DispatchQueue.main.async {
                        NSApplication.shared.terminate(nil)
                    }
                }
            }
        }
    }
}
