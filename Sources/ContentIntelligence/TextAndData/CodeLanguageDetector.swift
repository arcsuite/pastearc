import Foundation

public enum CodeLanguage: String, Codable, Sendable, CaseIterable {
    case swift
    case python
    case javascript
    case json
    case sql
    case html
    case css
    case shell
    case markdown
    case unknown

    public var displayName: String {
        switch self {
        case .swift: "Swift"
        case .python: "Python"
        case .javascript: "JS / TS"
        case .json: "JSON"
        case .sql: "SQL"
        case .html: "HTML / XML"
        case .css: "CSS"
        case .shell: "Shell"
        case .markdown: "Markdown"
        case .unknown: "Plain Text"
        }
    }
}

/// Offline heuristic language detector and SQL/comment formatter.
public enum CodeLanguageDetector {

    public static func detect(in text: String) -> CodeLanguage {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unknown }

        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
           let data = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            return .json
        }

        let upper = trimmed.uppercased()
        if (upper.hasPrefix("SELECT ") || upper.hasPrefix("INSERT ") || upper.hasPrefix("UPDATE ") || upper.hasPrefix("CREATE TABLE")),
           upper.contains("FROM ") || upper.contains("INTO ") || upper.contains("SET ") || upper.contains("TABLE ") {
            return .sql
        }

        if trimmed.contains("import SwiftUI")
            || trimmed.contains("import Foundation")
            || trimmed.contains("import AppKit")
            || (trimmed.contains("struct ") && trimmed.contains(": "))
            || (trimmed.contains("func ") && (trimmed.contains("->") || trimmed.contains("{"))) {
            return .swift
        }
        if trimmed.contains("def ") && trimmed.contains(":") {
            return .python
        }
        if trimmed.contains("const ") || trimmed.contains("function ") || trimmed.contains("=>") {
            return .javascript
        }
        if trimmed.hasPrefix("#!/") || trimmed.hasPrefix("brew ") || trimmed.hasPrefix("git ") || trimmed.hasPrefix("curl ") {
            return .shell
        }
        if trimmed.contains("<div") || trimmed.contains("<html") || trimmed.contains("</") {
            return .html
        }
        if trimmed.contains("{") && trimmed.contains(":") && trimmed.contains(";") && !trimmed.contains("func ") {
            return .css
        }
        if trimmed.hasPrefix("# ") || trimmed.contains("\n## ") || trimmed.contains("```") {
            return .markdown
        }
        return .unknown
    }

    /// Formats a single-line or messy SQL query into clean indented clauses without corrupting quoted string literals.
    public static func formatSQL(_ input: String) -> String {
        let majorClauses = [
            "LEFT JOIN", "RIGHT JOIN", "INNER JOIN", "OUTER JOIN", "GROUP BY", "ORDER BY",
            "SELECT", "FROM", "WHERE", "HAVING", "LIMIT", "OFFSET", "VALUES", "SET", "AND", "OR"
        ]

        // Split into alternating non-quoted segments and verbatim quoted segments ('...' / "...").
        var segments: [(text: String, isQuoted: Bool)] = []
        var buffer = ""
        var quoteChar: Character?
        let chars = Array(input)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if let q = quoteChar {
                buffer.append(ch)
                if ch == q {
                    // SQL doubled-quote escape ('it''s')
                    if i + 1 < chars.count && chars[i + 1] == q {
                        buffer.append(chars[i + 1])
                        i += 2
                        continue
                    }
                    // Backslash escape (\')
                    if i > 0 && chars[i - 1] == "\\" {
                        i += 1
                        continue
                    }
                    segments.append((buffer, true))
                    buffer = ""
                    quoteChar = nil
                }
            } else if ch == "'" || ch == "\"" {
                if !buffer.isEmpty {
                    segments.append((buffer, false))
                    buffer = ""
                }
                quoteChar = ch
                buffer.append(ch)
            } else {
                buffer.append(ch)
            }
            i += 1
        }
        if !buffer.isEmpty {
            segments.append((buffer, quoteChar != nil))
        }

        // Collapse whitespace only in unquoted segments, then break major clauses outside quotes.
        var output = ""
        for seg in segments {
            if seg.isQuoted {
                output.append(seg.text)
            } else {
                let hadLeadingSpace = seg.text.first?.isWhitespace == true
                let hadTrailingSpace = seg.text.last?.isWhitespace == true
                var part = seg.text
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !part.isEmpty {
                    if hadLeadingSpace && !output.isEmpty && !output.hasSuffix(" ") && !output.hasSuffix("\n") {
                        part = " " + part
                    }
                    if hadTrailingSpace {
                        part += " "
                    }
                } else if hadLeadingSpace || hadTrailingSpace {
                    part = " "
                }

                for clause in majorClauses {
                    let pattern = "\\b\(NSRegularExpression.escapedPattern(for: clause))\\b"
                    if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                        let range = NSRange(part.startIndex..., in: part)
                        let replacement = (clause == "AND" || clause == "OR") ? "\n  \(clause)" : "\n\(clause)"
                        part = regex.stringByReplacingMatches(in: part, range: range, withTemplate: replacement)
                    }
                }
                output.append(part)
            }
        }

        // Normalize spaces right before newlines introduced between segments
        let cleaned = output
            .components(separatedBy: .newlines)
            .map { line -> String in
                let trimmedEnd = line.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                return trimmedEnd
            }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: "\n")
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// String-aware comment stripper that removes `/* ... */`, full-line & trailing `// ...`,
    /// and line-leading `# ` / `-- ` comments while preserving string literals, URLs, and preprocessor directives.
    public static func stripComments(from source: String) -> String {
        let chars = Array(source)
        let n = chars.count
        var out = ""
        out.reserveCapacity(n)

        var i = 0
        var quoteChar: Character?
        var atLineStart = true

        while i < n {
            let ch = chars[i]

            if let q = quoteChar {
                out.append(ch)
                if ch == "\\" && i + 1 < n {
                    out.append(chars[i + 1])
                    i += 2
                    continue
                }
                if ch == q {
                    quoteChar = nil
                }
                if ch == "\n" {
                    atLineStart = true
                }
                i += 1
                continue
            }

            // Enter string literal
            if ch == "\"" || ch == "'" || ch == "`" {
                quoteChar = ch
                atLineStart = false
                out.append(ch)
                i += 1
                continue
            }

            // Block comment /* ... */
            if ch == "/" && i + 1 < n && chars[i + 1] == "*" {
                i += 2
                while i + 1 < n && !(chars[i] == "*" && chars[i + 1] == "/") {
                    if chars[i] == "\n" {
                        out.append("\n")
                        atLineStart = true
                    }
                    i += 1
                }
                if i + 1 < n { i += 2 } else { i = n }
                continue
            }

            // Line comment // ... (full-line or trailing inline)
            if ch == "/" && i + 1 < n && chars[i + 1] == "/" {
                while i < n && chars[i] != "\n" {
                    i += 1
                }
                continue
            }

            // Line-leading SQL/Shell/Python comment: `-- ` or `# ` (skip shebang `#!` and `#include`/`#if`/`#define`)
            if atLineStart && ch == "-" && i + 1 < n && chars[i + 1] == "-" {
                while i < n && chars[i] != "\n" {
                    i += 1
                }
                continue
            }
            if atLineStart && ch == "#" && (i + 1 >= n || chars[i + 1] == " " || chars[i + 1] == "\t") {
                while i < n && chars[i] != "\n" {
                    i += 1
                }
                continue
            }

            out.append(ch)
            if ch == "\n" {
                atLineStart = true
            } else if ch != " " && ch != "\t" {
                atLineStart = false
            }
            i += 1
        }

        // Trim trailing whitespace on each line and remove blank lines left solely by stripped comments
        let lines = out.components(separatedBy: .newlines).map { line in
            line.replacingOccurrences(of: "[ \\t]+$", with: "", options: .regularExpression)
        }
        var compacted: [String] = []
        var prevBlank = false
        for line in lines {
            let isBlank = line.isEmpty
            if isBlank && prevBlank { continue }
            compacted.append(line)
            prevBlank = isBlank
        }
        return compacted.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

}
