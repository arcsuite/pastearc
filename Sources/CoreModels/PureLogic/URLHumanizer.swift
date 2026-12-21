import Foundation

/// 100% Offline Internationalized URL Humanizer.
/// Decodes percent-encoded UTF-8 paths/queries (e.g. Wikipedia Persian/Arabic/CJK/Russian URLs)
/// and RFC 3492 Punycode IDN host labels (`xn--...` -> native Unicode domains like `münchen.de`).
public enum URLHumanizer {
    /// Returns a human-readable Unicode representation of `rawURL` if it contains Punycode (`xn--`)
    /// or percent-encoded non-ASCII UTF-8 sequences; returns `nil` if already clean or not a URL.
    public static func humanize(_ rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }

        var changed = false
        var decodedHost = components.percentEncodedHost ?? components.host ?? ""
        if decodedHost.lowercased().contains("xn--") {
            let labels = decodedHost.split(separator: ".", omittingEmptySubsequences: false).map { label -> String in
                let s = String(label)
                if s.lowercased().hasPrefix("xn--"), let decoded = decodePunycode(String(s.dropFirst(4))) {
                    changed = true
                    return decoded
                }
                return s
            }
            decodedHost = labels.joined(separator: ".")
        }

        var result = "\(scheme)://"
        if let user = components.user {
            result += user
            if let pass = components.password { result += ":\(pass)" }
            result += "@"
        }
        result += decodedHost
        if let port = components.port {
            result += ":\(port)"
        }

        let rawPath = components.percentEncodedPath
        let safePath = decodeNonASCIIPercentEncoding(rawPath)
        if safePath != rawPath { changed = true }
        result += safePath

        if let rawQuery = components.percentEncodedQuery {
            let safeQuery = decodeNonASCIIPercentEncoding(rawQuery)
            if safeQuery != rawQuery { changed = true }
            result += "?\(safeQuery)"
        }

        if let rawFragment = components.percentEncodedFragment {
            let safeFrag = decodeNonASCIIPercentEncoding(rawFragment)
            if safeFrag != rawFragment { changed = true }
            result += "#\(safeFrag)"
        }

        return changed ? result : nil
    }

    /// Decodes only percent-encoded non-ASCII UTF-8 byte runs (bytes >= 0x80), preserving all
    /// ASCII structural escapes (`%20`, `%2F`, `%25`, `%3F`, `%23`, `%26`, `%3D`, etc.) untouched.
    private static func decodeNonASCIIPercentEncoding(_ raw: String) -> String {
        guard raw.contains("%") else { return raw }
        let bytes = Array(raw.utf8)
        let count = bytes.count
        var output = String()
        output.reserveCapacity(count)
        var pendingUTF8: [UInt8] = []
        var pendingRawStart = 0

        func flushPending() {
            guard !pendingUTF8.isEmpty else { return }
            if let decoded = String(bytes: pendingUTF8, encoding: .utf8) {
                output.append(decoded)
            } else {
                // Invalid UTF-8 byte sequence: preserve original percent-encoded slice verbatim
                output.append(String(decoding: bytes[pendingRawStart..<(pendingRawStart + pendingUTF8.count * 3)], as: UTF8.self))
            }
            pendingUTF8.removeAll(keepingCapacity: true)
        }

        var i = 0
        while i < count {
            if bytes[i] == 0x25, i + 2 < count, // '%'
               let hi = hexVal(bytes[i + 1]),
               let lo = hexVal(bytes[i + 2]) {
                let decodedByte = (hi << 4) | lo
                if decodedByte >= 0x80 {
                    if pendingUTF8.isEmpty { pendingRawStart = i }
                    pendingUTF8.append(decodedByte)
                    i += 3
                    continue
                }
            }
            flushPending()
            output.append(Character(UnicodeScalar(bytes[i])))
            i += 1
        }
        flushPending()
        return output
    }

    private static func hexVal(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: return b - 0x30       // '0'-'9'
        case 0x41...0x46: return b - 0x41 + 10  // 'A'-'F'
        case 0x61...0x66: return b - 0x61 + 10  // 'a'-'f'
        default: return nil
        }
    }

    /// Pure-Swift RFC 3492 Punycode decoder (zero external dependencies).
    public static func decodePunycode(_ input: String) -> String? {
        let base = 36
        let tMin = 1
        let tMax = 26
        let skew = 38
        let damp = 700
        let initialBias = 72
        let initialN = 128

        let lower = input.lowercased()
        var output: [UInt32] = []
        let inputScalars = Array(lower.unicodeScalars)

        var basicEnd = -1
        for (idx, sc) in inputScalars.enumerated() where sc == "-" {
            basicEnd = idx
        }
        if basicEnd > 0 {
            for idx in 0..<basicEnd {
                let v = inputScalars[idx].value
                guard v < 0x80 else { return nil }
                output.append(v)
            }
        }

        var n = initialN
        var i = 0
        var bias = initialBias
        var index = basicEnd + 1

        while index < inputScalars.count {
            let oldI = i
            var w = 1
            var k = base
            while true {
                guard index < inputScalars.count else { return nil }
                let digit = punycodeDigit(inputScalars[index].value)
                index += 1
                guard let digit, digit < base else { return nil }
                guard digit <= (Int.max - i) / w else { return nil }
                i += digit * w
                let t: Int
                if k <= bias { t = tMin }
                else if k >= bias + tMax { t = tMax }
                else { t = k - bias }
                if digit < t { break }
                guard w <= Int.max / (base - t) else { return nil }
                w *= (base - t)
                k += base
            }

            let outCount = output.count + 1
            // Adapt bias per RFC 3492 §6.1
            var delta = (oldI == 0) ? (i - oldI) / damp : (i - oldI) >> 1
            delta += delta / outCount
            var kAdapt = 0
            while delta > ((base - tMin) * tMax) / 2 {
                delta /= (base - tMin)
                kAdapt += base
            }
            bias = kAdapt + (((base - tMin + 1) * delta) / (delta + skew))

            guard (i / outCount) <= Int.max - n else { return nil }
            n += i / outCount
            i %= outCount

            guard let scalar = UnicodeScalar(n) else { return nil }
            output.insert(scalar.value, at: i)
            i += 1
        }

        var view = String.UnicodeScalarView()
        view.reserveCapacity(output.count)
        for v in output {
            guard let sc = UnicodeScalar(v) else { return nil }
            view.append(sc)
        }
        return String(view)
    }

    private static func punycodeDigit(_ cp: UInt32) -> Int? {
        if cp >= 0x30 && cp <= 0x39 { return Int(cp - 0x30 + 26) } // '0'-'9' -> 26..35
        if cp >= 0x61 && cp <= 0x7A { return Int(cp - 0x61) }      // 'a'-'z' -> 0..25
        return nil
    }
}
