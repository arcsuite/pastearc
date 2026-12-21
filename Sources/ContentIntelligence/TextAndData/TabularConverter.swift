import Foundation

/// Offline CSV / TSV <-> Markdown table converter.
public enum TabularConverter {
    /// Detects if text looks like a multi-row CSV or TSV dataset.
    public static func looksTabular(_ input: String) -> Bool {
        let lines = input.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2 else { return false }
        let delimiter = detectDelimiter(in: lines[0])
        guard let delimiter else { return false }
        let headerCols = parseRow(lines[0], delimiter: delimiter).count
        let secondCols = parseRow(lines[1], delimiter: delimiter).count
        return headerCols >= 2 && headerCols == secondCols
    }

    /// Converts CSV or TSV text into a clean GitHub-flavored Markdown table.
    public static func delimitedToMarkdown(_ input: String) -> String? {
        let lines = input.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2, let delimiter = detectDelimiter(in: lines[0]) else { return nil }

        let rows = lines.map { parseRow($0, delimiter: delimiter) }
        let colCount = rows.map(\.count).max() ?? 0
        guard colCount >= 2 else { return nil }

        func formatRow(_ cells: [String]) -> String {
            let padded = (0..<colCount).map { idx -> String in
                let value = idx < cells.count ? cells[idx] : ""
                return value.replacingOccurrences(of: "|", with: "\\|")
            }
            return "| " + padded.joined(separator: " | ") + " |"
        }

        let header = formatRow(rows[0])
        let separator = "| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |"
        let body = rows.dropFirst().map(formatRow)

        return ([header, separator] + body).joined(separator: "\n")
    }

    private static func detectDelimiter(in firstLine: String) -> Character? {
        if firstLine.contains("\t") { return "\t" }
        if firstLine.contains(",") { return "," }
        if firstLine.contains(";") { return ";" }
        return nil
    }

    /// Lightweight offline HTML -> Markdown converter for Rich Text / HTML clips.
    /// Converts headings (`h1`–`h6`), bold, italic, links, inline code, code blocks, lists, and paragraphs cleanly.
    public static func htmlToMarkdown(_ html: String) -> String? {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("<"), trimmed.contains(">") else { return nil }

        var md = trimmed
        // Strip script/style blocks completely
        md = replaceRegex(md, pattern: "<(script|style)[^>]*>[\\s\\S]*?</\\1>", template: "")
        // Headings h1-h6
        for level in 1...6 {
            let hashes = String(repeating: "#", count: level)
            md = replaceRegex(md, pattern: "<h\(level)[^>]*>([\\s\\S]*?)</h\(level)>", template: "\n\n\(hashes) $1\n\n")
        }
        // Links <a href="...">text</a>
        md = replaceRegex(md, pattern: "<a[^>]*href=[\"']([^\"']+)[\"'][^>]*>([\\s\\S]*?)</a>", template: "[$2]($1)")
        // Bold & italic
        md = replaceRegex(md, pattern: "<(strong|b)[^>]*>([\\s\\S]*?)</\\1>", template: "**$2**")
        md = replaceRegex(md, pattern: "<(em|i)[^>]*>([\\s\\S]*?)</\\1>", template: "*$2*")
        // Preformatted code blocks & inline code
        md = replaceRegex(md, pattern: "<pre[^>]*>\\s*<code[^>]*>([\\s\\S]*?)</code>\\s*</pre>", template: "\n```\n$1\n```\n")
        md = replaceRegex(md, pattern: "<code[^>]*>([\\s\\S]*?)</code>", template: "`$1`")
        // List items & line breaks
        md = replaceRegex(md, pattern: "<li[^>]*>([\\s\\S]*?)</li>", template: "\n- $1")
        md = replaceRegex(md, pattern: "<br\\s*/?>", template: "\n")
        md = replaceRegex(md, pattern: "</(p|div|tr|ul|ol|blockquote)>", template: "\n\n")
        // Strip remaining HTML tags
        md = replaceRegex(md, pattern: "<[^>]+>", template: "")
        // Decode common HTML entities
        md = md
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
        // Normalize excessive blank lines
        md = replaceRegex(md, pattern: "\\n{3,}", template: "\n\n")
        let result = md.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func replaceRegex(_ text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func parseRow(_ line: String, delimiter: Character) -> [String] {
        var cells: [String] = []
        var current = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "\"" {
                if inQuotes, i + 1 < chars.count, chars[i + 1] == "\"" {
                    current.append("\"")
                    i += 1
                } else {
                    inQuotes.toggle()
                }
            } else if ch == delimiter && !inQuotes {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
            i += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }
}
