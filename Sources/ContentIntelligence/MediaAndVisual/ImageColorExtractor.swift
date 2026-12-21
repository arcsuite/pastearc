import CoreGraphics
import Foundation
import ImageIO

/// Ultra-fast offline dominant color palette extractor for Content Lens & Color DNA.
/// Downsamples any screenshot to 40x40 in ~1-2ms (~6 KB RAM) and extracts up to 5 distinct colors.
public enum ImageColorExtractor {
    public static func extractDominantColors(from imageURL: URL, maxColors: Int = 5) -> [ColorValue] {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil) else { return [] }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: 40
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return []
            }
            return extractDominantColors(from: cgImage, maxColors: maxColors)
        }
    }

    public static func extractDominantColors(from cgImage: CGImage, maxColors: Int = 5) -> [ColorValue] {
        autoreleasepool {
            let width = min(cgImage.width, 40)
            let height = min(cgImage.height, 40)
            guard width > 0, height > 0 else { return [] }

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
                return []
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

            // Quantize into 5-bit RGB buckets (32 levels per channel)
            var histogram: [UInt32: (count: Int, rSum: Int, gSum: Int, bSum: Int)] = [:]
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let a = pixels[i + 3]
                guard a > 128 else { continue }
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

            let sorted = histogram.values.sorted { $0.count > $1.count }
            var palette: [ColorValue] = []
            for bucket in sorted {
                guard palette.count < maxColors else { break }
                let candidate = ColorValue(
                    red: Double(bucket.rSum) / Double(bucket.count) / 255.0,
                    green: Double(bucket.gSum) / Double(bucket.count) / 255.0,
                    blue: Double(bucket.bSum) / Double(bucket.count) / 255.0
                )
                // Keep visually distinct swatches
                let tooClose = palette.contains { existing in
                    let dr = existing.red - candidate.red
                    let dg = existing.green - candidate.green
                    let db = existing.blue - candidate.blue
                    return (dr * dr + dg * dg + db * db) < 0.025
                }
                if !tooClose {
                    palette.append(candidate)
                }
            }
            return palette
        }
    }
}
