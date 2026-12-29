import CoreGraphics
import Foundation
import ImageIO

/// Individual extracted color entry with pixel dominance and semantic role.
public struct ColorDNASwatch: Identifiable, Equatable, Sendable {
    public let id: String
    public let color: ColorValue
    /// Fraction of sampled opaque pixels represented by this color (0.0 ... 1.0).
    public let dominance: Double
    public let roleName: String

    public init(color: ColorValue, dominance: Double, roleName: String) {
        self.id = "\(color.hexString)-\(roleName)"
        self.color = color
        self.dominance = min(max(dominance, 0), 1)
        self.roleName = roleName
    }

    public var percentageString: String {
        "\(max(1, Int(round(dominance * 100))))%"
    }
}

/// Auto-synthesized gradient derived from an image's Color DNA palette.
public struct ColorDNAGradient: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let angle: Int
    public let colors: [ColorValue]

    public init(name: String, angle: Int, colors: [ColorValue]) {
        self.id = name
        self.name = name
        self.angle = angle
        self.colors = colors
    }

    public var cssValue: String {
        let stops = colors.map(\.hexString).joined(separator: ", ")
        return "linear-gradient(\(angle)deg, \(stops))"
    }

    public var swiftUICode: String {
        let stops = colors.map { c in
            String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", c.red, c.green, c.blue)
        }.joined(separator: ", ")
        return "LinearGradient(colors: [\(stops)], startPoint: .topLeading, endPoint: .bottomTrailing)"
    }
}

/// Supported developer & designer export formats for Color DNA.
public enum ColorDNAExportFormat: String, CaseIterable, Identifiable, Sendable {
    case cssVariables
    case scss
    case json
    case swiftUI
    case tailwind
    case cssGradient

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .cssVariables: "CSS"
        case .scss: "SCSS"
        case .json: "JSON"
        case .swiftUI: "SwiftUI"
        case .tailwind: "Tailwind"
        case .cssGradient: "Gradient"
        }
    }
}

/// Complete Color DNA extraction report for a copied image.
public struct ColorDNAReport: Equatable, Sendable {
    public let swatches: [ColorDNASwatch]
    public let gradients: [ColorDNAGradient]

    public init(swatches: [ColorDNASwatch], gradients: [ColorDNAGradient]) {
        self.swatches = swatches
        self.gradients = gradients
    }

    public var isEmpty: Bool { swatches.isEmpty }

    public func export(as format: ColorDNAExportFormat) -> String {
        guard !swatches.isEmpty else { return "" }
        switch format {
        case .cssVariables:
            var lines = [":root {"]
            for (idx, swatch) in swatches.enumerated() {
                let slug = swatch.roleName.lowercased().replacingOccurrences(of: " ", with: "-")
                lines.append("  --dna-\(idx + 1)-\(slug): \(swatch.color.hexString); /* \(swatch.color.oklchString) · \(swatch.percentageString) */")
            }
            if let primaryGrad = gradients.first {
                lines.append("  --dna-gradient: \(primaryGrad.cssValue);")
            }
            lines.append("}")
            return lines.joined(separator: "\n")

        case .scss:
            var lines: [String] = []
            for (idx, swatch) in swatches.enumerated() {
                let slug = swatch.roleName.lowercased().replacingOccurrences(of: " ", with: "-")
                lines.append("$dna-\(idx + 1)-\(slug): \(swatch.color.hexString); // \(swatch.percentageString)")
            }
            if let primaryGrad = gradients.first {
                lines.append("$dna-gradient: \(primaryGrad.cssValue);")
            }
            return lines.joined(separator: "\n")

        case .json:
            var entries: [String] = []
            for swatch in swatches {
                let pct = max(1, Int(round(swatch.dominance * 100)))
                entries.append("""
                  {
                    "role": "\(swatch.roleName)",
                    "hex": "\(swatch.color.hexString)",
                    "rgb": "\(swatch.color.rgbString)",
                    "oklch": "\(swatch.color.oklchString)",
                    "dominancePercent": \(pct)
                  }
                """)
            }
            let gradCSS = gradients.first?.cssValue ?? ""
            return """
            {
              "palette": [
            \(entries.joined(separator: ",\n"))
              ],
              "primaryGradient": "\(gradCSS)"
            }
            """

        case .swiftUI:
            var lines = ["import SwiftUI", "", "extension Color {"]
            for (idx, swatch) in swatches.enumerated() {
                let safeRole = swatch.roleName.replacingOccurrences(of: " ", with: "")
                let c = swatch.color
                lines.append(String(
                    format: "    static let dna%d%@ = Color(red: %.3f, green: %.3f, blue: %.3f) // %@",
                    idx + 1, safeRole, c.red, c.green, c.blue, c.hexString
                ))
            }
            lines.append("}")
            if let primaryGrad = gradients.first {
                lines.append("// Gradient: \(primaryGrad.swiftUICode)")
            }
            return lines.joined(separator: "\n")

        case .tailwind:
            var lines = ["// tailwind.config.js → theme.extend.colors", "dna: {"]
            for (idx, swatch) in swatches.enumerated() {
                let slug = swatch.roleName.lowercased().replacingOccurrences(of: " ", with: "-")
                lines.append("  '\(idx + 1)-\(slug)': '\(swatch.color.hexString)',")
            }
            lines.append("}")
            return lines.joined(separator: "\n")

        case .cssGradient:
            return gradients.first?.cssValue ?? ""
        }
    }
}

public extension ImageColorExtractor {
    /// Extracts a full Color DNA report (dominant swatches with dominance %, semantic roles, and synthesized gradients).
    static func extractColorDNA(from imageURL: URL, maxColors: Int = 6) -> ColorDNAReport {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil) else {
                return ColorDNAReport(swatches: [], gradients: [])
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: 64
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return ColorDNAReport(swatches: [], gradients: [])
            }
            return extractColorDNA(from: cgImage, maxColors: maxColors)
        }
    }

    static func extractColorDNA(from cgImage: CGImage, maxColors: Int = 6) -> ColorDNAReport {
        autoreleasepool {
            let width = min(cgImage.width, 64)
            let height = min(cgImage.height, 64)
            guard width > 0, height > 0 else { return ColorDNAReport(swatches: [], gradients: []) }

            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: &pixels,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return ColorDNAReport(swatches: [], gradients: [])
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

            var histogram: [UInt32: (count: Int, rSum: Int, gSum: Int, bSum: Int)] = [:]
            var totalOpaque = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let a = pixels[i + 3]
                guard a > 128 else { continue }
                totalOpaque += 1
                let r = Int(pixels[i])
                let g = Int(pixels[i + 1])
                let b = Int(pixels[i + 2])
                let key = UInt32((r >> 3) << 10 | (g >> 3) << 5 | (b >> 3))
                var entry = histogram[key] ?? (0, 0, 0, 0)
                entry.count += 1
                entry.rSum += r
                entry.gSum += g
                entry.bSum += b
                histogram[key] = entry
            }

            guard totalOpaque > 0 else { return ColorDNAReport(swatches: [], gradients: []) }

            let sorted = histogram.values.sorted { $0.count > $1.count }
            var rawPicked: [(color: ColorValue, count: Int)] = []
            for bucket in sorted {
                guard rawPicked.count < maxColors else { break }
                let candidate = ColorValue(
                    red: Double(bucket.rSum) / Double(bucket.count) / 255.0,
                    green: Double(bucket.gSum) / Double(bucket.count) / 255.0,
                    blue: Double(bucket.bSum) / Double(bucket.count) / 255.0
                )
                let tooClose = rawPicked.contains { existing in
                    let dr = existing.color.red - candidate.red
                    let dg = existing.color.green - candidate.green
                    let db = existing.color.blue - candidate.blue
                    return (dr * dr + dg * dg + db * db) < 0.022
                }
                if !tooClose {
                    rawPicked.append((candidate, bucket.count))
                }
            }

            let pickedSum = max(1, rawPicked.reduce(0) { $0 + $1.count })
            var usedRoles: Set<String> = []
            let swatches: [ColorDNASwatch] = rawPicked.enumerated().map { idx, entry in
                let dom = Double(entry.count) / Double(pickedSum)
                let role = assignRole(for: entry.color, index: idx, used: &usedRoles)
                return ColorDNASwatch(color: entry.color, dominance: dom, roleName: role)
            }

            var gradients: [ColorDNAGradient] = []
            let allColors = swatches.map(\.color)
            if allColors.count >= 2 {
                gradients.append(ColorDNAGradient(
                    name: "Primary Flow",
                    angle: 135,
                    colors: Array(allColors.prefix(3))
                ))
                let vivid = allColors.sorted { $0.oklch.chroma > $1.oklch.chroma }
                gradients.append(ColorDNAGradient(
                    name: "Vibrant Accent",
                    angle: 45,
                    colors: Array(vivid.prefix(2))
                ))
                if allColors.count >= 3 {
                    let orderedByL = allColors.sorted { $0.oklch.lightness < $1.oklch.lightness }
                    if let first = orderedByL.first, let last = orderedByL.last {
                        gradients.append(ColorDNAGradient(
                            name: "Atmosphere",
                            angle: 180,
                            colors: [first, orderedByL[orderedByL.count / 2], last]
                        ))
                    }
                }
            }

            return ColorDNAReport(swatches: swatches, gradients: gradients)
        }
    }

    private static func assignRole(for color: ColorValue, index: Int, used: inout Set<String>) -> String {
        if index == 0 {
            used.insert("Dominant")
            return "Dominant"
        }
        let lch = color.oklch
        let candidate: String
        if lch.chroma >= 0.13 && !used.contains("Vibrant") {
            candidate = "Vibrant"
        } else if lch.lightness >= 0.80 && !used.contains("Highlight") {
            candidate = "Highlight"
        } else if lch.lightness <= 0.28 && !used.contains("Shadow") {
            candidate = "Shadow"
        } else if lch.chroma >= 0.08 && !used.contains("Accent") {
            candidate = "Accent"
        } else if !used.contains("Muted") {
            candidate = "Muted"
        } else {
            candidate = "Tone \(index + 1)"
        }
        used.insert(candidate)
        return candidate
    }
}
