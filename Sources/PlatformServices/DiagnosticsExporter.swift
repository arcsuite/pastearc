import Darwin
import Foundation

/// Privacy-first, 100% offline diagnostic & crash-report bundle generator for PasteArc.
/// Strictly NEVER exports clipboard items, previews, file paths outside PasteArc's DB metadata,
/// or any personal/sensitive content.
public enum DiagnosticsExporter {

    public struct SystemSnapshot: Codable, Sendable, Equatable {
        public let generatedAtISO8601: String
        public let appVersion: String
        public let appBuild: String
        public let macOSVersion: String
        public let architecture: String
        public let physicalMemoryGB: Double
        public let activeProcessorCount: Int
        public let processMaxResidentMB: Double
        public let databaseSizeBytes: Int64?
        public let walSizeBytes: Int64?
        public let recentResilienceEvents: [String]
        public let detectedCrashReportFilenames: [String]

        public init(
            generatedAtISO8601: String,
            appVersion: String,
            appBuild: String,
            macOSVersion: String,
            architecture: String,
            physicalMemoryGB: Double,
            activeProcessorCount: Int,
            processMaxResidentMB: Double,
            databaseSizeBytes: Int64?,
            walSizeBytes: Int64?,
            recentResilienceEvents: [String],
            detectedCrashReportFilenames: [String]
        ) {
            self.generatedAtISO8601 = generatedAtISO8601
            self.appVersion = appVersion
            self.appBuild = appBuild
            self.macOSVersion = macOSVersion
            self.architecture = architecture
            self.physicalMemoryGB = physicalMemoryGB
            self.activeProcessorCount = activeProcessorCount
            self.processMaxResidentMB = processMaxResidentMB
            self.databaseSizeBytes = databaseSizeBytes
            self.walSizeBytes = walSizeBytes
            self.recentResilienceEvents = recentResilienceEvents
            self.detectedCrashReportFilenames = detectedCrashReportFilenames
        }
    }

    /// Captures a sanitized, zero-PII engineering snapshot of the running PasteArc environment.
    public static func captureSnapshot(
        databaseURL: URL? = nil,
        resilienceEvents: [String] = [],
        crashReportsDirectory: URL? = nil
    ) -> SystemSnapshot {
        let info = ProcessInfo.processInfo
        let bundle = Bundle.main
        let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"

        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif

        let physGB = (Double(info.physicalMemory) / (1024.0 * 1024.0 * 1024.0) * 10.0).rounded() / 10.0
        let rssMB = currentMaxResidentMB()

        let dbBytes: Int64? = databaseURL.flatMap { fileSizeBytes(at: $0) }
        let walBytes: Int64? = databaseURL.flatMap { url in
            fileSizeBytes(at: URL(fileURLWithPath: url.path + "-wal"))
        }

        let diagDir = crashReportsDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        let crashFiles = listRecentPasteArcCrashReports(in: diagDir, limit: 5)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        return SystemSnapshot(
            generatedAtISO8601: formatter.string(from: Date()),
            appVersion: version,
            appBuild: build,
            macOSVersion: info.operatingSystemVersionString,
            architecture: arch,
            physicalMemoryGB: physGB,
            activeProcessorCount: info.activeProcessorCount,
            processMaxResidentMB: rssMB,
            databaseSizeBytes: dbBytes,
            walSizeBytes: walBytes,
            recentResilienceEvents: Array(resilienceEvents.suffix(30)),
            detectedCrashReportFilenames: crashFiles
        )
    }

    /// Writes a pretty-printed JSON diagnostics report to `destinationURL`.
    @discardableResult
    public static func writeReport(
        to destinationURL: URL,
        databaseURL: URL? = nil,
        resilienceEvents: [String] = [],
        crashReportsDirectory: URL? = nil
    ) throws -> SystemSnapshot {
        let snapshot = captureSnapshot(
            databaseURL: databaseURL,
            resilienceEvents: resilienceEvents,
            crashReportsDirectory: crashReportsDirectory
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: destinationURL, options: [.atomic])
        return snapshot
    }

    private static func currentMaxResidentMB() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return -1 }
        return ((Double(usage.ru_maxrss) / (1024.0 * 1024.0)) * 10.0).rounded() / 10.0
    }

    private static func fileSizeBytes(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber else {
            return nil
        }
        return num.int64Value
    }

    private static func listRecentPasteArcCrashReports(in directory: URL, limit: Int) -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return entries
            .filter { url in
                let name = url.lastPathComponent
                let ext = url.pathExtension.lowercased()
                return name.hasPrefix("PasteArc") && (ext == "ips" || ext == "crash")
            }
            .sorted { lhs, rhs in
                let ld = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rd = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return ld > rd
            }
            .prefix(limit)
            .map(\.lastPathComponent)
    }
}
