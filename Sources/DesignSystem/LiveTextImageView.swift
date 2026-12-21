import AppKit
import SwiftUI
import VisionKit

/// Native Apple `VisionKit` Live Text image viewer (`ImageAnalysisOverlayView`).
/// Enables direct text selection, link/phone interaction, and subject copy right inside PasteArc's Lightbox.
public struct LiveTextImageView: NSViewRepresentable {
    public let image: NSImage

    public init(image: NSImage) {
        self.image = image
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> LiveTextContainerNSView {
        let container = LiveTextContainerNSView()
        container.configure(with: image, coordinator: context.coordinator)
        return container
    }

    public func updateNSView(_ nsView: LiveTextContainerNSView, context: Context) {
        nsView.configure(with: image, coordinator: context.coordinator)
    }

    @MainActor
    public final class Coordinator {
        private let analyzer = ImageAnalyzer()
        private var currentImageID: ObjectIdentifier?
        private var analysisTask: Task<Void, Never>?

        func analyze(image: NSImage, for overlay: ImageAnalysisOverlayView) {
            let id = ObjectIdentifier(image)
            guard currentImageID != id else { return }
            currentImageID = id
            analysisTask?.cancel()
            overlay.analysis = nil

            guard ImageAnalyzer.isSupported else { return }
            let imageCopy = image
            analysisTask = Task { @MainActor [weak self, weak overlay] in
                guard let self, let overlay else { return }
                let config = ImageAnalyzer.Configuration([.text, .machineReadableCode])
                if let analysis = try? await self.analyzer.analyze(imageCopy, orientation: .up, configuration: config),
                   !Task.isCancelled {
                    overlay.analysis = analysis
                }
            }
        }
    }

    public final class LiveTextContainerNSView: NSView {
        private let imageView = NSImageView()
        private let overlayView = ImageAnalysisOverlayView()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.cornerRadius = 12
            layer?.masksToBounds = true

            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.imageAlignment = .alignCenter
            imageView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(imageView)

            overlayView.trackingImageView = imageView
            overlayView.preferredInteractionTypes = [.automatic]
            overlayView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(overlayView)

            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
                overlayView.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
                overlayView.trailingAnchor.constraint(equalTo: imageView.trailingAnchor),
                overlayView.topAnchor.constraint(equalTo: imageView.topAnchor),
                overlayView.bottomAnchor.constraint(equalTo: imageView.bottomAnchor)
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func configure(with image: NSImage, coordinator: Coordinator) {
            if imageView.image !== image {
                imageView.image = image
            }
            coordinator.analyze(image: image, for: overlayView)
        }
    }
}
