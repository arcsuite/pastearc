import Foundation
import CoreModels

/// Offline regex + Shannon entropy detector for high-risk secrets (Ephemeral Glass Vault).
public struct SecretPatternDetector: Sendable {
    /// Apps where plain 6-digit numbers are almost always data (postal codes, spreadsheets, calculations) rather than OTPs.
    private static let nonOTPSourceBundleIDs: Set<String> = [
        "com.apple.calculator",
        "com.apple.iWork.Numbers",
        "com.microsoft.Excel",
        "com.apple.finder",
        "com.apple.dt.Xcode",
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92" // Cursor
    ]

    /// Maximum characters scanned to keep offline detection instant while covering large `.env`/config files.
    public static let maxScanLength: Int = 65_536

    private static let keyPrefixes = [
        "AKIA", "ASIA", "sk-", "sk_live_", "ghp_", "gho_", "glpat-", "xoxb-", "xoxp-", "AIza"
    ]

    public init() {}

    public func detectSecretReason(in text: String, sourceBundleID: String? = nil) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let scanWindow = trimmed.count > Self.maxScanLength
            ? String(trimmed.prefix(Self.maxScanLength))
            : trimmed

        if scanWindow.contains("-----BEGIN ") && scanWindow.contains("PRIVATE KEY-----") {
            return "Private Key"
        }

        if Self.isWholeStringJWT(scanWindow) {
            return "JWT Token"
        }

        if !scanWindow.contains(" "), !scanWindow.contains("\n"),
           Self.keyPrefixes.contains(where: { scanWindow.hasPrefix($0) }),
           scanWindow.count >= 16 {
            return "API Key"
        }

        // Normalize non-Latin world decimal digits (Persian, Arabic-Indic, Devanagari, Thai, CJK fullwidth -> ASCII)
        // so international OTPs, payment cards, and IBANs are protected equally.
        let asciiDigitsWindow = SearchTextNormalizer.normalizeDigitsToASCII(scanWindow)

        // Exact 6-digit OTP code — filters out dates (202612, 140509, 256912), trivial sequences (123456, 000000),
        // and spreadsheet/calculator/IDE numbers to prevent false-positive self-destruction.
        if asciiDigitsWindow.count == 6,
           asciiDigitsWindow.allSatisfy({ $0.isASCII && $0.isNumber }),
           !Self.isLikelyNonOTP6DigitNumber(asciiDigitsWindow),
           !(sourceBundleID.map(Self.nonOTPSourceBundleIDs.contains) ?? false) {
            return "One-Time Code"
        }

        if asciiDigitsWindow.count <= 42 {
            let digits = asciiDigitsWindow.filter { $0.isASCII && $0.isNumber }
            let allowedCardChars = asciiDigitsWindow.allSatisfy { ($0.isASCII && $0.isNumber) || $0 == " " || $0 == "-" }
            if allowedCardChars, (13...19).contains(digits.count),
               Self.hasValidPaymentCardPrefix(digits),
               Self.passesLuhn(digits) {
                return "Payment Card"
            }
            if Self.isValidIBAN(asciiDigitsWindow) {
                return "Bank IBAN"
            }
        }

        // High-entropy single-token password / secret detection (tightened to avoid false positives on identifiers)
        if !scanWindow.contains(" "), !scanWindow.contains("\n"), !scanWindow.contains("_"),
           !scanWindow.hasPrefix("http://"), !scanWindow.hasPrefix("https://"), !scanWindow.hasPrefix("/"),
           (20...128).contains(scanWindow.count),
           Self.hasMixedPasswordClasses(scanWindow),
           Self.shannonEntropy(of: scanWindow) >= 4.2 {
            return "High-Entropy Secret"
        }

        // Line-by-line & embedded structured token detection (catches `.env` assignments, JSON snippets, and multi-line text)
        if let embeddedReason = Self.detectEmbeddedStructuredSecret(in: scanWindow) {
            return embeddedReason
        }

        return nil
    }

    private static func isWholeStringJWT(_ candidate: String) -> Bool {
        guard candidate.hasPrefix("eyJ"),
              !candidate.contains(" "),
              !candidate.contains("\n"),
              candidate.count >= 30 else { return false }
        let segments = candidate.split(separator: ".", omittingEmptySubsequences: false)
        return segments.count == 3 && segments.allSatisfy { $0.count >= 6 && $0.allSatisfy(Self.isBase64URLChar) }
    }

    private static func isBase64URLChar(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "=")
    }

    private static func detectEmbeddedStructuredSecret(in text: String) -> String? {
        let tokenDelimiters = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "\"'`,;()[]{}<>"))

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            // Check right-hand side of KEY=VALUE or "key": "value" lines
            let pieces = line.components(separatedBy: tokenDelimiters)
            for piece in pieces where piece.count >= 16 {
                let candidate: String
                if let eqIdx = piece.firstIndex(of: "=") {
                    let rhs = piece[piece.index(after: eqIdx)...]
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    candidate = rhs
                } else {
                    candidate = piece
                }
                guard candidate.count >= 16 else { continue }

                if isWholeStringJWT(candidate) {
                    return "JWT Token"
                }
                if keyPrefixes.contains(where: { candidate.hasPrefix($0) }),
                   candidate.allSatisfy({ $0.isASCII && !$0.isWhitespace }) {
                    return "API Key"
                }
            }
        }
        return nil
    }

    private static func isLikelyNonOTP6DigitNumber(_ s: String) -> Bool {
        // Repeated single digit (000000, 111111, ...)
        if Set(s).count <= 2 { return true }
        // Trivial ascending/descending sequences
        if s == "123456" || s == "654321" || s == "012345" || s == "543210" { return true }
        // Gregorian (1900-2099), Jalali (1300-1499), or Thai Buddhist Era (2400-2699) YYYYMM
        if let year = Int(s.prefix(4)), let month = Int(s.suffix(2)),
           (1...12).contains(month),
           ((1900...2099).contains(year) || (1300...1499).contains(year) || (2400...2699).contains(year)) {
            return true
        }
        return false
    }

    /// Validates International Bank Account Numbers (IBAN) across Europe, Middle East & Iran (`IR...`)
    /// using strict ISO 7064 Mod-97-10 checksum verification (near-zero false positives).
    private static func isValidIBAN(_ candidate: String) -> Bool {
        let compact = candidate
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .uppercased()
        guard (15...34).contains(compact.count) else { return false }
        let chars = Array(compact)
        guard chars[0].isASCII, chars[0].isLetter,
              chars[1].isASCII, chars[1].isLetter,
              chars[2].isASCII, chars[2].isNumber,
              chars[3].isASCII, chars[3].isNumber,
              chars.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return false
        }
        // Move first 4 characters to end and compute Mod-97 incrementally without BigInt
        let rearranged = chars[4...] + chars[0..<4]
        var remainder = 0
        for ch in rearranged {
            if let d = ch.wholeNumberValue {
                remainder = (remainder * 10 + d) % 97
            } else if let ascii = ch.asciiValue, ascii >= 65, ascii <= 90 {
                let val = Int(ascii - 55) // 'A' = 10 ... 'Z' = 35
                remainder = (remainder * 100 + val) % 97
            } else {
                return false
            }
        }
        return remainder == 1
    }

    public static func shannonEntropy(of text: String) -> Double {
        guard !text.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for ch in text { counts[ch, default: 0] += 1 }
        let total = Double(text.count)
        return counts.values.reduce(0.0) { acc, count in
            let p = Double(count) / total
            return acc - p * log2(p)
        }
    }

    private static func hasMixedPasswordClasses(_ s: String) -> Bool {
        let hasUpper = s.contains(where: \.isUppercase)
        let hasLower = s.contains(where: \.isLowercase)
        let hasDigit = s.contains(where: \.isNumber)
        let hasSymbol = s.contains(where: { !$0.isLetter && !$0.isNumber })
        let score = [hasUpper, hasLower, hasDigit, hasSymbol].filter { $0 }.count
        return score >= 3
    }

    private static func hasValidPaymentCardPrefix(_ digits: String) -> Bool {
        // Reject trivial all-identical strings (e.g. "0000000000000000") that trivially satisfy Luhn
        guard Set(digits).count > 1, let first = digits.first else { return false }
        switch first {
        case "3", "4", "5", "6":
            return true
        case "2":
            // Mastercard 2-series (2221–2720) & Mir (2200–2204)
            if let prefix4 = Int(digits.prefix(4)), ((2221...2720).contains(prefix4) || (2200...2204).contains(prefix4)) {
                return true
            }
            return false
        default:
            return false
        }
    }

    private static func passesLuhn(_ digits: String) -> Bool {
        var sum = 0
        let reversed = digits.reversed().compactMap { $0.wholeNumberValue }
        guard reversed.count == digits.count else { return false }

        for (index, digit) in reversed.enumerated() {
            if index % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }
}
