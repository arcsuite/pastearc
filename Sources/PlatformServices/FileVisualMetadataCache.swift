import AppKit
import Foundation
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers
import ContentIntelligence
import CoreModels
import DesignSystem
import PrivacyShield

/// Semantic file visual categories with restrained, Apple-native accent colors.
public enum FileVisualCategory: String, Sendable, Equatable {
    case application
    case pdf
    case spreadsheet
    case document
    case presentation
    case code
    case image
    case audio
    case video
    case archive
    case folder
    case generic

    public var displayLabel: String {
        switch self {
        case .application: "Application"
        case .pdf: "PDF Document"
        case .spreadsheet: "Spreadsheet"
        case .document: "Document"
        case .presentation: "Presentation"
        case .code: "Source Code"
        case .image: "Image File"
        case .audio: "Audio"
        case .video: "Video"
        case .archive: "Archive"
        case .folder: "Folder"
        case .generic: "File"
        }
    }

    public var defaultAccentRGB: (r: Double, g: Double, b: Double) {
        switch self {
        case .application: (0.20, 0.52, 0.96)   // Overridden dynamically by app icon dominant color
        case .pdf: (0.89, 0.25, 0.24)           // Calm Crimson
        case .spreadsheet: (0.16, 0.65, 0.36)   // Emerald
        case .document: (0.18, 0.50, 0.94)      // Azure Blue
        case .presentation: (0.94, 0.52, 0.14)  // Warm Amber
        case .code: (0.37, 0.36, 0.86)          // Indigo
        case .image: (0.66, 0.33, 0.86)         // Soft Purple
        case .audio: (0.92, 0.28, 0.50)         // Rose Pink
        case .video: (0.58, 0.34, 0.88)         // Violet
        case .archive: (0.48, 0.51, 0.58)       // Graphite Slate
        case .folder: (0.22, 0.62, 0.95)        // Finder Sky Blue
        case .generic: (0.52, 0.54, 0.58)       // Neutral Gray
        }
    }

    public var supportsQuickLookThumbnail: Bool {
        switch self {
        case .pdf, .image, .video, .presentation, .document:
            return true
        case .application, .spreadsheet, .code, .audio, .archive, .folder, .generic:
            return false
        }
    }
}

/// Rich, cached visual metadata for a single local file URL.
@MainActor
public struct FileVisualMetadata {
    public let url: URL
    public let displayName: String
    public let extensionBadge: String
    public let parentFolderName: String
    public let exists: Bool
    public let isDirectory: Bool
    public let isApplication: Bool
    public let category: FileVisualCategory
    public let accentRGB: (r: Double, g: Double, b: Double)
    public let sizeText: String?
    public let byteSize: Int64?
    public let folderItemCount: Int?
    public let appVersion: String?
    public let modifiedDate: Date?
    public let systemIcon: NSImage
    public let quickLookThumbnail: NSImage?
    public let miniPreviewLines: [String]
    public let csvHeaders: [String]
    public let csvSampleRow: [String]
    public let isEnriched: Bool

    public var accentColor: Color {
        Color(red: accentRGB.r, green: accentRGB.g, blue: accentRGB.b)
    }

    public var compactMetaLine: String {
        var parts: [String] = []
        if !exists {
            parts.append("Missing")
        } else if isApplication {
            if let v = appVersion, !v.isEmpty {
                parts.append("v\(v)")
            } else {
                parts.append("App")
            }
        } else if isDirectory, let count = folderItemCount {
            parts.append("\(count) \(count == 1 ? "item" : "items")")
        } else if let sizeText {
            parts.append(sizeText)
        }
        if !parentFolderName.isEmpty {
            parts.append(parentFolderName)
        }
        return parts.joined(separator: " · ")
    }
}

/// Summary for a `.file` ClipItem (handles both single-file and multi-file copies).
@MainActor
public struct FileClipVisualSummary {
    public let urls: [URL]
    public let primary: FileVisualMetadata
    public let secondaryIcons: [NSImage]
    public let totalCount: Int
    public let missingCount: Int

    public var isMultiFile: Bool { totalCount > 1 }

    public var titleLine: String {
        if isMultiFile {
            return "\(primary.displayName) +\(totalCount - 1)"
        }
        return primary.displayName
    }

    public var subtitleMeta: String {
        if isMultiFile {
            let folder = primary.parentFolderName
            return folder.isEmpty ? "\(totalCount) items" : "\(totalCount) items · \(folder)"
        }
        return primary.compactMetaLine
    }
}

private struct FileAsyncProbeResult: Sendable {
    let exists: Bool
    let isDirectory: Bool
    let byteSize: Int64?
    let folderItemCount: Int?
    let appVersion: String?
    let modifiedDate: Date?
    let dominantAccentRGB: (r: Double, g: Double, b: Double)?
    let quickLookCGImage: CGImage?
    let miniPreviewLines: [String]
    let csvHeaders: [String]
    let csvSampleRow: [String]
}

/// Per-path observable cell so async enrichment invalidates ONLY the single card displaying that path,
/// eliminating grid-wide SwiftUI re-renders.
@MainActor
@Observable
private final class FileMetadataCell {
    var metadata: FileVisualMetadata
    init(_ metadata: FileVisualMetadata) {
        self.metadata = metadata
    }
}

/// Zero-stutter, zero-main-thread-I/O, memory-bounded, per-cell reactive cache for macOS File Clip presentation.
/// Immediately serves pure-UTType icons + semantic accents on Frame 0 (zero `FileManager` syscalls on `@MainActor`),
/// then asynchronously enriches with QuickLook thumbnails, real file icons, `.app` dominant colors,
/// folder item counts, file sizes, and lightweight CSV/text mini-previews.
@MainActor
public final class FileVisualMetadataCache {
    public static let shared = FileVisualMetadataCache()

    private var cells: [String: FileMetadataCell] = [:]
    private var inFlightPaths = Set<String>()
    private var insertionOrder: [String] = []
    private let maxEntries = 120

    private init() {}

    public func evictAll() {
        cells.removeAll()
        insertionOrder.removeAll()
        inFlightPaths.removeAll()
    }

    /// Trims cached file metadata (and QuickLook thumbnails) down to the `count` most recently accessed paths.
    public func trim(keepingRecent count: Int = 20) {
        let clamped = max(0, count)
        guard insertionOrder.count > clamped else { return }
        let removeCount = insertionOrder.count - clamped
        let victims = insertionOrder.prefix(removeCount)
        for key in victims {
            cells.removeValue(forKey: key)
        }
        insertionOrder.removeFirst(removeCount)
    }

    public func urls(for item: ClipItem) -> [URL] {
        item.fileURLStrings.compactMap { raw in
            if let url = URL(string: raw), url.isFileURL {
                return url
            }
            if raw.hasPrefix("/") {
                return URL(fileURLWithPath: raw)
            }
            return nil
        }
    }

    public func summary(for item: ClipItem) -> FileClipVisualSummary? {
        let fileURLs = urls(for: item)
        guard let first = fileURLs.first else { return nil }

        let primary = metadata(for: first)
        var secondary: [NSImage] = []
        var missingCount = primary.exists ? 0 : 1

        if fileURLs.count > 1 {
            for extraURL in fileURLs.dropFirst().prefix(2) {
                let extraMeta = metadata(for: extraURL)
                secondary.append(extraMeta.systemIcon)
                if !extraMeta.exists {
                    missingCount += 1
                }
            }
        }

        return FileClipVisualSummary(
            urls: fileURLs,
            primary: primary,
            secondaryIcons: secondary,
            totalCount: fileURLs.count,
            missingCount: missingCount
        )
    }

    public func metadata(for url: URL) -> FileVisualMetadata {
        let path = url.path
        if let cell = cells[path] {
            let current = cell.metadata
            if !current.isEnriched && !inFlightPaths.contains(path) {
                enqueueEnrichment(for: current)
            }
            return current
        }

        let fast = buildFastMetadata(for: url)
        let cell = store(fast, forKey: path)
        enqueueEnrichment(for: fast)
        return cell.metadata
    }

    @discardableResult
    private func store(_ meta: FileVisualMetadata, forKey key: String) -> FileMetadataCell {
        if let existing = cells[key] {
            existing.metadata = meta
            return existing
        }
        insertionOrder.append(key)
        if insertionOrder.count > maxEntries {
            let oldest = insertionOrder.removeFirst()
            cells.removeValue(forKey: oldest)
        }
        let cell = FileMetadataCell(meta)
        cells[key] = cell
        return cell
    }

    /// Pure in-memory Frame-0 metadata with ZERO `FileManager` or disk syscalls on `@MainActor`.
    private func buildFastMetadata(for url: URL) -> FileVisualMetadata {
        let ext = url.pathExtension.lowercased()
        let isApp = (ext == "app")
        let utType = UTType(filenameExtension: ext)
        let category = Self.classify(url: url, ext: ext, utType: utType, isDirectoryHint: false)

        let rawName = url.lastPathComponent
        let displayName: String = if isApp && rawName.lowercased().hasSuffix(".app") {
            String(rawName.dropLast(4))
        } else {
            rawName.isEmpty ? url.path : rawName
        }

        let badge: String = {
            if isApp { return "APP" }
            if !ext.isEmpty { return String(ext.uppercased().prefix(6)) }
            if category == .folder { return "FOLDER" }
            return "FILE"
        }()

        let parentName: String = {
            let parent = url.deletingLastPathComponent().lastPathComponent
            if parent.isEmpty || parent == "/" { return "" }
            return parent
        }()

        // Pure UTType icon lookup (in-memory, zero disk I/O); real file/bundle icon loads off-main in `enqueueEnrichment`
        let icon: NSImage = {
            if isApp { return NSWorkspace.shared.icon(for: .applicationBundle) }
            if let utType { return NSWorkspace.shared.icon(for: utType) }
            if ext.isEmpty { return NSWorkspace.shared.icon(for: .folder) }
            return NSWorkspace.shared.icon(for: .data)
        }()

        return FileVisualMetadata(
            url: url,
            displayName: displayName,
            extensionBadge: badge,
            parentFolderName: parentName,
            exists: true,
            isDirectory: category == .folder,
            isApplication: isApp,
            category: category,
            accentRGB: category.defaultAccentRGB,
            sizeText: nil,
            byteSize: nil,
            folderItemCount: nil,
            appVersion: nil,
            modifiedDate: nil,
            systemIcon: icon,
            quickLookThumbnail: nil,
            miniPreviewLines: [],
            csvHeaders: [],
            csvSampleRow: [],
            isEnriched: false
        )
    }

    private func enqueueEnrichment(for base: FileVisualMetadata) {
        let path = base.url.path
        guard !inFlightPaths.contains(path) else { return }
        inFlightPaths.insert(path)

        let url = base.url
        let isApp = base.isApplication

        Task.detached(priority: .userInitiated) {
            let appIconCGImage: CGImage? = isApp
                ? NSWorkspace.shared.icon(forFile: path).cgImage(forProposedRect: nil, context: nil, hints: nil)
                : nil

            let probe = await Self.probeFileOffMain(
                url: url,
                isApp: isApp,
                appIconCGImage: appIconCGImage
            )

            await MainActor.run {
                let cache = FileVisualMetadataCache.shared
                cache.inFlightPaths.remove(path)

                let ext = url.pathExtension.lowercased()
                let utType = UTType(filenameExtension: ext)
                let finalCategory = Self.classify(
                    url: url,
                    ext: ext,
                    utType: utType,
                    isDirectoryHint: probe.isDirectory
                )

                let finalBadge: String = {
                    if isApp { return "APP" }
                    if probe.isDirectory && ext.isEmpty { return "FOLDER" }
                    if !ext.isEmpty { return String(ext.uppercased().prefix(6)) }
                    return "FILE"
                }()

                let finalAccent = probe.dominantAccentRGB ?? finalCategory.defaultAccentRGB

                let qlImage: NSImage? = probe.quickLookCGImage.map { cg in
                    NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2.0, height: CGFloat(cg.height) / 2.0))
                }

                let sizeText: String? = probe.byteSize.map {
                    ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                }

                let freshIcon: NSImage = {
                    if probe.exists {
                        return NSWorkspace.shared.icon(forFile: path)
                    }
                    if let utType {
                        return NSWorkspace.shared.icon(for: utType)
                    }
                    return base.systemIcon
                }()

                let enriched = FileVisualMetadata(
                    url: url,
                    displayName: base.displayName,
                    extensionBadge: finalBadge,
                    parentFolderName: base.parentFolderName,
                    exists: probe.exists,
                    isDirectory: probe.isDirectory,
                    isApplication: isApp,
                    category: finalCategory,
                    accentRGB: finalAccent,
                    sizeText: sizeText,
                    byteSize: probe.byteSize,
                    folderItemCount: probe.folderItemCount,
                    appVersion: probe.appVersion,
                    modifiedDate: probe.modifiedDate,
                    systemIcon: freshIcon,
                    quickLookThumbnail: qlImage,
                    miniPreviewLines: probe.miniPreviewLines,
                    csvHeaders: probe.csvHeaders,
                    csvSampleRow: probe.csvSampleRow,
                    isEnriched: true
                )

                cache.store(enriched, forKey: path)
            }
        }
    }

    private nonisolated static func classify(
        url: URL,
        ext: String,
        utType: UTType?,
        isDirectoryHint: Bool
    ) -> FileVisualCategory {
        if ext == "app" || utType?.conforms(to: .applicationBundle) == true || utType?.conforms(to: .application) == true {
            return .application
        }
        if isDirectoryHint && ext.isEmpty {
            return .folder
        }
        if ext == "pdf" || utType?.conforms(to: .pdf) == true {
            return .pdf
        }
        let spreadsheetExts: Set<String> = ["csv", "tsv", "xlsx", "xls", "numbers", "ods"]
        if spreadsheetExts.contains(ext)
            || utType?.conforms(to: .spreadsheet) == true
            || utType?.conforms(to: .commaSeparatedText) == true
            || utType?.conforms(to: .tabSeparatedText) == true {
            return .spreadsheet
        }
        let presentationExts: Set<String> = ["key", "pptx", "ppt", "odp"]
        if presentationExts.contains(ext) || utType?.conforms(to: .presentation) == true {
            return .presentation
        }
        let codeExts: Set<String> = [
            "swift", "py", "ts", "tsx", "js", "jsx", "json", "yaml", "yml",
            "xml", "html", "css", "scss", "sh", "zsh", "sql", "rs", "go",
            "c", "cpp", "h", "hpp", "m", "mm", "java", "kt", "rb", "php", "toml"
        ]
        if codeExts.contains(ext)
            || utType?.conforms(to: .sourceCode) == true
            || utType?.conforms(to: .json) == true
            || utType?.conforms(to: .xml) == true {
            return .code
        }
        let docExts: Set<String> = ["doc", "docx", "pages", "rtf", "rtfd", "txt", "md", "markdown", "tex", "epub"]
        if docExts.contains(ext) || utType?.conforms(to: .text) == true || utType?.conforms(to: .rtf) == true {
            return .document
        }
        if utType?.conforms(to: .image) == true {
            return .image
        }
        if utType?.conforms(to: .movie) == true || utType?.conforms(to: .video) == true {
            return .video
        }
        if utType?.conforms(to: .audio) == true {
            return .audio
        }
        let archiveExts: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso"]
        if archiveExts.contains(ext) || utType?.conforms(to: .archive) == true || utType?.conforms(to: .diskImage) == true {
            return .archive
        }
        if isDirectoryHint || utType?.conforms(to: .folder) == true {
            return .folder
        }
        return .generic
    }

    private nonisolated static func probeFileOffMain(
        url: URL,
        isApp: Bool,
        appIconCGImage: CGImage?
    ) async -> FileAsyncProbeResult {
        let fm = FileManager.default
        var isDirObj: ObjCBool = false
        let exists = fm.fileExists(atPath: url.path, isDirectory: &isDirObj)
        let isDirectory = exists && isDirObj.boolValue && !isApp

        guard exists else {
            return FileAsyncProbeResult(
                exists: false,
                isDirectory: false,
                byteSize: nil,
                folderItemCount: nil,
                appVersion: nil,
                modifiedDate: nil,
                dominantAccentRGB: nil,
                quickLookCGImage: nil,
                miniPreviewLines: [],
                csvHeaders: [],
                csvSampleRow: []
            )
        }

        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let byteSize: Int64? = (!isDirectory && !isApp) ? (attrs?[.size] as? NSNumber)?.int64Value : nil
        let modifiedDate = attrs?[.modificationDate] as? Date

        // Folder item count (fast shallow enumeration, skipping hidden dotfiles)
        var folderItemCount: Int?
        if isDirectory {
            if let contents = try? fm.contentsOfDirectory(atPath: url.path) {
                folderItemCount = contents.filter { !$0.hasPrefix(".") }.count
            }
        }

        // App bundle version + dominant icon color
        var appVersion: String?
        var dominantRGB: (r: Double, g: Double, b: Double)?
        if isApp {
            if let bundle = Bundle(url: url) {
                appVersion = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String)
                    ?? (bundle.infoDictionary?["CFBundleVersion"] as? String)
            }
            if let cg = appIconCGImage {
                let swatches = ImageColorExtractor.extractDominantColors(from: cg, maxColors: 5)
                if let vivid = pickCalmVividColor(from: swatches) {
                    dominantRGB = vivid
                }
            }
        }

        let ext = url.pathExtension.lowercased()
        let utType = UTType(filenameExtension: ext)
        let category = classify(url: url, ext: ext, utType: utType, isDirectoryHint: isDirectory)

        // QuickLook thumbnail for PDFs, images, videos, presentations, and documents
        var qlCGImage: CGImage?
        if category.supportsQuickLookThumbnail {
            qlCGImage = await generateQuickLookCGImage(for: url)
        }

        // Lightweight text / CSV mini-preview (reads at most 2 KB, skips large/binary/credential files)
        var miniLines: [String] = []
        var csvHeaders: [String] = []
        var csvSampleRow: [String] = []
        let textReadableExts: Set<String> = [
            "csv", "tsv", "txt", "md", "markdown", "json", "yaml", "yml", "xml",
            "swift", "py", "ts", "tsx", "js", "jsx", "html", "css", "sh", "sql",
            "rs", "go", "c", "cpp", "h", "rb", "toml", "log"
        ]
        if !isDirectory, !isApp, !isSensitiveFileForAutoPreview(url: url), textReadableExts.contains(ext), (byteSize ?? 0) <= 2_000_000 {
            let preview = readMiniTextPreview(from: url, ext: ext)
            miniLines = preview.lines
            csvHeaders = preview.csvHeaders
            csvSampleRow = preview.csvSampleRow
        }

        return FileAsyncProbeResult(
            exists: true,
            isDirectory: isDirectory,
            byteSize: byteSize,
            folderItemCount: folderItemCount,
            appVersion: appVersion,
            modifiedDate: modifiedDate,
            dominantAccentRGB: dominantRGB,
            quickLookCGImage: qlCGImage,
            miniPreviewLines: miniLines,
            csvHeaders: csvHeaders,
            csvSampleRow: csvSampleRow
        )
    }

    private nonisolated static func pickCalmVividColor(from swatches: [ColorValue]) -> (r: Double, g: Double, b: Double)? {
        for swatch in swatches {
            let maxC = max(swatch.red, swatch.green, swatch.blue)
            let minC = min(swatch.red, swatch.green, swatch.blue)
            let delta = maxC - minC
            let saturation = maxC > 0 ? (delta / maxC) : 0
            // Skip near-white, near-black, or pure neutral gray so the accent feels intentional
            if saturation >= 0.22 && maxC >= 0.24 && minC <= 0.84 {
                return (swatch.red, swatch.green, swatch.blue)
            }
        }
        return nil
    }

    private nonisolated static func generateQuickLookCGImage(for url: URL) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 240, height: 180),
            scale: 2.0,
            representationTypes: .thumbnail
        )
        do {
            let rep = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            return rep.cgImage
        } catch {
            return nil
        }
    }

    /// Returns true for credential/secret files (e.g. `.env`, `.pem`, `.key`, `.npmrc`, `id_rsa`)
    /// whose contents must NEVER be auto-previewed in clipboard cards or the Inspector.
    public nonisolated static func isSensitiveFileForAutoPreview(url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        if ext == "env" || name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env") {
            return true
        }
        let sensitiveExts: Set<String> = ["pem", "key", "p12", "pfx", "jks", "keystore", "kdbx", "netrc", "npmrc", "pypirc"]
        if sensitiveExts.contains(ext) {
            return true
        }
        let sensitiveNames: Set<String> = [".npmrc", ".netrc", ".pypirc", ".pgpass", "id_rsa", "id_ed25519", "id_ecdsa", "credentials", "secrets.json", "secrets.yaml", "secrets.yml"]
        if sensitiveNames.contains(name) || name.hasPrefix("id_rsa.") || name.hasPrefix("id_ed25519.") {
            return true
        }
        return false
    }

    private nonisolated static func readMiniTextPreview(
        from url: URL,
        ext: String
    ) -> (lines: [String], csvHeaders: [String], csvSampleRow: [String]) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ([], [], [])
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 2048), !data.isEmpty else {
            return ([], [], [])
        }
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        text = text.replacingOccurrences(of: "\u{FFFD}", with: "")

        // Suppress auto-preview if the snippet contains detected credentials/tokens
        if SecretPatternDetector().detectSecretReason(in: text) != nil {
            return ([], [], [])
        }

        let rawLines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if ext == "csv" || ext == "tsv" {
            let delimiter: Character = (ext == "tsv") ? "\t" : ","
            let headers = rawLines.first.map { splitDelimitedRow($0, delimiter: delimiter) } ?? []
            let sample = rawLines.dropFirst().first.map { splitDelimitedRow($0, delimiter: delimiter) } ?? []
            return (Array(rawLines.prefix(3)), Array(headers.prefix(4)), Array(sample.prefix(4)))
        }

        return (Array(rawLines.prefix(3)), [], [])
    }

    private nonisolated static func splitDelimitedRow(_ line: String, delimiter: Character) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == delimiter && !inQuotes {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        result.append(current.trimmingCharacters(in: .whitespaces))
        return result.filter { !$0.isEmpty }
    }
}
