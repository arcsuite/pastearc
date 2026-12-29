import Foundation
import SwiftUI
import ContentIntelligence
import DesignSystem

@MainActor
@Observable
final class MediaSquisherState {
    var format: ImageOutputFormat = .jpeg
    var scaleFactor: Double = 1.0
    var quality: Double = 0.72
    var crop: MediaCropAspect = .original
    var estimatedBytes: Int?
    var estimateTask: Task<Void, Never>?
    var didJustCopy: Bool = false
    var copyShimmerTrigger: Int = 0
}

/// Non-blocking async CoreGraphics Multi-Format Media Squisher, Resizer & Cropper
/// with 120Hz gliding pill selectors, rolling numeric file-size estimates, and tactile copy morph.
struct InlineMediaSquisherView: View {
    let originalBytes: Int
    let fontScale: CGFloat
    let onPreviewEstimate: (Double, MediaCropAspect, ImageOutputFormat, Double) async -> Int?
    let onCopySquished: (Double, MediaCropAspect, ImageOutputFormat, Double) -> Void

    @State private var state = MediaSquisherState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var formatNamespace
    @Namespace private var scaleNamespace
    @Namespace private var cropNamespace

    private static let selectableFormats: [ImageOutputFormat] = [.jpeg, .png, .heic]
    private static let selectableScales: [(label: String, value: Double)] = [
        ("100%", 1.0), ("50%", 0.5), ("25%", 0.25)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack {
                Label("Inline Media Squisher", systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(TypographyTokens.metadata(scale: fontScale).weight(.semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                Spacer()
                Text(sizeComparisonText)
                    .font(TypographyTokens.metadata(scale: fontScale))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(ColorTokens.accent)
            }

            // Format & Scale Row with Gliding Liquid Glass Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.selectableFormats, id: \.self) { fmt in
                        FilterChipView(
                            title: fmt.displayName,
                            isSelected: state.format == fmt,
                            fontScale: fontScale * 0.92,
                            matchedID: "SquisherFormatPill",
                            namespace: formatNamespace
                        ) {
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                state.format = fmt
                            }
                            scheduleEstimate()
                        }
                    }
                    Divider()
                        .frame(height: 14)
                        .padding(.horizontal, 2)
                    ForEach(Self.selectableScales, id: \.value) { entry in
                        FilterChipView(
                            title: entry.label,
                            isSelected: state.scaleFactor == entry.value,
                            fontScale: fontScale * 0.92,
                            matchedID: "SquisherScalePill",
                            namespace: scaleNamespace
                        ) {
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                state.scaleFactor = entry.value
                            }
                            scheduleEstimate()
                        }
                    }
                }
            }

            if state.format != .png {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Quality \(Int(state.quality * 100))%")
                        .font(TypographyTokens.metadata(scale: fontScale))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 78, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { state.quality },
                            set: { newVal in
                                state.quality = newVal
                                scheduleEstimate()
                            }
                        ),
                        in: 0.15...1.0,
                        step: 0.05
                    )
                    .controlSize(.small)
                    .accessibilityLabel("Image compression quality")
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            HStack(spacing: DesignTokens.Spacing.xs) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        ForEach(MediaCropAspect.allCases) { preset in
                            FilterChipView(
                                title: preset.displayName,
                                isSelected: state.crop == preset,
                                fontScale: fontScale,
                                matchedID: "SquisherCropPill",
                                namespace: cropNamespace
                            ) {
                                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                    state.crop = preset
                                }
                                scheduleEstimate()
                            }
                        }
                    }
                }

                Button {
                    state.copyShimmerTrigger += 1
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        state.didJustCopy = true
                    }
                    onCopySquished(state.quality, state.crop, state.format, state.scaleFactor)
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1100))
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            state.didJustCopy = false
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        if state.didJustCopy {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                        Text(state.didJustCopy ? "Copied" : "Copy \(state.format.displayName)")
                            .contentTransition(.interpolate)
                    }
                }
                .nativeProminentCapsuleButton()
                .tint(state.didJustCopy ? Color(nsColor: .systemGreen) : ColorTokens.accent)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .background(ColorTokens.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                .strokeBorder(ColorTokens.hairlineBorder, lineWidth: DesignTokens.Stroke.hairline)
        )
        .overlay(GentlemanActionShimmerOverlay(trigger: state.copyShimmerTrigger, tint: Color(nsColor: .systemGreen), cornerRadius: DesignTokens.Radius.card))
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.format == .png)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.estimatedBytes)
        .onAppear {
            if state.estimatedBytes == nil {
                scheduleEstimate()
            }
        }
        .onDisappear {
            state.estimateTask?.cancel()
        }
    }

    private func scheduleEstimate() {
        let q = state.quality
        let c = state.crop
        let f = state.format
        let s = state.scaleFactor
        state.estimateTask?.cancel()
        state.estimateTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let bytes = await onPreviewEstimate(q, c, f, s)
            guard !Task.isCancelled else { return }
            state.estimatedBytes = bytes
        }
    }

    private var sizeComparisonText: String {
        let orig = ByteCountFormatter.string(fromByteCount: Int64(originalBytes), countStyle: .file)
        if let est = state.estimatedBytes {
            let compressed = ByteCountFormatter.string(fromByteCount: Int64(est), countStyle: .file)
            return "\(orig) → \(compressed)"
        }
        return orig
    }
}
