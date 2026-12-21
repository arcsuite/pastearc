import Foundation

/// Safe, non-destructive regex replacement and on-demand PII redaction.
public enum RegexTransformer {
    public static func replace(
        in input: String,
        pattern: String,
        with template: String,
        caseInsensitive: Bool = false
    ) throws -> String {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        let regex = try NSRegularExpression(pattern: pattern, options: options)
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }

    /// Masks common PII (emails, API keys/tokens, phone numbers) before sharing snippets.
    public static func redactPII(in input: String) -> String {
        var output = input
        let rules: [(String, String)] = [
            // Email addresses
            ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", "[REDACTED_EMAIL]"),
            // Common API keys & tokens
            ("\\b(sk_live_|sk-|AKIA|ghp_|gho_|glpat-|xoxb-|xoxp-)[A-Za-z0-9_\\-]{10,}\\b", "[REDACTED_KEY]"),
            // JWTs
            ("\\beyJ[A-Za-z0-9_\\-]+\\.[A-Za-z0-9_\\-]+\\.[A-Za-z0-9_\\-]+\\b", "[REDACTED_JWT]"),
            // International/US phone numbers
            ("(?<!\\d)(?:\\+?\\d{1,3}[\\s.-]?)?(?:\\(\\d{3}\\)|\\d{3})[\\s.-]\\d{3}[\\s.-]\\d{4}(?!\\d)", "[REDACTED_PHONE]")
        ]

        for (pattern, replacement) in rules {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(output.startIndex..., in: output)
                output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: replacement)
            }
        }
        return output
    }
}
