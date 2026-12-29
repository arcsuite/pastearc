import Foundation

/// Perceptual OKLCH color coordinates (L in 0...1, C >= 0, H in 0..<360).
public struct OKLCHComponents: Equatable, Sendable {
    public let lightness: Double
    public let chroma: Double
    public let hue: Double

    public init(lightness: Double, chroma: Double, hue: Double) {
        self.lightness = lightness
        self.chroma = chroma
        self.hue = hue
    }
}

/// Parsed color representation supporting Hex, sRGB, HSL, OKLCH, and WCAG contrast.
public struct ColorValue: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
        self.alpha = min(max(alpha, 0), 1)
    }

    public var hexString: String {
        let r = Int(round(red * 255))
        let g = Int(round(green * 255))
        let b = Int(round(blue * 255))
        if alpha < 0.999 {
            let a = Int(round(alpha * 255))
            return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    public var rgbString: String {
        let r = Int(round(red * 255))
        let g = Int(round(green * 255))
        let b = Int(round(blue * 255))
        if alpha < 0.999 {
            return String(format: "rgba(%d, %d, %d, %.2f)", r, g, b, alpha)
        }
        return "rgb(\(r), \(g), \(b))"
    }

    /// Perceptually uniform OKLCH conversion (Bjorn Ottosson's exact Oklab transform).
    public var oklch: OKLCHComponents {
        let lr = Self.sRGBToLinear(red)
        let lg = Self.sRGBToLinear(green)
        let lb = Self.sRGBToLinear(blue)

        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb

        let l_ = cbrt(l)
        let m_ = cbrt(m)
        let s_ = cbrt(s)

        let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let b = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_

        let C = sqrt(a * a + b * b)
        var H = atan2(b, a) * 180.0 / .pi
        if H < 0 { H += 360.0 }
        if C < 0.0001 { H = 0 }

        return OKLCHComponents(lightness: max(0, min(1, L)), chroma: C, hue: H)
    }

    public var oklchString: String {
        let c = oklch
        return String(format: "oklch(%.1f%% %.3f %.1f)", c.lightness * 100.0, c.chroma, c.hue)
    }

    public var hslString: String {
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let delta = maxC - minC
        let l = (maxC + minC) / 2.0
        let s: Double
        if delta < 0.0001 {
            s = 0
        } else {
            s = delta / (1.0 - abs(2.0 * l - 1.0))
        }
        var h: Double = 0
        if delta >= 0.0001 {
            if maxC == red {
                h = ((green - blue) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxC == green {
                h = ((blue - red) / delta) + 2.0
            } else {
                h = ((red - green) / delta) + 4.0
            }
            h *= 60.0
            if h < 0 { h += 360.0 }
        }
        let hInt = Int(round(h)) % 360
        let sInt = Int(round(s * 100.0))
        let lInt = Int(round(l * 100.0))
        if alpha < 0.999 {
            return String(format: "hsla(%d, %d%%, %d%%, %.2f)", hInt, sInt, lInt, alpha)
        }
        return "hsl(\(hInt), \(sInt)%, \(lInt)%)"
    }

    /// WCAG 2.1 relative luminance (0.0 black to 1.0 white).
    public var relativeLuminance: Double {
        0.2126 * Self.sRGBToLinear(red)
            + 0.7152 * Self.sRGBToLinear(green)
            + 0.0722 * Self.sRGBToLinear(blue)
    }

    /// WCAG 2.1 contrast ratio against another color (1.0 to 21.0).
    public func contrastRatio(against other: ColorValue) -> Double {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    /// WCAG 2.1 conformance label for normal/large text against another color.
    public func wcagGrade(against other: ColorValue) -> String {
        let ratio = contrastRatio(against: other)
        if ratio >= 7.0 { return "AAA" }
        if ratio >= 4.5 { return "AA" }
        if ratio >= 3.0 { return "AA Large" }
        return "Fail"
    }

    /// Contrast ratio against pure white (`#FFFFFF`).
    public var contrastAgainstWhite: Double {
        contrastRatio(against: ColorValue(red: 1, green: 1, blue: 1))
    }

    /// Contrast ratio against pure black (`#000000`).
    public var contrastAgainstBlack: Double {
        contrastRatio(against: ColorValue(red: 0, green: 0, blue: 0))
    }

    /// True when dark text provides higher WCAG contrast on this color swatch.
    public var prefersDarkForeground: Bool {
        contrastAgainstBlack >= contrastAgainstWhite
    }

    public static func parse(hex: String) -> ColorValue? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        var body: String
        if cleaned.hasPrefix("#") {
            body = String(cleaned.dropFirst())
            if body.count == 3 || body.count == 4 {
                body = body.map { "\($0)\($0)" }.joined()
            }
        } else if Self.isLikelyBareHexColor(cleaned) {
            body = cleaned
        } else {
            return nil
        }

        guard (body.count == 6 || body.count == 8),
              body.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let raw = UInt64(body, radix: 16) else {
            return nil
        }

        if body.count == 6 {
            return ColorValue(
                red: Double((raw >> 16) & 0xFF) / 255.0,
                green: Double((raw >> 8) & 0xFF) / 255.0,
                blue: Double(raw & 0xFF) / 255.0
            )
        } else {
            return ColorValue(
                red: Double((raw >> 24) & 0xFF) / 255.0,
                green: Double((raw >> 16) & 0xFF) / 255.0,
                blue: Double((raw >> 8) & 0xFF) / 255.0,
                alpha: Double(raw & 0xFF) / 255.0
            )
        }
    }

    /// Recognizes bare 6-character hex codes (e.g. `20791A`, `FF5733`, `FFFFFF`) copied from
    /// design tools like Icon Composer or Figma while rejecting 6-digit numbers/OTPs (`123456`)
    /// and 6-letter English words (`coffee`, `facade`, `decade`).
    private static func isLikelyBareHexColor(_ token: String) -> Bool {
        guard token.count == 6, token.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return false }
        let hasDigit = token.contains(where: { $0 >= "0" && $0 <= "9" })
        let hasLetter = token.contains(where: { ($0 >= "a" && $0 <= "f") || ($0 >= "A" && $0 <= "F") })
        if hasDigit && hasLetter {
            return true
        }
        if hasLetter && !hasDigit && token == token.uppercased() {
            let chars = Array(token)
            let isDoubledPairs = chars[0] == chars[1] && chars[2] == chars[3] && chars[4] == chars[5]
            let isRepeatedPair = chars[0] == chars[2] && chars[2] == chars[4] && chars[1] == chars[3] && chars[3] == chars[5]
            return isDoubledPairs || isRepeatedPair
        }
        return false
    }

    public static func parse(any input: String) -> ColorValue? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hex = parse(hex: trimmed) { return hex }
        if let rgb = parseRGB(trimmed) { return rgb }
        if let hsl = parseHSL(trimmed) { return hsl }
        return parseOKLCH(trimmed)
    }

    private static func parseRGB(_ input: String) -> ColorValue? {
        let lower = input.lowercased()
        guard lower.hasPrefix("rgb(") || lower.hasPrefix("rgba("), lower.hasSuffix(")") else {
            return nil
        }
        guard let openIdx = lower.firstIndex(of: "(") else { return nil }
        let inner = String(lower[lower.index(after: openIdx)..<lower.index(before: lower.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        let parts: [String]
        if inner.contains(",") {
            parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        } else {
            parts = inner
                .replacingOccurrences(of: "/", with: " ")
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
        }
        guard parts.count == 3 || parts.count == 4,
              let r = Double(parts[0]), let g = Double(parts[1]), let b = Double(parts[2]),
              (0...255).contains(r), (0...255).contains(g), (0...255).contains(b) else {
            return nil
        }
        let a = parts.count == 4 ? (parseAlphaToken(parts[3]) ?? 1.0) : 1.0
        return ColorValue(red: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }

    private static func parseHSL(_ input: String) -> ColorValue? {
        let lower = input.lowercased()
        guard lower.hasPrefix("hsl(") || lower.hasPrefix("hsla("), lower.hasSuffix(")") else {
            return nil
        }
        guard let openIdx = lower.firstIndex(of: "(") else { return nil }
        let inner = String(lower[lower.index(after: openIdx)..<lower.index(before: lower.endIndex)])
            .trimmingCharacters(in: .whitespaces)

        let tokens: [String]
        if inner.contains(",") {
            tokens = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        } else {
            tokens = inner
                .replacingOccurrences(of: "/", with: " ")
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
        }
        guard tokens.count == 3 || tokens.count == 4 else { return nil }

        let hStr = tokens[0].replacingOccurrences(of: "deg", with: "")
        guard let rawH = Double(hStr),
              let sPct = parsePercentOrUnit(tokens[1], defaultScale: 100.0),
              let lPct = parsePercentOrUnit(tokens[2], defaultScale: 100.0) else {
            return nil
        }
        let a = tokens.count == 4 ? (parseAlphaToken(tokens[3]) ?? 1.0) : 1.0
        var h = rawH.truncatingRemainder(dividingBy: 360.0)
        if h < 0 { h += 360.0 }
        let s = min(max(sPct, 0.0), 1.0)
        let l = min(max(lPct, 0.0), 1.0)

        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let x = c * (1.0 - abs((h / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = l - c / 2.0

        let (r1, g1, b1): (Double, Double, Double)
        switch h {
        case 0..<60: (r1, g1, b1) = (c, x, 0)
        case 60..<120: (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return ColorValue(red: r1 + m, green: g1 + m, blue: b1 + m, alpha: a)
    }

    /// Exact inverse Oklab -> linear sRGB -> sRGB parser for `oklch(L% C H [/ A])` or `oklch(L C H)`.
    private static func parseOKLCH(_ input: String) -> ColorValue? {
        let lower = input.lowercased()
        guard lower.hasPrefix("oklch("), lower.hasSuffix(")") else { return nil }
        guard let openIdx = lower.firstIndex(of: "(") else { return nil }
        let inner = String(lower[lower.index(after: openIdx)..<lower.index(before: lower.endIndex)])
            .trimmingCharacters(in: .whitespaces)

        let tokens = inner
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard tokens.count == 3 || tokens.count == 4 else { return nil }

        guard let L = parsePercentOrUnit(tokens[0], defaultScale: 1.0),
              let C = Double(tokens[1]),
              let H = Double(tokens[2].replacingOccurrences(of: "deg", with: "")),
              (0.0...1.0).contains(L), C >= 0.0 else {
            return nil
        }
        let alpha = tokens.count == 4 ? (parseAlphaToken(tokens[3]) ?? 1.0) : 1.0
        let hRad = H * .pi / 180.0
        let a = C * cos(hRad)
        let b = C * sin(hRad)

        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541728 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b

        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_

        let linR = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let linG = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let linB = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s

        return ColorValue(
            red: Self.linearToSRGB(linR),
            green: Self.linearToSRGB(linG),
            blue: Self.linearToSRGB(linB),
            alpha: alpha
        )
    }

    private static func parsePercentOrUnit(_ token: String, defaultScale: Double) -> Double? {
        if token.hasSuffix("%") {
            guard let v = Double(token.dropLast()) else { return nil }
            return v / 100.0
        }
        guard let v = Double(token) else { return nil }
        return v / defaultScale
    }

    private static func parseAlphaToken(_ token: String) -> Double? {
        if token.hasSuffix("%") {
            guard let v = Double(token.dropLast()) else { return nil }
            return min(max(v / 100.0, 0.0), 1.0)
        }
        guard let v = Double(token) else { return nil }
        return min(max(v, 0.0), 1.0)
    }

    private static func sRGBToLinear(_ channel: Double) -> Double {
        channel <= 0.04045 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
    }

    private static func linearToSRGB(_ channel: Double) -> Double {
        let clamped = min(max(channel, 0.0), 1.0)
        return clamped <= 0.0031308 ? (12.92 * clamped) : (1.055 * pow(clamped, 1.0 / 2.4) - 0.055)
    }
}
