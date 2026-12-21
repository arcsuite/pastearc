import AppKit
import Foundation

/// Offline dynamic template engine supporting `{{variable}}`, `{{variable:defaultValue}}`,
/// and built-in smart tokens (`{{today}}`, `{{date}}`, `{{date_fa}}`, `{{time}}`, `{{iso_date}}`, `{{uuid}}`, `{{clipboard}}`).
public enum TemplateEngine {
    public static let builtInTokens: Set<String> = [
        "today", "date", "date_fa", "time", "iso_date", "uuid", "clipboard"
    ]

    private static let placeholderRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "\\{\\{\\s*([^}]+?)\\s*\\}\\}"
    )

    /// Extracts ordered unique custom placeholder specs `(name, defaultValue)`.
    public static func customPlaceholderSpecs(in text: String) -> [(name: String, defaultValue: String)] {
        guard let regex = placeholderRegex else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)

        var seen: Set<String> = []
        var ordered: [(name: String, defaultValue: String)] = []
        for match in matches {
            guard match.numberOfRanges >= 2,
                  let tokenRange = Range(match.range(at: 1), in: text) else { continue }
            let raw = String(text[tokenRange]).trimmingCharacters(in: .whitespaces)
            let (name, defaultVal) = splitDefault(raw)
            let lower = name.lowercased()
            if !builtInTokens.contains(lower), !seen.contains(name), !name.isEmpty {
                seen.insert(name)
                ordered.append((name, defaultVal))
            }
        }
        return ordered
    }

    /// Extracts ordered unique custom placeholder names (excluding built-in auto-filled tokens).
    public static func customPlaceholders(in text: String) -> [String] {
        customPlaceholderSpecs(in: text).map(\.name)
    }

    public static func hasAnyPlaceholder(in text: String) -> Bool {
        guard text.contains("{{"), text.contains("}}"), let regex = placeholderRegex else {
            return false
        }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard match.numberOfRanges >= 2,
                  let tokenRange = Range(match.range(at: 1), in: text) else { continue }
            let raw = String(text[tokenRange]).trimmingCharacters(in: .whitespaces)
            let (name, _) = splitDefault(raw)
            if !name.isEmpty { return true }
        }
        return false
    }

    /// Renders the template by substituting user-supplied values, defaults, and built-in dynamic tokens.
    public static func render(
        template: String,
        values: [String: String],
        now: Date = Date(),
        clipboardText: String? = nil
    ) -> String {
        guard let regex = placeholderRegex else {
            return template
        }
        let range = NSRange(template.startIndex..., in: template)
        let matches = regex.matches(in: template, range: range).reversed()

        var output = template
        for match in matches {
            guard match.numberOfRanges >= 2,
                  let fullRange = Range(match.range(at: 0), in: output),
                  let keyRange = Range(match.range(at: 1), in: output) else { continue }
            let raw = String(output[keyRange]).trimmingCharacters(in: .whitespaces)
            let (name, defaultVal) = splitDefault(raw)
            let lower = name.lowercased()

            let replacement: String
            if let userValue = values[name], !userValue.isEmpty {
                replacement = userValue
            } else if let builtIn = resolveBuiltIn(lower, argument: defaultVal, now: now, clipboardText: clipboardText) {
                replacement = builtIn
            } else if !defaultVal.isEmpty {
                replacement = defaultVal
            } else {
                continue
            }
            output.replaceSubrange(fullRange, with: replacement)
        }
        return output
    }

    private static func splitDefault(_ raw: String) -> (String, String) {
        if let colon = raw.firstIndex(of: ":") {
            let key = String(raw[..<colon]).trimmingCharacters(in: .whitespaces)
            let def = String(raw[raw.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            return (key, def)
        }
        return (raw, "")
    }

    private static func resolveBuiltIn(_ key: String, argument: String, now: Date, clipboardText: String?) -> String? {
        switch key {
        case "today", "date":
            let fmt = DateFormatter()
            fmt.dateStyle = .medium
            fmt.timeStyle = .none
            if !argument.isEmpty {
                let localeID = argument.replacingOccurrences(of: "-", with: "_")
                fmt.locale = Locale(identifier: localeID)
                let base = localeID.lowercased().prefix(2)
                if base == "fa" {
                    fmt.calendar = Calendar(identifier: .persian)
                    fmt.dateFormat = "yyyy/MM/dd"
                } else if base == "th" {
                    fmt.calendar = Calendar(identifier: .buddhist)
                }
            }
            return fmt.string(from: now)
        case "date_fa":
            let fmt = DateFormatter()
            fmt.calendar = Calendar(identifier: .persian)
            fmt.locale = Locale(identifier: "fa_IR")
            fmt.dateFormat = "yyyy/MM/dd"
            return fmt.string(from: now)
        case "time":
            let fmt = DateFormatter()
            fmt.dateStyle = .none
            fmt.timeStyle = .short
            if !argument.isEmpty {
                fmt.locale = Locale(identifier: argument.replacingOccurrences(of: "-", with: "_"))
            }
            return fmt.string(from: now)
        case "iso_date":
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withFullDate]
            return fmt.string(from: now)
        case "uuid":
            return UUID().uuidString
        case "clipboard":
            return clipboardText ?? ""
        default:
            return nil
        }
    }
}
