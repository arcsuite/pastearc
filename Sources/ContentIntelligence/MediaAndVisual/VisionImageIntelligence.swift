import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// 100% Offline Apple Vision / Neural Engine image intelligence:
/// - Subject Lift / Background Removal (`VNGenerateForegroundInstanceMaskRequest`, macOS 14+)
/// - QR Code & Barcode Detection (`VNDetectBarcodesRequest`)
public enum VisionImageIntelligence {
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Removes the background of an image using Apple's on-device `VNGenerateForegroundInstanceMaskRequest`
    /// and returns crisp transparent PNG bytes.
    public static func removeBackground(from imageURL: URL) -> Data? {
        let handler = VNImageRequestHandler(url: imageURL, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
            guard let observation = request.results?.first else { return nil }
            let instances = observation.allInstances
            guard !instances.isEmpty else { return nil }

            let maskedBuffer = try observation.generateMaskedImage(
                ofInstances: instances,
                from: handler,
                croppedToInstancesExtent: false
            )
            let ciImage = CIImage(cvPixelBuffer: maskedBuffer)
            guard let cgImage = sharedCIContext.createCGImage(ciImage, from: ciImage.extent) else {
                return nil
            }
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
        } catch {
            return nil
        }
    }

    /// Detects QR codes and barcodes in an image offline via `VNDetectBarcodesRequest`.
    public static func detectBarcodes(in imageURL: URL) -> [String] {
        let handler = VNImageRequestHandler(url: imageURL, options: [:])
        let request = VNDetectBarcodesRequest()
        do {
            try handler.perform([request])
            guard let observations = request.results, !observations.isEmpty else { return [] }
            var seen = Set<String>()
            var payloads: [String] = []
            for obs in observations {
                if let payload = obs.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !payload.isEmpty,
                   seen.insert(payload).inserted {
                    payloads.append(payload)
                }
            }
            return payloads
        } catch {
            return []
        }
    }
}
