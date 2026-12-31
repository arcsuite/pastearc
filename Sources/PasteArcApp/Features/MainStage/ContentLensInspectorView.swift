import AppKit
import SwiftUI
#if canImport(Translation)
import Translation
#endif
import CoreModels
import ContentIntelligence
import DesignSystem
import PasteDispatch
import PlatformServices

/// Progressive-disclosure local state for Content Lens so advanced image tools,
/// QR previews, and in-place Quick Edit stay calm and never jump views.
@MainActor
@Observable
final class ContentLensLocalState {
    enum ImageStudioTool: Equatable {
        case none
        case colorDNA
        case squisher
        case ocr
    }

    var activeImageTool: ImageStudioTool = .none
    var showQRPreview: Bool = false
    var showTranslationSheet: Bool = false
    var draftTitle: String = ""
    var draftBody: String = ""
    var loadedItemID: UUID?
    var lastCopiedKey: String? = nil
    private var copyPulseTask: Task<Void, Never>?

    func sync(with item: ClipItem) {
        guard loadedItemID != item.id else { return }
        loadedItemID = item.id
        activeImageTool = .none
        showQRPreview = false
        showTranslationSheet = false
        cancelCopyPulse()
        draftTitle = item.title ?? ""
        draftBody = item.plainTextPreview
    }

    func triggerCopyPulse(key: String) {
        copyPulseTask?.cancel()
        lastCopiedKey = key
        copyPulseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(950))
            guard !Task.isCancelled, let self else { return }
            if self.lastCopiedKey == key {
                self.lastCopiedKey = nil
            }
            self.copyPulseTask = nil
        }
    }

    func cancelCopyPulse() {
        copyPulseTask?.cancel()
        copyPulseTask = nil
        lastCopiedKey = nil
    }
}

/// Unified Smart Content Lens & Studio Inspector:
/// - Clean responsive header (no overflow at 130% text scale or narrow widths)
/// - In-place Quick Edit without jarring view-mode switches
/// - Dedicated File Inspector for `.file` clips (never shows irrelevant text transforms)
/// - Progressive disclosure for Image tools (Color DNA, Media Squisher, Vision OCR)
/// - Non-dismissing sub-asset copy so users can grab multiple swatches/transforms cleanly.
struct ContentLensInspectorView: View {
    let item: ClipItem
    let report: ContentLensReport
    let thumbnail: NSImage?
    let colorDNA: ColorDNAReport
    let fontScale: CGFloat
    var showScrollbars: Bool = false
    @Binding var isEditingInline: Bool
    var isOCRInProgress: Bool = false
    var onCopyPrimary: () -> Void = {}
    var onSaveInlineEdit: (String?, String, Bool) -> Void = { _, _, _ in }
    var onQuickLook: () -> Void = {}
    var onShare: () -> Void = {}
    var onOpenLightbox: () -> Void = {}
    var onRemoveBackground: () -> Void = {}
    var onScanQR: () -> Void = {}
    var onCopyQRCode: () -> Void = {}
    var onAddCalendarEvent: (Date, String) -> Void = { _, _ in }
    var isSpeaking: Bool = false
    var onToggleSpeak: () -> Void = {}
    var onFixSpelling: () -> Void = {}
    var onRunOCR: () -> Void = {}
    var onGhostType: () -> Void = {}
    @State private var localState = ContentLensLocalState()
    var onSaveColorClip: (ColorValue) -> Void = { _ in }
    var onSaveAllPaletteClips: () -> Void = {}
    var airClipEnabled: Bool = true
    var onPinToAir: () -> Void = {}
    let onCopyPlain: () -> Void
    let onApplyTransform: (TextTransformation) -> Void
    let onCopyCustom: (String, String) -> Void
    let onSaveImageAs: () -> Void
    let onEstimateSquish: (Double, MediaCropAspect, ImageOutputFormat, Double) async -> Int?
    let onCopySquished: (Double, MediaCropAspect, ImageOutputFormat, Double) -> Void
    let onClose: () -> Void

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                headerBar

                metricsStrip

                if isEditingInline {
                    inlineEditorSection
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else {
                    if item.kind == .image {
                        imageStudioSection
                    } else if item.kind == .file {
                        fileInspectorSection
                    } else {
                        if let color = report.detectedColor {
                            colorConversionsSection(color)
                        }

                        if localState.showQRPreview && item.sensitivity != .sensitiveSecret {
                            qrCodePreviewSection
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        }

                        if let ts = report.detectedTimestamp, item.sensitivity != .sensitiveSecret {
                            detectedTimestampSection(ts)
                        }

                        if !report.detectedEntities.isEmpty && item.sensitivity != .sensitiveSecret {
                            detectedEntitiesSection
                        }

                        let displayText = item.sensitivity == .sensitiveSecret ? "Ephemeral Glass Vault (Protected)" : item.plainTextPreview
                        let isCodeClip = item.sensitivity != .sensitiveSecret
                            && (item.kind == .code || (report.detectedLanguage != .unknown && report.detectedLanguage != .markdown))
                        let isMarkdownClip = item.sensitivity != .sensitiveSecret
                            && !isCodeClip
                            && item.kind != .url
                            && (report.detectedLanguage == .markdown || MarkdownDetector.looksLikeMarkdown(displayText))

                        Group {
                            if isCodeClip {
                                RichCodePreviewView(
                                    code: displayText,
                                    language: report.detectedLanguage,
                                    fontScale: fontScale
                                )
                            } else if isMarkdownClip {
                                MarkdownClipStageView(
                                    text: displayText,
                                    fontScale: fontScale,
                                    forceLTR: false
                                )
                            } else {
                                let forceLTR = item.sensitivity == .sensitiveSecret || item.kind == .code || item.kind == .url || report.detectedLanguage != .unknown
                                let isRTL = !forceLTR && BilingualFontEngine.prefersRightToLeft(displayText)
                                BilingualParagraphsView(
                                    text: displayText,
                                    font: report.detectedLanguage == .unknown
                                        ? BilingualFontEngine.font(for: displayText, size: 13 * fontScale)
                                        : TypographyTokens.codeSnippet(scale: fontScale),
                                    color: ColorTokens.primaryText,
                                    lineSpacing: isRTL ? 5 : 3.5,
                                    forceLTR: forceLTR,
                                    textSelectionEnabled: true
                                )
                            }
                        }
                        .padding(DesignTokens.Spacing.sm)
                        .background(ColorTokens.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous))

                        if item.sensitivity != .sensitiveSecret {
                            transformationsSection
                        }
                    }
                }
            }
            .padding(18)
            .background(ScrollViewPanBridge(axis: .vertical, showScrollbar: showScrollbars))
        }
        .onAppear { localState.sync(with: item) }
        .onDisappear {
            isEditingInline = false
            localState.cancelCopyPulse()
        }
        .onChange(of: item.id) { _, _ in
            isEditingInline = false
            localState.sync(with: item)
        }
        .onChange(of: isEditingInline) { _, editing in
            if editing {
                localState.draftTitle = item.title ?? ""
                localState.draftBody = item.plainTextPreview
            }
        }
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: localState.activeImageTool)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isEditingInline)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: localState.showQRPreview)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: localState.lastCopiedKey)
        .nativeTranslationSheet(
            isPresented: Binding(
                get: { localState.showTranslationSheet },
                set: { localState.showTranslationSheet = $0 }
            ),
            text: item.plainTextPreview
        )
    }

    private func copyWithPulse(key: String, value: String, feedback: String) {
        HapticDetentEngine.stampConfirm()
        localState.triggerCopyPulse(key: key)
        onCopyCustom(value, feedback)
    }

    // MARK: - Responsive Clean Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Label(headerTitle, systemImage: "sparkles")
                .font(TypographyTokens.panelTitle(scale: fontScale))
                .foregroundStyle(ColorTokens.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Spacer(minLength: 6)

            if item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file {
                Button {
                    localState.draftTitle = item.title ?? ""
                    localState.draftBody = item.plainTextPreview
                    isEditingInline.toggle()
                } label: {
                    Label(isEditingInline ? "Done" : "Edit", systemImage: isEditingInline ? "checkmark" : "pencil")
                        .font(.system(size: 11.5 * fontScale, weight: .medium))
                }
                .nativeGlassCapsuleButton()
                .controlSize(.mini)
                .accessibilityLabel("Edit clip in place without leaving Content Lens (⌘E)")
                .help("Edit clip in place without leaving Content Lens (⌘E)")
            }

            if airClipEnabled && item.sensitivity != .sensitiveSecret {
                Button(action: onPinToAir) {
                    Label("Air", systemImage: "macwindow.on.rectangle")
                        .font(.system(size: 11.5 * fontScale, weight: .medium))
                }
                .nativeGlassCapsuleButton()
                .controlSize(.mini)
                .accessibilityLabel("Pin to Air (Float on Screen)")
                .help("Pin to Air (⇧⌘P)")
            }

            if item.sensitivity != .sensitiveSecret {
                moreToolsMenu
            }

            Button(action: onCopyPrimary) {
                Label("Paste", systemImage: "doc.on.clipboard")
                    .font(.system(size: 11.5 * fontScale, weight: .semibold))
            }
            .nativeProminentCapsuleButton()
            .controlSize(.mini)

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(ColorTokens.secondaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Inspector")
        }
    }

    private var headerTitle: String {
        switch item.kind {
        case .image: return "Image Lens"
        case .file: return "File Inspector"
        default: return "Content Lens"
        }
    }

    private var moreToolsMenu: some View {
        Menu {
            if item.kind == .image {
                Button(action: onRemoveBackground) {
                    Label("Remove Background (PNG)", systemImage: "person.and.background.dotted")
                }
                Button(action: onScanQR) {
                    Label("Scan QR / Barcode", systemImage: "qrcode.viewfinder")
                }
                Button(action: onSaveImageAs) {
                    Label("Save Image As…", systemImage: "square.and.arrow.down")
                }
                Divider()
            } else if item.kind != .file {
                Button(action: onToggleSpeak) {
                    Label(isSpeaking ? "Stop Speaking" : "Speak Aloud", systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2")
                }
                Button {
                    localState.showQRPreview.toggle()
                } label: {
                    Label(localState.showQRPreview ? "Hide QR Code" : "Generate QR Code", systemImage: "qrcode")
                }
                if #available(macOS 15.0, *) {
                    Button {
                        localState.showTranslationSheet = true
                    } label: {
                        Label("Translate Offline…", systemImage: "translate")
                    }
                }
                #if DIRECT_DISTRIBUTION
                Button(action: onGhostType) {
                    Label("Ghost Type (⌃↵)", systemImage: "keyboard")
                }
                #endif
                Divider()
            }

            Button(action: onQuickLook) {
                Label("Quick Look Preview", systemImage: "eye")
            }
            Button(action: onShare) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(ColorTokens.secondaryText)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .labelStyle(.titleAndIcon)
        .fixedSize()
        .accessibilityLabel("More Tools & Actions")
        .help("More Tools & Actions")
    }

    // MARK: - In-Place Quick Edit (Zero View-Mode Jump)

    private var inlineEditorSection: some View {
        let titleIsRTL = BilingualFontEngine.prefersRightToLeft(localState.draftTitle)
        let bodyIsRTL = item.kind != .code && BilingualFontEngine.prefersRightToLeft(localState.draftBody)
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Optional title…", text: Binding(
                get: { localState.draftTitle },
                set: { localState.draftTitle = $0 }
            ))
            .textFieldStyle(.plain)
            .font(BilingualFontEngine.font(for: localState.draftTitle, size: 13 * fontScale, weight: .medium))
            .environment(\.layoutDirection, titleIsRTL ? .rightToLeft : .leftToRight)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            TextEditor(text: Binding(
                get: { localState.draftBody },
                set: { localState.draftBody = $0 }
            ))
            .font(item.kind == .code
                ? .system(size: 13 * fontScale, design: .monospaced)
                : BilingualFontEngine.font(for: localState.draftBody, size: 13 * fontScale))
            .environment(\.layoutDirection, bodyIsRTL ? .rightToLeft : .leftToRight)
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(minHeight: 140)

            HStack(spacing: 8) {
                Button {
                    onSaveInlineEdit(localState.draftTitle, localState.draftBody, true)
                    isEditingInline = false
                } label: {
                    Text("Save & Paste")
                        .font(.system(size: 11.5 * fontScale, weight: .semibold))
                }
                .nativeProminentCapsuleButton()
                .controlSize(.small)

                Button {
                    onSaveInlineEdit(localState.draftTitle, localState.draftBody, false)
                    isEditingInline = false
                } label: {
                    Text("Save Only")
                        .font(.system(size: 11.5 * fontScale, weight: .medium))
                }
                .nativeGlassCapsuleButton()
                .controlSize(.small)

                Spacer()

                Button("Cancel") {
                    isEditingInline = false
                }
                .nativeGlassCapsuleButton()
                .controlSize(.small)
            }
        }
    }

    // MARK: - Image Studio with Progressive Disclosure

    private var imageStudioSection: some View {
        let hasOCR = !(item.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return VStack(alignment: .leading, spacing: 12) {
            if let thumbnail {
                ZStack(alignment: .topTrailing) {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 200)
                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous))
                        .overlay(OCRScanLaserOverlay(isActive: isOCRInProgress, cornerRadius: DesignTokens.Radius.card))
                        .onTapGesture(perform: onOpenLightbox)

                    Button(action: onOpenLightbox) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Color.black.opacity(0.55))
                            .clipShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .padding(8)
                    .accessibilityLabel("Open Full-Size Lightbox")
                    .help("Open Full-Size Lightbox")
                }
            }

            // Compact Progressive-Disclosure Studio Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    // 1. Compress / Resize Pill
                    Button {
                        localState.activeImageTool = (localState.activeImageTool == .squisher) ? .none : .squisher
                    } label: {
                        Label("Compress & Resize", systemImage: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 11 * fontScale, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(localState.activeImageTool == .squisher ? ColorTokens.accent.opacity(0.18) : Color.primary.opacity(0.06))
                            .foregroundStyle(localState.activeImageTool == .squisher ? ColorTokens.accent : ColorTokens.primaryText)
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(localState.activeImageTool == .squisher ? ColorTokens.accent.opacity(0.45) : ColorTokens.hairlineBorder, lineWidth: 0.7))
                    }
                    .buttonStyle(TactilePressButtonStyle())

                    // 2. Color DNA Pill (with miniature preview dots)
                    Button {
                        localState.activeImageTool = (localState.activeImageTool == .colorDNA) ? .none : .colorDNA
                    } label: {
                        HStack(spacing: 5) {
                            if !colorDNA.swatches.isEmpty {
                                HStack(spacing: -2) {
                                    ForEach(colorDNA.swatches.prefix(4)) { swatch in
                                        Circle()
                                            .fill(Color(red: swatch.color.red, green: swatch.color.green, blue: swatch.color.blue))
                                            .frame(width: 9, height: 9)
                                            .overlay(Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 0.5))
                                    }
                                }
                            } else {
                                Image(systemName: "paintpalette")
                                    .font(.system(size: 10.5))
                            }
                            Text("Color DNA")
                                .font(.system(size: 11 * fontScale, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(localState.activeImageTool == .colorDNA ? ColorTokens.accent.opacity(0.18) : Color.primary.opacity(0.06))
                        .foregroundStyle(localState.activeImageTool == .colorDNA ? ColorTokens.accent : ColorTokens.primaryText)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(localState.activeImageTool == .colorDNA ? ColorTokens.accent.opacity(0.45) : ColorTokens.hairlineBorder, lineWidth: 0.7))
                    }
                    .buttonStyle(TactilePressButtonStyle())

                    // 3. OCR Text Pill
                    Button {
                        if hasOCR {
                            localState.activeImageTool = (localState.activeImageTool == .ocr) ? .none : .ocr
                        } else if !isOCRInProgress {
                            localState.activeImageTool = .ocr
                            onRunOCR()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isOCRInProgress {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "text.viewfinder")
                                    .font(.system(size: 10.5))
                            }
                            Text(hasOCR ? "OCR Text" : (isOCRInProgress ? "Scanning…" : "Extract Text"))
                                .font(.system(size: 11 * fontScale, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(localState.activeImageTool == .ocr ? ColorTokens.accent.opacity(0.18) : Color.primary.opacity(0.06))
                        .foregroundStyle(localState.activeImageTool == .ocr ? ColorTokens.accent : ColorTokens.primaryText)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(localState.activeImageTool == .ocr ? ColorTokens.accent.opacity(0.45) : ColorTokens.hairlineBorder, lineWidth: 0.7))
                    }
                    .buttonStyle(TactilePressButtonStyle())

                    // 4. Quick Remove BG Pill
                    Button(action: onRemoveBackground) {
                        Label("Remove BG", systemImage: "person.and.background.dotted")
                            .font(.system(size: 11 * fontScale, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(Color.primary.opacity(0.06))
                            .foregroundStyle(ColorTokens.primaryText)
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.7))
                    }
                    .buttonStyle(TactilePressButtonStyle())
                }
            }

            // Expanded Studio Tool (On-Demand Only — Zero Initial Clutter or Wasted CPU)
            switch localState.activeImageTool {
            case .none:
                EmptyView()
            case .squisher:
                InlineMediaSquisherView(
                    originalBytes: item.payloadByteSize,
                    fontScale: fontScale,
                    onPreviewEstimate: onEstimateSquish,
                    onCopySquished: onCopySquished
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            case .colorDNA:
                if !colorDNA.isEmpty {
                    colorDNAStudioSection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Extracting Color DNA…")
                            .font(TypographyTokens.metadata(scale: fontScale))
                            .foregroundStyle(ColorTokens.secondaryText)
                    }
                    .padding(10)
                }
            case .ocr:
                if let ocr = item.ocrText, !ocr.isEmpty {
                    ocrSection(ocr)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if isOCRInProgress {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Extracting text on-device (Apple Vision)…")
                            .font(TypographyTokens.metadata(scale: fontScale))
                            .foregroundStyle(ColorTokens.secondaryText)
                    }
                    .padding(10)
                }
            }
        }
    }

    // MARK: - Dedicated File Inspector (Replaces Irrelevant Text Transforms)

    private var fileInspectorSection: some View {
        let urls = FileVisualMetadataCache.shared.urls(for: item)
        let primaryMeta = urls.first.map { FileVisualMetadataCache.shared.metadata(for: $0) }
        return VStack(alignment: .leading, spacing: 12) {
            if urls.count == 1, let meta = primaryMeta, let qlThumb = meta.quickLookThumbnail {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(meta.accentColor.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(meta.accentColor.opacity(0.18), lineWidth: 0.75))
                    Image(nsImage: qlThumb)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 150)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .padding(10)
                }
                .frame(height: 170)
            }

            ForEach(urls, id: \.absoluteString) { url in
                let meta = FileVisualMetadataCache.shared.metadata(for: url)
                let accent = meta.accentColor
                HStack(spacing: 12) {
                    Image(nsImage: meta.systemIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 38, height: 38)
                        .saturation(meta.exists ? 1.0 : 0.25)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(meta.displayName)
                                .font(.system(size: 13 * fontScale, weight: .semibold))
                                .foregroundStyle(meta.exists ? ColorTokens.primaryText : ColorTokens.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Text(meta.extensionBadge)
                                .font(.system(size: 9 * fontScale, weight: .bold, design: .rounded))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(accent.opacity(0.14))
                                .clipShape(Capsule())

                            if !meta.exists {
                                Text("Missing")
                                    .font(.system(size: 9 * fontScale, weight: .semibold))
                                    .foregroundStyle(ColorTokens.sensitiveWarning)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(ColorTokens.sensitiveWarning.opacity(0.14))
                                    .clipShape(Capsule())
                            }
                        }

                        Text(url.path)
                            .font(.system(size: 10.5 * fontScale, design: .monospaced))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .lineLimit(2)
                            .truncationMode(.middle)

                        HStack(spacing: 6) {
                            if !meta.compactMetaLine.isEmpty {
                                Text(meta.compactMetaLine)
                            }
                            if let modifiedDate = meta.modifiedDate {
                                Text("·")
                                Text("Modified \(RelativeTimeFormatter.string(for: modifiedDate))")
                            }
                        }
                        .font(.system(size: 10.5 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                    }
                    Spacer()
                }
                .padding(11)
                .background(accent.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(accent.opacity(0.16), lineWidth: 0.7))
            }

            if let first = urls.first {
                let firstExists = primaryMeta?.exists ?? false
                HStack(spacing: 8) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting(urls)
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                            .font(.system(size: 11.5 * fontScale, weight: .medium))
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                    .disabled(!firstExists)

                    if urls.count == 1 {
                        Button {
                            NSWorkspace.shared.open(first)
                        } label: {
                            Label(primaryMeta?.isApplication == true ? "Launch" : "Open", systemImage: "arrow.up.right.square")
                                .font(.system(size: 11.5 * fontScale, weight: .medium))
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .disabled(!firstExists)
                    }

                    let pathCopied = localState.lastCopiedKey == "file.path"
                    Button {
                        copyWithPulse(key: "file.path", value: urls.map(\.path).joined(separator: "\n"), feedback: "Copied File Path")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: pathCopied ? "checkmark" : "doc.on.doc")
                                .contentTransition(.symbolEffect(.replace))
                            Text(pathCopied ? "Copied" : "Copy Path")
                                .contentTransition(.interpolate)
                        }
                        .font(.system(size: 11.5 * fontScale, weight: .medium))
                        .foregroundStyle(pathCopied ? Color(nsColor: .systemGreen) : ColorTokens.primaryText)
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var qrCodePreviewSection: some View {
        let trimmed = item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        let byteCount = trimmed.data(using: .utf8)?.count ?? 0
        if let qrImage = QRCodeGenerator.generateNSImage(from: trimmed, dimension: 320) {
            HStack(spacing: 14) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 116, height: 116)
                    .padding(8)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.10), radius: 6, y: 2)

                VStack(alignment: .leading, spacing: 6) {
                    Label("Send to Phone (Offline QR)", systemImage: "qrcode")
                        .font(.system(size: 12.5 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Text("Scan directly with your iPhone or Android camera, or copy a crisp 512×512 PNG (\(byteCount) B).")
                        .font(TypographyTokens.metadata(scale: fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: onCopyQRCode) {
                        Label("Copy QR PNG", systemImage: "doc.on.doc")
                            .font(.system(size: 11 * fontScale, weight: .medium))
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color.primary.opacity(0.035))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.75)
            )
        } else if byteCount > QRCodeGenerator.maxPayloadBytes {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(ColorTokens.sensitiveWarning)
                Text("Too large for QR Code (\(byteCount) B · max \(QRCodeGenerator.maxPayloadBytes) B).")
                    .font(TypographyTokens.metadata(scale: fontScale))
                    .foregroundStyle(ColorTokens.secondaryText)
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color.primary.opacity(0.035))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.75)
            )
        }
    }

    private var colorDNAStudioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Color DNA", systemImage: "paintpalette.fill")
                    .font(.system(size: 12 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                Spacer()
                Button(action: onSaveAllPaletteClips) {
                    Label("Add All to Clipboard", systemImage: "plus.square.on.square")
                        .font(.system(size: 10.5 * fontScale, weight: .medium))
                }
                .nativeGlassCapsuleButton()
                .controlSize(.mini)
                .accessibilityLabel("Save each extracted color as an independent clipboard item")
                .help("Save each extracted color as an independent clipboard item")
            }

            GeometryReader { geo in
                let spacing: CGFloat = 1.5
                let totalSpacing = spacing * CGFloat(max(0, colorDNA.swatches.count - 1))
                let usableWidth = max(0, geo.size.width - totalSpacing)
                let rawWeights = colorDNA.swatches.map { max(0.08, $0.dominance) }
                let totalWeight = max(0.001, rawWeights.reduce(0, +))
                HStack(spacing: spacing) {
                    ForEach(Array(colorDNA.swatches.enumerated()), id: \.element.id) { idx, swatch in
                        let swiftColor = Color(red: swatch.color.red, green: swatch.color.green, blue: swatch.color.blue)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(swiftColor)
                            .frame(width: max(4, usableWidth * (rawWeights[idx] / totalWeight)))
                            .help("\(swatch.roleName) · \(swatch.color.hexString) (\(swatch.percentageString))")
                    }
                }
            }
            .frame(height: 12)
            .clipShape(Capsule())

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 8)], spacing: 8) {
                ForEach(colorDNA.swatches) { swatch in
                    let swiftColor = Color(red: swatch.color.red, green: swatch.color.green, blue: swatch.color.blue)
                    let fg: Color = swatch.color.prefersDarkForeground ? .black : .white
                    let swatchKey = "dna.swatch.\(swatch.color.hexString)"
                    let isCopied = localState.lastCopiedKey == swatchKey
                    HStack(spacing: 6) {
                        Button {
                            copyWithPulse(key: swatchKey, value: swatch.color.hexString, feedback: "Copied \(swatch.color.hexString)")
                        } label: {
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(swiftColor)
                                    .frame(width: 24, height: 24)
                                    .overlay {
                                        if isCopied {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(fg)
                                                .contentTransition(.symbolEffect(.replace))
                                        } else {
                                            Text(swatch.percentageString)
                                                .font(.system(size: 7.5, weight: .bold, design: .rounded))
                                                .foregroundStyle(fg)
                                        }
                                    }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(isCopied ? "Copied" : swatch.color.hexString)
                                        .font(.system(size: 10.5 * fontScale, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(isCopied ? Color(nsColor: .systemGreen) : ColorTokens.primaryText)
                                        .contentTransition(.interpolate)
                                    Text(swatch.roleName)
                                        .font(.system(size: 9 * fontScale))
                                        .foregroundStyle(ColorTokens.secondaryText)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("Copy \(swatch.color.hexString) · \(swatch.color.oklchString)")

                        Spacer(minLength: 2)

                        Button {
                            onSaveColorClip(swatch.color)
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(ColorTokens.accent)
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .accessibilityLabel("Save \(swatch.color.hexString) as an independent clip")
                        .help("Save \(swatch.color.hexString) as an independent clip")
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(ColorTokens.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(isCopied ? Color(nsColor: .systemGreen).opacity(0.65) : ColorTokens.hairlineBorder, lineWidth: isCopied ? 1.0 : 0.7)
                    )
                }
            }

            if !colorDNA.gradients.isEmpty {
                HStack(spacing: 8) {
                    ForEach(colorDNA.gradients) { grad in
                        let gradColors = grad.colors.map { Color(red: $0.red, green: $0.green, blue: $0.blue) }
                        let gradKey = "dna.grad.\(grad.name)"
                        let gradCopied = localState.lastCopiedKey == gradKey
                        Button {
                            copyWithPulse(key: gradKey, value: grad.cssValue, feedback: "Copied \(grad.name) CSS Gradient")
                        } label: {
                            ZStack(alignment: .bottomLeading) {
                                LinearGradient(colors: gradColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                                HStack(spacing: 4) {
                                    if gradCopied {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9, weight: .bold))
                                            .contentTransition(.symbolEffect(.replace))
                                    }
                                    Text(gradCopied ? "Copied CSS" : grad.name)
                                        .font(.system(size: 9.5 * fontScale, weight: .semibold))
                                        .contentTransition(.interpolate)
                                }
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                            }
                            .frame(height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.white.opacity(gradCopied ? 0.65 : 0.22), lineWidth: gradCopied ? 1.1 : 0.7)
                            )
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("Copy CSS: \(grad.cssValue)")
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ColorDNAExportFormat.allCases) { format in
                        let fmtKey = "dna.export.\(format.rawValue)"
                        let isCopied = localState.lastCopiedKey == fmtKey
                        FilterChipView(
                            title: isCopied ? "Copied" : format.shortLabel,
                            symbolName: isCopied ? "checkmark" : "square.and.arrow.up",
                            isSelected: isCopied,
                            fontScale: fontScale
                        ) {
                            let code = colorDNA.export(as: format)
                            copyWithPulse(key: fmtKey, value: code, feedback: "Copied Color DNA (\(format.shortLabel))")
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.75)
        )
    }

    private func detectedTimestampSection(_ ts: DetectedTimestamp) -> some View {
        let formatLabel = ts.rawValue.contains("-") ? "ISO-8601" : (ts.isMilliseconds ? "Unix Epoch (ms)" : "Unix Epoch (s)")
        let highContrast = colorSchemeContrast == .increased
        let localCopied = localState.lastCopiedKey == "ts.local"
        let utcCopied = localState.lastCopiedKey == "ts.utc"
        let relCopied = localState.lastCopiedKey == "ts.rel"
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label("Timestamp Preview", systemImage: "clock.badge.checkmark")
                    .font(.system(size: 11.5 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(1)
                Text(formatLabel)
                    .font(.system(size: 9.5 * fontScale, weight: .medium, design: .rounded))
                    .foregroundStyle(ColorTokens.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(ColorTokens.accent.opacity(highContrast ? 0.22 : 0.12))
                    .clipShape(Capsule())
                Spacer(minLength: 4)
                Text(ts.relativeFormatted)
                    .font(.system(size: 10.5 * fontScale, weight: .medium))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Text(ts.localFormatted)
                .font(.system(size: 13 * fontScale, weight: .semibold, design: .rounded))
                .foregroundStyle(ColorTokens.primaryText)
                .textSelection(.enabled)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    FilterChipView(
                        title: localCopied ? "Copied" : "Copy Local",
                        symbolName: localCopied ? "checkmark" : "calendar.badge.clock",
                        isSelected: localCopied,
                        fontScale: fontScale
                    ) {
                        copyWithPulse(key: "ts.local", value: ts.localFormatted, feedback: "Copied Local Date")
                    }
                    .accessibilityLabel("Copy local timestamp \(ts.localFormatted)")

                    FilterChipView(
                        title: utcCopied ? "Copied" : "UTC ISO-8601",
                        symbolName: utcCopied ? "checkmark" : "globe",
                        isSelected: utcCopied,
                        fontScale: fontScale
                    ) {
                        copyWithPulse(key: "ts.utc", value: ts.iso8601UTC, feedback: "Copied UTC ISO-8601")
                    }
                    .accessibilityLabel("Copy UTC ISO-8601 timestamp \(ts.iso8601UTC)")

                    FilterChipView(
                        title: relCopied ? "Copied" : "Relative",
                        symbolName: relCopied ? "checkmark" : "clock.arrow.circlepath",
                        isSelected: relCopied,
                        fontScale: fontScale
                    ) {
                        copyWithPulse(key: "ts.rel", value: ts.relativeFormatted, feedback: "Copied Relative Time")
                    }
                    .accessibilityLabel("Copy relative time \(ts.relativeFormatted)")
                }
            }
        }
        .padding(10)
        .background(ColorTokens.accent.opacity(highContrast ? 0.12 : 0.055))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ColorTokens.accent.opacity(highContrast ? 0.58 : 0.18), lineWidth: highContrast ? 1.2 : 0.75)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Detected timestamp: \(ts.localFormatted), \(ts.relativeFormatted)")
    }

    private var detectedEntitiesSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text("Detected Data")
                .font(TypographyTokens.metadata(scale: fontScale))
                .foregroundStyle(ColorTokens.secondaryText)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(report.detectedEntities) { entity in
                        let entKey = "entity.\(entity.id)"
                        let entCopied = localState.lastCopiedKey == entKey
                        HStack(spacing: 4) {
                            FilterChipView(
                                title: entCopied ? "Copied \(entity.kind.displayName)" : "\(entity.kind.displayName): \(entity.value.prefix(28))",
                                symbolName: entCopied ? "checkmark" : entity.kind.symbolName,
                                isSelected: entCopied,
                                fontScale: fontScale
                            ) {
                                copyWithPulse(key: entKey, value: entity.value, feedback: "Copied \(entity.kind.displayName)")
                            }
                            if entity.kind == .date, let detectedDate = entity.detectedDate {
                                Button {
                                    let eventTitle = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                                    let fallbackTitle = String(item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
                                    onAddCalendarEvent(detectedDate, (eventTitle?.isEmpty == false ? eventTitle! : fallbackTitle))
                                } label: {
                                    Label("+ Calendar", systemImage: "calendar.badge.plus")
                                        .font(.system(size: 10.5 * fontScale, weight: .semibold))
                                }
                                .nativeProminentCapsuleButton()
                                .controlSize(.mini)
                                .accessibilityLabel("Add detected date to macOS Calendar")
                                .help("Add detected date to macOS Calendar")
                            }
                        }
                    }
                }
            }
        }
    }

    private var metricsStrip: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            if item.sensitivity == .sensitiveSecret {
                Label("Protected Secret · Ephemeral RAM", systemImage: "lock.shield.fill")
                    .foregroundStyle(ColorTokens.accent)
            } else if item.kind == .image {
                Text("Image")
                Text("•")
                Text(ByteCountFormatter.string(fromByteCount: Int64(item.payloadByteSize), countStyle: .file))
                    .monospacedDigit()
                if let app = item.sourceAppName, !app.isEmpty {
                    Text("•")
                    Text(app)
                }
            } else if item.kind == .file {
                let count = FileVisualMetadataCache.shared.urls(for: item).count
                Text(count > 1 ? "\(count) Files" : "File")
                if let app = item.sourceAppName, !app.isEmpty {
                    Text("•")
                    Text(app)
                }
            } else {
                Text(report.detectedLanguage == .unknown ? item.kind.displayName : report.detectedLanguage.displayName)
                if let natLang = report.detectedNaturalLanguage {
                    Text("•")
                    Text(natLang)
                        .foregroundStyle(ColorTokens.accent)
                }
                Text("•")
                Text("\(report.wordCount) words")
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("•")
                Text("\(report.lineCount) lines")
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("•")
                Text("\(report.characterCount) chars")
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .font(TypographyTokens.metadata(scale: fontScale))
        .foregroundStyle(ColorTokens.secondaryText)
    }

    private func colorConversionsSection(_ color: ColorValue) -> some View {
        let hexCopied = localState.lastCopiedKey == "color.hex"
        let rgbCopied = localState.lastCopiedKey == "color.rgb"
        let oklchCopied = localState.lastCopiedKey == "color.oklch"
        return HStack(spacing: DesignTokens.Spacing.xs) {
            FilterChipView(title: hexCopied ? "Copied" : color.hexString, symbolName: hexCopied ? "checkmark" : nil, isSelected: hexCopied, fontScale: fontScale) {
                copyWithPulse(key: "color.hex", value: color.hexString, feedback: "Copied Hex")
            }
            FilterChipView(title: rgbCopied ? "Copied" : color.rgbString, symbolName: rgbCopied ? "checkmark" : nil, isSelected: rgbCopied, fontScale: fontScale) {
                copyWithPulse(key: "color.rgb", value: color.rgbString, feedback: "Copied RGB")
            }
            FilterChipView(title: oklchCopied ? "Copied" : color.oklchString, symbolName: oklchCopied ? "checkmark" : nil, isSelected: oklchCopied, fontScale: fontScale) {
                copyWithPulse(key: "color.oklch", value: color.oklchString, feedback: "Copied OKLCH")
            }
        }
    }

    private func ocrSection(_ ocrText: String) -> some View {
        let ocrCopied = localState.lastCopiedKey == "ocr.all"
        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            HStack {
                Label("Selectable Vision OCR Text", systemImage: "text.viewfinder")
                    .font(TypographyTokens.metadata(scale: fontScale))
                    .foregroundStyle(ColorTokens.secondaryText)
                Spacer()
                Button {
                    copyWithPulse(key: "ocr.all", value: ocrText, feedback: "Copied OCR Text")
                } label: {
                    HStack(spacing: 4) {
                        if ocrCopied {
                            Image(systemName: "checkmark")
                                .contentTransition(.symbolEffect(.replace))
                        }
                        Text(ocrCopied ? "Copied OCR" : "Copy All OCR")
                            .contentTransition(.interpolate)
                    }
                    .foregroundStyle(ocrCopied ? Color(nsColor: .systemGreen) : ColorTokens.primaryText)
                }
                .nativeGlassCapsuleButton()
                .controlSize(.mini)
                .font(TypographyTokens.metadata(scale: fontScale))
            }
            BilingualParagraphsView(
                text: ocrText,
                font: BilingualFontEngine.font(for: ocrText, size: 13 * fontScale),
                color: ColorTokens.primaryText,
                textSelectionEnabled: true
            )
        }
        .padding(DesignTokens.Spacing.xs)
        .background(ColorTokens.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.badge, style: .continuous))
    }

    private var transformationsSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            Text("Instant Offline Transforms")
                .font(TypographyTokens.metadata(scale: fontScale))
                .foregroundStyle(ColorTokens.secondaryText)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    FilterChipView(title: "Plain Text", symbolName: "doc.plaintext", isSelected: false, fontScale: fontScale, action: onCopyPlain)
                    if item.kind != .code {
                        FilterChipView(title: "Fix Spelling", symbolName: "textformat.abc.dottedunderline", isSelected: false, fontScale: fontScale, action: onFixSpelling)
                    }

                    let actions = report.suggestedTransformations.isEmpty
                        ? [TextTransformation.trimWhitespace, .uppercase, .lowercase, .redactPII]
                        : report.suggestedTransformations

                    ForEach(actions) { transform in
                        FilterChipView(title: transform.displayName, isSelected: false, fontScale: fontScale) {
                            onApplyTransform(transform)
                        }
                    }
                }
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func nativeTranslationSheet(isPresented: Binding<Bool>, text: String) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            self.translationPresentation(isPresented: isPresented, text: text)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
