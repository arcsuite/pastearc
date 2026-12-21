import Foundation
import CoreModels

/// Pure, unit-testable result of a deterministic Shake Wheel transformation.
public struct RadialTransformOutcome: Equatable, Sendable {
    public let text: String?
    public let feedbackLabel: String
    public let isError: Bool

    public init(text: String?, feedbackLabel: String, isError: Bool = false) {
        self.text = text
        self.feedbackLabel = feedbackLabel
        self.isError = isError
    }
}

/// Modular, SRP transformation engine for Shake-to-Morph Radial Wheel actions.
/// Keeps all deterministic URL, Code, Color, Text, and File-string transforms decoupled from `AppCoordinator`
/// so they are fast, composable, and 100% unit-testable.
public enum RadialActionEngine {

    // MARK: - URL Transforms

    public static func transformURL(
        action: RadialMorphAction,
        rawText: String,
        title: String? = nil,
        analyzer: any ContentAnalyzing = DefaultContentAnalyzer()
    ) -> RadialTransformOutcome? {
        let raw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch action {
        case .urlStripTrackers:
            let cleaned = analyzer.apply(.stripURLTrackers, to: raw)
            return RadialTransformOutcome(
                text: cleaned,
                feedbackLabel: cleaned == raw ? "URL Already Clean (Copied)" : "Copied Clean URL"
            )
        case .urlMarkdownLink:
            let cleanedHost = cleanHost(from: raw) ?? "Link"
            let linkTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? title!
                : cleanedHost
            return RadialTransformOutcome(
                text: "[\(linkTitle)](\(raw))",
                feedbackLabel: "Copied Markdown Link"
            )
        case .urlHTMLLink:
            let cleanedHost = cleanHost(from: raw) ?? "Link"
            let linkTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? title!
                : cleanedHost
            let safeHref = raw.replacingOccurrences(of: "\"", with: "&quot;")
            let safeTitle = linkTitle
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            return RadialTransformOutcome(
                text: "<a href=\"\(safeHref)\">\(safeTitle)</a>",
                feedbackLabel: "Copied HTML Link"
            )
        case .urlDecode:
            if let decoded = raw.removingPercentEncoding {
                return RadialTransformOutcome(
                    text: decoded,
                    feedbackLabel: decoded == raw ? "URL Already Decoded (Copied)" : "Copied Decoded URL"
                )
            }
            return RadialTransformOutcome(text: raw, feedbackLabel: "Copied URL")
        case .urlCopyQueryParams:
            guard let comps = URLComponents(string: raw), let queryItems = comps.queryItems, !queryItems.isEmpty else {
                return RadialTransformOutcome(text: nil, feedbackLabel: "No query parameters found in URL", isError: true)
            }
            var grouped: [String: [String]] = [:]
            for qi in queryItems {
                grouped[qi.name, default: []].append(qi.value ?? "")
            }
            var dict: [String: Any] = [:]
            for (key, vals) in grouped {
                dict[key] = vals.count == 1 ? vals[0] : vals
            }
            if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
               let json = String(data: data, encoding: .utf8) {
                return RadialTransformOutcome(
                    text: json,
                    feedbackLabel: "Copied \(queryItems.count) Query Params (JSON)"
                )
            }
            return RadialTransformOutcome(text: nil, feedbackLabel: "Could not serialize query params", isError: true)
        case .urlCopyDomain:
            if let host = cleanHost(from: raw) {
                return RadialTransformOutcome(text: host, feedbackLabel: "Copied Domain (\(host))")
            }
            return RadialTransformOutcome(text: raw, feedbackLabel: "Copied URL")
        default:
            return nil
        }
    }

    // MARK: - Code Transforms

    public static func transformCode(
        action: RadialMorphAction,
        rawText: String,
        analyzer: any ContentAnalyzing = DefaultContentAnalyzer()
    ) -> RadialTransformOutcome? {
        switch action {
        case .codeFormatJSON:
            if let data = rawText.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: pretty, encoding: .utf8) {
                return RadialTransformOutcome(text: str, feedbackLabel: "Copied Pretty-Printed JSON")
            }
            return RadialTransformOutcome(text: nil, feedbackLabel: "Not valid JSON", isError: true)
        case .codeMinifyJSON:
            if let data = rawText.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let mini = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
               let str = String(data: mini, encoding: .utf8) {
                return RadialTransformOutcome(text: str, feedbackLabel: "Copied Minified JSON")
            }
            return RadialTransformOutcome(text: nil, feedbackLabel: "Not valid JSON", isError: true)
        case .codeFormatSQL:
            guard looksLikeSQL(rawText) else {
                return RadialTransformOutcome(text: nil, feedbackLabel: "Not a SQL query", isError: true)
            }
            return RadialTransformOutcome(
                text: analyzer.apply(.formatSQL, to: rawText),
                feedbackLabel: "Copied Formatted SQL"
            )
        case .codeMarkdownFence:
            let detected = CodeLanguageDetector.detect(in: rawText)
            let langTag = detected == .unknown ? "" : detected.rawValue
            let fence = safeMarkdownFence(for: rawText)
            let fenced = "\(fence)\(langTag)\n\(rawText)\n\(fence)"
            let label = langTag.isEmpty ? "Copied Markdown Code Block" : "Copied \(fence)\(langTag) Code Block"
            return RadialTransformOutcome(text: fenced, feedbackLabel: label)
        case .codeBase64Encode:
            let encoded = Data(rawText.utf8).base64EncodedString()
            return RadialTransformOutcome(text: encoded, feedbackLabel: "Copied Base64 Encoded")
        case .codeBase64Decode:
            let cleaned = rawText
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: "")
                .replacingOccurrences(of: "\r", with: "")
            if let decodedData = Data(base64Encoded: cleaned),
               let decodedText = String(data: decodedData, encoding: .utf8) {
                return RadialTransformOutcome(text: decodedText, feedbackLabel: "Copied Decoded UTF-8")
            }
            return RadialTransformOutcome(text: nil, feedbackLabel: "Not valid Base64 UTF-8 text", isError: true)
        case .codeEscapeString:
            if let data = try? JSONSerialization.data(withJSONObject: [rawText], options: []),
               let arr = String(data: data, encoding: .utf8),
               arr.count >= 2 {
                let literal = String(arr.dropFirst().dropLast())
                return RadialTransformOutcome(text: literal, feedbackLabel: "Copied Escaped String Literal")
            }
            return RadialTransformOutcome(text: nil, feedbackLabel: "Could not escape string", isError: true)
        case .codeStripComments:
            return RadialTransformOutcome(
                text: CodeLanguageDetector.stripComments(from: rawText),
                feedbackLabel: "Copied Without Comments"
            )
        default:
            return nil
        }
    }

    // MARK: - Color Transforms

    public static func transformColor(
        action: RadialMorphAction,
        rawText: String,
        analyzer: any ContentAnalyzing = DefaultContentAnalyzer()
    ) -> RadialTransformOutcome? {
        switch action {
        case .colorHEX, .colorOKLCH, .colorRGB, .colorHSL, .colorSwiftUI, .colorCSS, .colorTailwind:
            guard let c = analyzer.detectColor(in: rawText) else {
                return RadialTransformOutcome(text: nil, feedbackLabel: "Unrecognized color format", isError: true)
            }
            switch action {
            case .colorHEX:
                return RadialTransformOutcome(text: c.hexString, feedbackLabel: "Copied HEX (\(c.hexString))")
            case .colorOKLCH:
                return RadialTransformOutcome(text: c.oklchString, feedbackLabel: "Copied OKLCH")
            case .colorRGB:
                return RadialTransformOutcome(text: c.rgbString, feedbackLabel: "Copied RGB")
            case .colorHSL:
                return RadialTransformOutcome(text: c.hslString, feedbackLabel: "Copied HSL (\(c.hslString))")
            case .colorSwiftUI:
                let snippet = c.alpha < 0.999
                    ? String(format: "Color(red: %.3f, green: %.3f, blue: %.3f, opacity: %.2f)", c.red, c.green, c.blue, c.alpha)
                    : String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", c.red, c.green, c.blue)
                return RadialTransformOutcome(text: snippet, feedbackLabel: "Copied SwiftUI Color")
            case .colorCSS:
                return RadialTransformOutcome(text: "--accent-color: \(c.hexString);", feedbackLabel: "Copied CSS Variable")
            case .colorTailwind:
                return RadialTransformOutcome(text: "bg-[\(c.hexString)]", feedbackLabel: "Copied Tailwind (\(c.hexString))")
            default:
                return nil
            }
        default:
            return nil
        }
    }

    // MARK: - Text Transforms

    public static func transformText(
        action: RadialMorphAction,
        rawText: String,
        htmlSource: String? = nil,
        analyzer: any ContentAnalyzing = DefaultContentAnalyzer()
    ) -> RadialTransformOutcome? {
        switch action {
        case .textUppercase:
            return RadialTransformOutcome(text: analyzer.apply(.uppercase, to: rawText), feedbackLabel: "Copied UPPERCASE")
        case .textLowercase:
            return RadialTransformOutcome(text: analyzer.apply(.lowercase, to: rawText), feedbackLabel: "Copied lowercase")
        case .textTitleCase:
            return RadialTransformOutcome(text: analyzer.apply(.titleCase, to: rawText), feedbackLabel: "Copied Title Case")
        case .textTrimWhitespace:
            return RadialTransformOutcome(text: analyzer.apply(.trimWhitespace, to: rawText), feedbackLabel: "Trimmed Whitespace")
        case .textSingleLine:
            let collapsed = rawText
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return RadialTransformOutcome(text: collapsed, feedbackLabel: "Collapsed to Single Line")
        case .textBulletList:
            let lines = rawText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .map { line -> String in
                    if line.hasPrefix("- ") || line.hasPrefix("• ") || line.hasPrefix("* ") {
                        return line
                    }
                    return "- \(line)"
                }
            return RadialTransformOutcome(
                text: lines.joined(separator: "\n"),
                feedbackLabel: "Copied \(lines.count) Bullet Points"
            )
        case .textSortLines:
            var seen = Set<String>()
            let uniqueSorted = rawText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            return RadialTransformOutcome(
                text: uniqueSorted.joined(separator: "\n"),
                feedbackLabel: "Sorted \(uniqueSorted.count) Unique Lines"
            )
        case .textRedactPII:
            return RadialTransformOutcome(text: analyzer.apply(.redactPII, to: rawText), feedbackLabel: "Redacted PII & Copied")
        case .textCSVToMarkdown:
            if let md = TabularConverter.delimitedToMarkdown(rawText) {
                return RadialTransformOutcome(text: md, feedbackLabel: "Converted to Markdown Table")
            }
            if let html = htmlSource, let md = TabularConverter.htmlToMarkdown(html) {
                return RadialTransformOutcome(text: md, feedbackLabel: "Converted Rich Text to Markdown")
            }
            if rawText.contains("<") && rawText.contains(">"), let md = TabularConverter.htmlToMarkdown(rawText) {
                return RadialTransformOutcome(text: md, feedbackLabel: "Converted HTML to Markdown")
            }
            return RadialTransformOutcome(text: nil, feedbackLabel: "Not CSV / TSV / HTML tabular content", isError: true)
        case .textWordCount:
            let report = analyzer.inspect(rawText)
            return RadialTransformOutcome(
                text: nil,
                feedbackLabel: "\(report.wordCount) words · \(report.characterCount) chars · \(report.lineCount) lines"
            )
        default:
            return nil
        }
    }

    // MARK: - Helpers

    public static func cleanHost(from rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let directHost = URL(string: trimmed)?.host
        let fallbackHost: String? = (directHost == nil && !trimmed.contains("://") && trimmed.contains("."))
            ? URL(string: "https://\(trimmed)")?.host
            : nil
        guard let host = directHost ?? fallbackHost, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func looksLikeSQL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let pattern = "\\b(SELECT|INSERT\\s+INTO|UPDATE|DELETE\\s+FROM|CREATE\\s+(TABLE|VIEW|INDEX)|ALTER\\s+TABLE|DROP\\s+(TABLE|VIEW)|WITH\\s+[A-Za-z_]|MERGE\\s+INTO)\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return true
        }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return regex.firstMatch(in: trimmed, options: [], range: range) != nil
    }

    public static func shellEscapedPath(_ path: String) -> String {
        if path.rangeOfCharacter(from: CharacterSet(charactersIn: " \t\n\"'\\$`!*?()[]{}<>|;&")) == nil {
            return path
        }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func safeMarkdownFence(for text: String) -> String {
        var maxRun = 0
        var currentRun = 0
        for ch in text {
            if ch == "`" {
                currentRun += 1
                if currentRun > maxRun { maxRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        return String(repeating: "`", count: max(3, maxRun + 1))
    }

    /// Computes total byte size for a list of files and/or folders (with a safe traversal cap for huge directories).
    public static func computeTotalSizeBytes(for urls: [URL], maxEnumeratedFiles: Int = 10_000) -> (bytes: Int64, hasDirectory: Bool, capped: Bool) {
        let fm = FileManager.default
        var totalBytes: Int64 = 0
        var hasDirectory = false
        var capped = false
        var visited = 0

        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey]) else {
                continue
            }
            if vals.isDirectory == true {
                hasDirectory = true
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let childURL as URL in enumerator {
                        visited += 1
                        if visited > maxEnumeratedFiles {
                            capped = true
                            break
                        }
                        if let childVals = try? childURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey]),
                           childVals.isRegularFile == true {
                            totalBytes += Int64(childVals.fileSize ?? childVals.totalFileAllocatedSize ?? 0)
                        }
                    }
                }
            } else {
                totalBytes += Int64(vals.fileSize ?? vals.totalFileAllocatedSize ?? 0)
            }
        }
        return (totalBytes, hasDirectory, capped)
    }
}
