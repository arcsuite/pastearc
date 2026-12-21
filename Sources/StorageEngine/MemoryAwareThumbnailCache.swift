import AppKit
import Foundation
import ImageIO

/// Bounded, memory-pressure-aware thumbnail cache using ImageIO direct-from-disk downsampling.
/// Supports instant non-blocking cache reads on MainActor plus off-main-thread CGImage decoding.
public final class MemoryAwareThumbnailCache: @unchecked Sendable {
    private let cache: NSCache<NSString, NSImage>
    private let pressureSource: any DispatchSourceMemoryPressure

    public init(maxMemoryBytes: Int = 16 * 1024 * 1024, maxCount: Int = 120) {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = maxMemoryBytes
        cache.countLimit = maxCount
        self.cache = cache

        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak cache] in
            cache?.removeAllObjects()
        }
        source.resume()
        self.pressureSource = source
    }

    deinit {
        pressureSource.cancel()
    }

    private func cacheKey(for fileURL: URL, maxPixelSize: Int) -> NSString {
        "\(fileURL.lastPathComponent)_\(maxPixelSize)" as NSString
    }

    /// Instant RAM-only cache lookup (zero disk I/O on Main Thread).
    public func cachedThumbnail(for fileURL: URL, maxPixelSize: Int = 320) -> NSImage? {
        cache.object(forKey: cacheKey(for: fileURL, maxPixelSize: maxPixelSize))
    }

    public func evictAll() {
        cache.removeAllObjects()
    }

    /// Stores a decoded thumbnail into the bounded cache on MainActor.
    public func store(_ image: NSImage, estimatedCost: Int, for fileURL: URL, maxPixelSize: Int = 320) {
        cache.setObject(image, forKey: cacheKey(for: fileURL, maxPixelSize: maxPixelSize), cost: estimatedCost)
    }

    /// Pure off-main-thread ImageIO downsampling returning a Sendable CGImage + byte cost.
    public nonisolated static func decodeThumbnailCGImage(
        for fileURL: URL,
        maxPixelSize: Int = 320
    ) -> (cgImage: CGImage, estimatedCost: Int)? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false
            ]
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, sourceOptions as CFDictionary) else {
                return nil
            }
            let downsampleOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
                return nil
            }
            return (cgImage, cgImage.bytesPerRow * cgImage.height)
        }
    }

    /// Synchronous convenience loader (retained for non-UI callers and unit tests).
    public func thumbnail(for fileURL: URL, maxPixelSize: Int = 320) -> NSImage? {
        if let cached = cachedThumbnail(for: fileURL, maxPixelSize: maxPixelSize) {
            return cached
        }
        guard let decoded = Self.decodeThumbnailCGImage(for: fileURL, maxPixelSize: maxPixelSize) else {
            return nil
        }
        let image = NSImage(
            cgImage: decoded.cgImage,
            size: NSSize(width: decoded.cgImage.width, height: decoded.cgImage.height)
        )
        store(image, estimatedCost: decoded.estimatedCost, for: fileURL, maxPixelSize: maxPixelSize)
        return image
    }
}
