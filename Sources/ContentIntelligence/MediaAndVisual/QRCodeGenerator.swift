import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 100% Offline native Apple `CoreImage` QR Code generator (`CIQRCodeGenerator`).
/// Renders razor-sharp nearest-neighbor scaled QR codes for instant iPhone scanning or clipboard export.
public enum QRCodeGenerator {
    /// QR Version 40-M maximum UTF-8 byte payload capacity.
    public static let maxPayloadBytes: Int = 2_900
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    public static func generateCGImage(from text: String, dimension: CGFloat = 512) -> CGImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              data.count <= maxPayloadBytes else { return nil }

        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else { return nil }
        let extent = outputImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = max(1.0, floor(dimension / max(extent.width, extent.height)))
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return sharedCIContext.createCGImage(scaled, from: scaled.extent)
    }

    public static func generateNSImage(from text: String, dimension: CGFloat = 512) -> NSImage? {
        guard let cgImage = generateCGImage(from: text, dimension: dimension) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    public static func generatePNGData(from text: String, dimension: CGFloat = 512) -> Data? {
        guard let cgImage = generateCGImage(from: text, dimension: dimension) else { return nil }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }
}
