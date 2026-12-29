import Foundation

/// 100% Offline, rolling local diagnostic logger for PasteArc.
/// Stores at most `maxEntries` sanitized operational lines on disk (zero network, zero clip contents, zero secrets).
public actor LocalDiagnosticLogger {
    public static let shared = LocalDiagnosticLogger()

    private final class URLBox: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL

        init(_ url: URL) {
            self.url = url
        }

        func get() -> URL {
            lock.lock()
            defer { lock.unlock() }
            return url
        }

        func set(_ newURL: URL) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard newURL.path != url.path else { return false }
            url = newURL
            return true
        }
    }

    private let logURLBox: URLBox
    public nonisolated var logURL: URL { logURLBox.get() }
    private let maxEntries: Int
    private var entries: [String] = []
    private var isLoaded: Bool = false
    private let timestampFormatter = ISO8601DateFormatter()

    public init(logURL: URL? = nil, maxEntries: Int = 200) {
        let initialURL: URL
        if let logURL {
            initialURL = logURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            initialURL = appSupport
                .appendingPathComponent("PasteArc", isDirectory: true)
                .appendingPathComponent("diagnostics.log", isDirectory: false)
        }
        self.logURLBox = URLBox(initialURL)
        self.maxEntries = max(10, maxEntries)
    }

    /// Re-points the diagnostic log file to `<directory>/diagnostics.log` when the active storage root changes.
    public func setBaseDirectory(_ directory: URL) {
        let newURL = directory.standardizedFileURL.appendingPathComponent("diagnostics.log", isDirectory: false)
        guard logURLBox.set(newURL) else { return }
        entries.removeAll()
        isLoaded = false
    }

    public func log(_ category: String, _ message: String) {
        loadIfNeeded()
        let timestamp = timestampFormatter.string(from: Date())
        let cleanCategory = category.replacingOccurrences(of: "\n", with: " ")
        let cleanMessage = message.replacingOccurrences(of: "\n", with: " ")
        entries.append("[\(timestamp)] [\(cleanCategory)] \(cleanMessage)")
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        persist()
    }

    public func recentEntries() -> [String] {
        loadIfNeeded()
        return entries
    }

    public func clear() {
        entries.removeAll()
        isLoaded = true
        try? FileManager.default.removeItem(at: logURLBox.get())
    }

    private func loadIfNeeded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let data = try? Data(contentsOf: logURLBox.get()),
              let content = String(data: data, encoding: .utf8) else {
            return
        }
        let lines = content.components(separatedBy: .newlines).filter { !$0.isEmpty }
        entries = Array(lines.suffix(maxEntries))
    }

    private func persist() {
        let targetURL = logURLBox.get()
        let dir = targetURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let payload = entries.joined(separator: "\n") + "\n"
        try? payload.data(using: .utf8)?.write(to: targetURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
    }
}
