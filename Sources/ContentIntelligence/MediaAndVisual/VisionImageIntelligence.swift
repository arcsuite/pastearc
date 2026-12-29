import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Typed errors returned by on-device Apple Vision image intelligence operations.
public enum VisionImageError: LocalizedError, Sendable, Equatable {
    case imageDataUnavailable
    case noForegroundSubject
    case noBarcodeDetected
    case renderFailed
    case encodeFailed
    case visionFailure(String)

    public var errorDescription: String? {
        switch self {
        case .imageDataUnavailable:
            return "Image data could not be read from disk."
        case .noForegroundSubject:
            return "No foreground subject detected."
        case .noBarcodeDetected:
            return "No QR code or barcode found."
        case .renderFailed:
            return "Could not render processed image."
        case .encodeFailed:
            return "Could not encode processed image as PNG."
        case .visionFailure(let detail):
            return "Vision error: \(detail)"
        }
    }
}

/// 100% Offline Apple Vision / Neural Engine image intelligence:
/// - Subject Lift / Background Removal (`VNGenerateForegroundInstanceMaskRequest`, macOS 14+)
/// - QR Code & Barcode Detection (`VNDetectBarcodesRequest`)
public enum VisionImageIntelligence {
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Removes the background of an image using Apple's on-device `VNGenerateForegroundInstanceMaskRequest`
    /// and returns crisp transparent PNG bytes or a typed `VisionImageError`.
    /// Loads raw bytes and uses `VNImageRequestHandler(data:)` so content-addressed `.blob` paths always work cleanly.
    public static func removeBackgroundResult(from imageURL: URL) -> Result<Data, VisionImageError> {
        guard let imageData = try? Data(contentsOf: imageURL, options: .mappedIfSafe),
              !imageData.isEmpty else {
            return .failure(.imageDataUnavailable)
        }
        let handler = VNImageRequestHandler(data: imageData, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
            guard let observation = request.results?.first else {
                return .failure(.noForegroundSubject)
            }
            let instances = observation.allInstances
            guard !instances.isEmpty else {
                return .failure(.noForegroundSubject)
            }

            let maskedBuffer = try observation.generateMaskedImage(
                ofInstances: instances,
                from: handler,
                croppedToInstancesExtent: false
            )
            let ciImage = CIImage(cvPixelBuffer: maskedBuffer)
            guard let cgImage = sharedCIContext.createCGImage(ciImage, from: ciImage.extent) else {
                return .failure(.renderFailed)
            }
            let mutableData = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(
                mutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                return .failure(.encodeFailed)
            }
            CGImageDestinationAddImage(dest, cgImage, nil)
            guard CGImageDestinationFinalize(dest) else {
                return .failure(.encodeFailed)
            }
            return .success(mutableData as Data)
        } catch {
            return .failure(.visionFailure(error.localizedDescription))
        }
    }

    /// Convenience wrapper returning transparent PNG bytes or `nil`.
    public static func removeBackground(from imageURL: URL) -> Data? {
        try? removeBackgroundResult(from: imageURL).get()
    }

    /// Detects QR codes and barcodes in an image offline via `VNDetectBarcodesRequest`,
    /// returning typed errors when image reading or Vision execution fails.
    public static func detectBarcodesResult(in imageURL: URL) -> Result<[String], VisionImageError> {
        guard let imageData = try? Data(contentsOf: imageURL, options: .mappedIfSafe),
              !imageData.isEmpty else {
            return .failure(.imageDataUnavailable)
        }
        let handler = VNImageRequestHandler(data: imageData, options: [:])
        let request = VNDetectBarcodesRequest()
        do {
            try handler.perform([request])
            guard let observations = request.results, !observations.isEmpty else {
                return .failure(.noBarcodeDetected)
            }
            var seen = Set<String>()
            var payloads: [String] = []
            for obs in observations {
                if let payload = obs.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !payload.isEmpty,
                   seen.insert(payload).inserted {
                    payloads.append(payload)
                }
            }
            return payloads.isEmpty ? .failure(.noBarcodeDetected) : .success(payloads)
        } catch {
            return .failure(.visionFailure(error.localizedDescription))
        }
    }

    /// Convenience wrapper returning decoded barcode payloads (empty on none/error).
    public static func detectBarcodes(in imageURL: URL) -> [String] {
        (try? detectBarcodesResult(in: imageURL).get()) ?? []
    }
}
