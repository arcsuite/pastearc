import Foundation
import ImageIO
import Vision

/// On-device Apple Vision OCR engine running strictly off the Main Thread.
/// Enforces a FIFO concurrency-1 serialization gate and downsamples large screenshots
/// before recognition so burst captures never spike peak RAM.
public actor VisionOCREngine {
    private var isRecognizing = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    private func withSerializedOCR<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        if isRecognizing {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        isRecognizing = true
        defer {
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.resume()
            } else {
                isRecognizing = false
            }
        }
        return try await body()
    }

    /// Extracts text directly from an on-disk image URL using capped pixel resolution.
    public func recognizeText(at imageURL: URL, maxPixelDimension: Int = 2_048) async throws -> String {
        try await withSerializedOCR {
            try await Task.detached(priority: .utility) {
                try autoreleasepool {
                    guard let cgImage = Self.loadCappedCGImage(from: imageURL, maxPixelDimension: maxPixelDimension) else {
                        return ""
                    }
                    return try Self.performVisionOCR(on: cgImage)
                }
            }.value
        }
    }

    /// Extracts text from an in-memory CGImage (used by unit tests and live captures).
    public func recognizeText(in cgImage: CGImage) async throws -> String {
        try await withSerializedOCR {
            try await Task.detached(priority: .utility) {
                try autoreleasepool {
                    try Self.performVisionOCR(on: cgImage)
                }
            }.value
        }
    }

    private static func loadCappedCGImage(from url: URL, maxPixelDimension: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    private static func performVisionOCR(on cgImage: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        // Prioritize the user's preferred macOS languages plus bilingual English/Arabic-script fallbacks
        // supported by this Vision revision so screenshots resolve accurately offline.
        if let supported = try? request.supportedRecognitionLanguages(), !supported.isEmpty {
            let supportedSet = Set(supported)
            var preferred: [String] = []
            let candidates = Locale.preferredLanguages + ["en-US", "fa-IR", "ar-SA"]
            for lang in candidates {
                if supportedSet.contains(lang) {
                    if !preferred.contains(lang) { preferred.append(lang) }
                } else {
                    let base = String(lang.prefix(while: { $0 != "-" && $0 != "_" })).lowercased()
                    if let match = supported.first(where: { $0.lowercased().hasPrefix(base) }),
                       !preferred.contains(match) {
                        preferred.append(match)
                    }
                }
            }
            if !preferred.isEmpty {
                request.recognitionLanguages = preferred
            }
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let lines = (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first?.string
        }
        return lines.joined(separator: "\n")
    }
}
