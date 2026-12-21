import CoreGraphics
import Foundation
import ImageIO

/// Crop presets for Inline Media Squisher and Shake-to-Morph Radial Wheel.
public enum MediaCropAspect: String, CaseIterable, Identifiable, Sendable {
    case original
    case square
    case ratio16x9
    case ratio4x3

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: "Original"
        case .square: "1:1"
        case .ratio16x9: "16:9"
        case .ratio4x3: "4:3"
        }
    }

    public var numericRatio: CGFloat? {
        switch self {
        case .original: nil
        case .square: 1.0
        case .ratio16x9: 16.0 / 9.0
        case .ratio4x3: 4.0 / 3.0
        }
    }
}

/// Native ImageIO output formats supported offline without third-party dependencies.
public enum ImageOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg
    case png
    case heic
    case avif
    case tiff
    case pdf

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC"
        case .avif: "AVIF"
        case .tiff: "TIFF"
        case .pdf: "PDF"
        }
    }

    public var uti: String {
        switch self {
        case .jpeg: "public.jpeg"
        case .png: "public.png"
        case .heic: "public.heic"
        case .avif: "public.avif"
        case .tiff: "public.tiff"
        case .pdf: "com.adobe.pdf"
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        case .avif: "avif"
        case .tiff: "tiff"
        case .pdf: "pdf"
        }
    }

    public static func fileExtension(forUTI uti: String) -> String {
        switch uti {
        case ImageOutputFormat.jpeg.uti: "jpg"
        case ImageOutputFormat.heic.uti: "heic"
        case ImageOutputFormat.avif.uti: "avif"
        case ImageOutputFormat.tiff.uti: "tiff"
        case ImageOutputFormat.pdf.uti: "pdf"
        default: "png"
        }
    }

    public var isLossy: Bool {
        self == .jpeg || self == .heic || self == .avif
    }
}

public struct SquishedImageResult: Sendable {
    public let data: Data
    public let width: Int
    public let height: Int
    public let uti: String

    public init(data: Data, width: Int, height: Int, uti: String) {
        self.data = data
        self.width = width
        self.height = height
        self.uti = uti
    }
}

/// Offline CoreGraphics + ImageIO media compressor, resizer, cropper, and format converter.
/// Runs inside autoreleasepool to keep RAM footprint minimal.
public enum MediaSquisher {
    /// Compresses and optionally center-crops an image from disk or Data into JPEG.
    public static func squish(
        data: Data,
        quality: Double,
        maxDimension: Int = 1_920,
        crop: MediaCropAspect = .original
    ) -> SquishedImageResult? {
        transform(
            data: data,
            scaleFactor: 1.0,
            maxDimension: maxDimension,
            format: .jpeg,
            quality: quality,
            crop: crop
        )
    }

    /// Resizes, crops, and converts an image into PNG, JPEG, HEIC, or TIFF offline.
    public static func transform(
        data: Data,
        scaleFactor: Double = 1.0,
        maxDimension: Int? = nil,
        format: ImageOutputFormat = .png,
        quality: Double = 0.85,
        crop: MediaCropAspect = .original
    ) -> SquishedImageResult? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let props0 = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let origW = (props0?[kCGImagePropertyPixelWidth] as? Int) ?? 0
            let origH = (props0?[kCGImagePropertyPixelHeight] as? Int) ?? 0
            let origOrientation = (props0?[kCGImagePropertyOrientation] as? Int) ?? 1
            let origMax = max(origW, origH)

            let clampedScale = min(max(scaleFactor, 0.1), 1.0)
            var targetMax: Int?
            if origMax > 0 && clampedScale < 0.999 {
                targetMax = max(32, Int(Double(origMax) * clampedScale))
            }
            if let maxDimension {
                targetMax = min(targetMax ?? maxDimension, max(64, maxDimension))
            }

            var cgImage: CGImage?
            if let effectiveMax = targetMax ?? (origOrientation != 1 && origMax > 0 ? origMax : nil) {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: false,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: effectiveMax
                ]
                cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            } else {
                cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
            }

            guard var resolvedImage = cgImage else { return nil }

            if let targetRatio = crop.numericRatio {
                resolvedImage = centerCrop(resolvedImage, aspectRatio: targetRatio) ?? resolvedImage
            }

            // Composite transparent images over solid white when encoding to opaque JPEG
            // so alpha backgrounds (e.g. after Remove Background) never turn black.
            if format == .jpeg, hasAlphaChannel(resolvedImage),
               let flattened = flattenAlphaOnWhite(resolvedImage) {
                resolvedImage = flattened
            }

            let clampedQuality = min(max(quality, 0.1), 1.0)
            func encode(image: CGImage, uti: String, lossy: Bool) -> Data? {
                let buf = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(buf, uti as CFString, 1, nil) else {
                    return nil
                }
                let props: [CFString: Any] = lossy
                    ? [kCGImageDestinationLossyCompressionQuality: clampedQuality]
                    : [:]
                CGImageDestinationAddImage(dest, image, props as CFDictionary)
                guard CGImageDestinationFinalize(dest), buf.length > 0 else {
                    return nil
                }
                return buf as Data
            }

            if let encoded = encode(image: resolvedImage, uti: format.uti, lossy: format.isLossy) {
                return SquishedImageResult(
                    data: encoded,
                    width: resolvedImage.width,
                    height: resolvedImage.height,
                    uti: format.uti
                )
            }

            // Graceful fallback to JPEG when a hardware codec (e.g. AVIF/HEIC on older Macs or restricted contexts)
            // fails either at destination creation or at `CGImageDestinationFinalize`.
            if format != .jpeg {
                if hasAlphaChannel(resolvedImage), let flattened = flattenAlphaOnWhite(resolvedImage) {
                    resolvedImage = flattened
                }
                if let fallbackData = encode(image: resolvedImage, uti: ImageOutputFormat.jpeg.uti, lossy: true) {
                    return SquishedImageResult(
                        data: fallbackData,
                        width: resolvedImage.width,
                        height: resolvedImage.height,
                        uti: ImageOutputFormat.jpeg.uti
                    )
                }
            }
            return nil
        }
    }

    private static func hasAlphaChannel(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        @unknown default:
            return false
        }
    }

    private static func flattenAlphaOnWhite(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func centerCrop(_ image: CGImage, aspectRatio: CGFloat) -> CGImage? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let currentRatio = w / h

        let cropRect: CGRect
        if currentRatio > aspectRatio {
            let newW = h * aspectRatio
            cropRect = CGRect(x: (w - newW) / 2.0, y: 0, width: newW, height: h)
        } else {
            let newH = w / aspectRatio
            cropRect = CGRect(x: 0, y: (h - newH) / 2.0, width: w, height: newH)
        }
        return image.cropping(to: cropRect.integral)
    }
}
