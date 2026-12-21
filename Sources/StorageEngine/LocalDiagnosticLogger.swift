import Foundation

/// 100% Offline, rolling local diagnostic logger for PasteArc.
/// Stores at most `maxEntries` sanitized operational lines on disk (zero network, zero clip contents, zero secrets).
public actor LocalDiagnosticLogger {
    public static let shared = LocalDiagnosticLogger()

    public nonisolated let logURL: URL
    private let maxEntries: Int
    private var entries: [String] = []
    private var isLoaded: Bool = false
    private let timestampFormatter = ISO8601DateFormatter()

    public init(logURL: URL? = nil, maxEntries: Int = 200) {
        if let logURL {
            self.logURL = logURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.logURL = appSupport
                .appendingPathComponent("PasteArc", isDirectory: true)
                .appendingPathComponent("diagnostics.log", isDirectory: false)
        }
        self.maxEntries = max(10, maxEntries)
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
        try? FileManager.default.removeItem(at: logURL)
    }

    private func loadIfNeeded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let data = try? Data(contentsOf: logURL),
              let content = String(data: data, encoding: .utf8) else {
            return
        }
        let lines = content.components(separatedBy: .newlines).filter { !$0.isEmpty }
        entries = Array(lines.suffix(maxEntries))
    }

    private func persist() {
        let dir = logURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let payload = entries.joined(separator: "\n") + "\n"
        try? payload.data(using: .utf8)?.write(to: logURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
    }
}
