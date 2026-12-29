import AppKit
import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem
import PlatformServices

/// Breathable, box-free Apple Spotlight right-hand Live Preview Stage:
/// - Dedicated File Inspector (icon, size, modified date, missing-file badge, multi-file list, Reveal in Finder)
/// - Click-to-zoom Image Lightbox + Progressive Disclosure Smart Tool Pills (Compress, Colors, OCR, More)
/// - URL Tracker Diff preview, Full Code toggle, Rich Text badge, live OCR progress indicator, and Inline Quick Edit.
struct SpotlightLivePreviewPane: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let item: ClipItem
    let report: ContentLensReport
    let thumbnail: NSImage?
    let extractedPalette: [ColorValue]
    let fontScale: CGFloat
    var showScrollbars: Bool = false
    let isEditing: Bool
    let isOCRInProgress: Bool
    var isTransformInProgress: Bool = false
    let isDirectAutoPasteActive: Bool
    var isDefaultPlainText: Bool = false
    var showShortcutHints: Bool = false
    var isInTrash: Bool = false
    var requireTouchIDForSecrets: Bool = false
    var onRestore: () -> Void = {}
    var onDelete: () -> Void = {}
    let onToggleEdit: () -> Void
    let onSaveEdit: (String?, String, Bool) -> Void
    let onFilterBySourceApp: (String) -> Void
    let onOpenURL: () -> Void
    let onCopyCleanedURL: () -> Void
    let onSaveImageAs: () -> Void
    let onOpenLightbox: () -> Void
    var onRunOCR: () -> Void = {}
    var onOpenInspector: () -> Void = {}
    var onRemoveBackground: () -> Void = {}
    var onScanQR: () -> Void = {}
    var onQuickLook: () -> Void = {}
    var onShare: () -> Void = {}
    let onCopyFormatted: () -> Void
    let onCopyPlain: () -> Void
    let onGhostType: () -> Void
    let onTogglePin: () -> Void
    var airClipEnabled: Bool = true
    var pasteSequenceEnabled: Bool = true
    var onPinToAir: () -> Void = {}
    let onEnqueue: () -> Void
    let onApplyTransform: (TextTransformation) -> Void
    let onCopyCustom: (String, String) -> Void
    let onEstimateSquish: (Double, MediaCropAspect, ImageOutputFormat, Double) async -> Int?
    let onCopySquished: (Double, MediaCropAspect, ImageOutputFormat, Double) -> Void

    @State var editor = InlineClipEditorState()
    @State private var showQRPopover: Bool = false

    private var lineCount: Int {
        max(1, item.plainTextPreview.components(separatedBy: .newlines).count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            previewHeader
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 6)

            if isEditing {
                inlineEditorBody
                    .transition(.opacity.combined(with: .scale(scale: 0.99)))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if item.sensitivity == .sensitiveSecret {
                            ephemeralVaultCard
                        } else if item.kind == .image {
                            imagePreviewBody
                        } else if item.kind == .file {
                            fileInspectorBody
                        } else if let color = report.detectedColor {
                            colorSwatchStage(color)
                        } else if item.kind == .code {
                            codeStage
                        } else if item.kind != .url && (report.detectedLanguage == .markdown || MarkdownDetector.looksLikeMarkdown(item.plainTextPreview)) {
                            MarkdownClipStageView(
                                text: item.plainTextPreview,
                                fontScale: fontScale,
                                forceLTR: false
                            )
                        } else {
                            let isRTL = item.kind != .url && BilingualFontEngine.prefersRightToLeft(item.plainTextPreview)
                            BilingualParagraphsView(
                                text: item.plainTextPreview,
                                font: BilingualFontEngine.font(for: item.plainTextPreview, size: 13.5 * fontScale, weight: .regular),
                                color: ColorTokens.primaryText,
                                lineSpacing: isRTL ? 6 : 4,
                                forceLTR: item.kind == .url,
                                textSelectionEnabled: true
                            )

                            if item.kind == .url {
                                urlTrackerDiffCard
                            }
                        }

                        if item.kind != .image {
                            if isOCRInProgress {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Extracting text on-device (Vision OCR)…")
                                        .font(.system(size: 11.5 * fontScale))
                                        .foregroundStyle(ColorTokens.secondaryText)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.04))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            } else if let ocr = item.ocrText, !ocr.isEmpty {
                                ocrBlock(ocr)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .padding(.bottom, 14)
                    .background(ScrollViewPanBridge(axis: .vertical, showScrollbar: showScrollbars))
                }
                .transition(.opacity)

                Rectangle()
                    .fill(ColorTokens.hairlineBorder)
                    .frame(height: 0.5)

                if item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file {
                    transformStrip
                        .padding(.horizontal, 14)
                        .padding(.top, 4)
                        .padding(.bottom, 0)
                }

                actionFooter
                    .padding(.horizontal, 18)
                    .padding(.top, (item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file) ? 8 : 12)
                    .padding(.bottom, 12)
            }
        }
        .onAppear { editor.sync(with: item) }
        .onChange(of: item.id) { _, _ in editor.sync(with: item) }
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: editor.activeImageTool)
    }

    private var previewHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    if let customTitle = item.title, !customTitle.isEmpty {
                        Text(customTitle)
                            .font(BilingualFontEngine.font(for: customTitle, size: 14 * fontScale, weight: .semibold))
                            .foregroundStyle(ColorTokens.primaryText)
                            .lineLimit(1)
                            .bilingualTextLayout(isRTL: BilingualFontEngine.prefersRightToLeft(customTitle), expandWidth: false)
                        if let appName = item.sourceAppName, !appName.isEmpty {
                            sourceAppFilterPill(appName)
                        }
                    } else if let appName = item.sourceAppName, !appName.isEmpty {
                        Button {
                            onFilterBySourceApp(appName)
                        } label: {
                            HStack(spacing: 6) {
                                if let appIcon = AppIconCache.shared.icon(bundleID: item.sourceBundleID, appName: appName) {
                                    Image(nsImage: appIcon)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: 16, height: 16)
                                }
                                Text(appName)
                                    .font(.system(size: 14 * fontScale, weight: .semibold))
                                    .foregroundStyle(ColorTokens.primaryText)
                            }
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("Click to filter history by \(appName)")
                    } else {
                        Text(item.kind.displayName)
                            .font(.system(size: 14 * fontScale, weight: .semibold))
                            .foregroundStyle(ColorTokens.primaryText)
                    }

                    if item.kind == .richText {
                        Text("Formatted")
                            .font(.system(size: 9.5 * fontScale, weight: .semibold))
                            .foregroundStyle(ColorTokens.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(ColorTokens.accent.opacity(0.14))
                            .clipShape(Capsule())
                            .fixedSize()
                    }
                }
                Text("\(report.detectedLanguage == .unknown ? item.kind.displayName : report.detectedLanguage.displayName)  ·  \(report.wordCount) words  ·  \(report.characterCount) chars  ·  \(lineCount) lines")
                    .font(.system(size: 11 * fontScale))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(ColorTokens.secondaryText)
                    .lineLimit(1)
            }
            .layoutPriority(1)

            Spacer(minLength: 6)

            if !isInTrash {
                Button(action: onOpenInspector) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 12.5))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 26, height: 26)
                        .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 26)
                        .contentShape(Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help(showShortcutHints ? "Open Content Lens (⌘I)" : "Open Content Lens")
                .accessibilityLabel("Open Content Lens")

                if item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file {
                    Button {
                        editor.sync(with: item)
                        onToggleEdit()
                    } label: {
                        Image(systemName: isEditing ? "pencil.circle.fill" : "pencil")
                            .font(.system(size: 12.5))
                            .foregroundStyle(isEditing ? ColorTokens.accent : ColorTokens.secondaryText)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 26, height: 26)
                            .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 26)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help(showShortcutHints ? "Quick Edit & Rename (⌘E)" : "Quick Edit & Rename")
                    .accessibilityLabel("Edit clip")
                }

                if item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file && !item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        showQRPopover.toggle()
                    } label: {
                        Image(systemName: "qrcode")
                            .font(.system(size: 12))
                            .foregroundStyle(showQRPopover ? ColorTokens.accent : ColorTokens.secondaryText)
                            .frame(width: 26, height: 26)
                            .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 26)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help("Send to Phone (Offline QR Code)")
                    .accessibilityLabel("Send to phone via QR code")
                    .popover(isPresented: $showQRPopover, arrowEdge: .bottom) {
                        SendToPhoneQRPopoverView(
                            text: item.plainTextPreview,
                            isURL: item.kind == .url,
                            fontScale: fontScale
                        )
                    }
                }

                if airClipEnabled && item.sensitivity != .sensitiveSecret {
                    Button(action: onPinToAir) {
                        Image(systemName: "macwindow.on.rectangle")
                            .font(.system(size: 12))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .frame(width: 26, height: 26)
                            .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 26)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help(showShortcutHints ? "Pin to Air (⇧⌘P)" : "Pin to Air")
                    .accessibilityLabel("Pin clip to air")
                }

                Button(action: onTogglePin) {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 12.5))
                        .foregroundStyle(item.isPinned ? ColorTokens.accent : ColorTokens.secondaryText)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 26, height: 26)
                        .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 26)
                        .contentShape(Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help(item.isPinned ? (showShortcutHints ? "Unpin (⌘P)" : "Unpin") : (showShortcutHints ? "Pin Permanently (⌘P)" : "Pin Permanently"))
                .accessibilityLabel(item.isPinned ? "Unpin clip" : "Pin clip")

                if pasteSequenceEnabled && item.sensitivity != .sensitiveSecret {
                    Button {
                        editor.flashCopiedPill("enqueue")
                        onEnqueue()
                    } label: {
                        let queued = editor.copiedPillKey == "enqueue"
                        Image(systemName: queued ? "checkmark.circle.fill" : "text.badge.plus")
                            .font(.system(size: 12.5))
                            .foregroundStyle(queued ? Color(nsColor: .systemGreen) : ColorTokens.secondaryText)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 26, height: 26)
                            .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 26)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help("Add to Paste Sequence")
                    .accessibilityLabel("Add to Paste Sequence")
                }
            }
        }
    }

    private func sourceAppFilterPill(_ appName: String) -> some View {
        Button {
            onFilterBySourceApp(appName)
        } label: {
            HStack(spacing: 4) {
                if let appIcon = AppIconCache.shared.icon(bundleID: item.sourceBundleID, appName: appName) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 13, height: 13)
                }
                Text(appName)
                    .font(.system(size: 10.5 * fontScale, weight: .medium))
            }
            .foregroundStyle(ColorTokens.secondaryText)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Color.primary.opacity(0.07))
            .clipShape(Capsule())
        }
        .buttonStyle(TactilePressButtonStyle())
        .help("Filter history by \(appName)")
    }

    private var transformStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                let actions = report.suggestedTransformations.isEmpty
                    ? [TextTransformation.trimWhitespace, .uppercase, .lowercase, .redactPII]
                    : report.suggestedTransformations

                ForEach(actions) { transform in
                    Button {
                        onApplyTransform(transform)
                    } label: {
                        Text(transform.displayName)
                            .font(.system(size: 11 * fontScale, weight: .medium))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                            .gentlemanHoverPill(tint: ColorTokens.accent, isActive: false)
                    }
                    .buttonStyle(TactilePressButtonStyle())
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
        }
    }

    private var actionFooter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if isInTrash {
                    Button(action: onRestore) {
                        Label("Restore from Trash", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 12 * fontScale, weight: .semibold))
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)

                    Button(role: .destructive, action: onDelete) {
                        Label("Delete Permanently", systemImage: "trash.fill")
                            .font(.system(size: 12 * fontScale, weight: .medium))
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                } else {
                Button(action: onCopyFormatted) {
                    let primaryVerb = isDirectAutoPasteActive ? "Paste" : "Copy"
                    let primaryTitle = (item.kind == .richText && isDefaultPlainText) ? "\(primaryVerb) (Plain)" : primaryVerb
                    HStack(spacing: 5) {
                        Text(primaryTitle)
                        if showShortcutHints {
                            Text("↵")
                                .font(.system(size: 10.5 * fontScale, weight: .semibold, design: .rounded))
                                .opacity(0.84)
                        }
                    }
                    .font(.system(size: 12 * fontScale, weight: .semibold))
                }
                .nativeProminentCapsuleButton()
                .controlSize(.small)

                if item.kind == .file || item.kind == .richText {
                    Button(action: onCopyPlain) {
                        HStack(spacing: 5) {
                            Text(item.kind == .file ? "Path" : (isDefaultPlainText ? "Rich" : "Plain"))
                            if showShortcutHints {
                                Text("⇧↵")
                                    .font(.system(size: 10 * fontScale, weight: .medium, design: .rounded))
                                    .foregroundStyle(ColorTokens.secondaryText)
                            }
                        }
                        .font(.system(size: 12 * fontScale, weight: .medium))
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }

                if item.kind == .image {
                    Button(action: onSaveImageAs) {
                        Label("Save As…", systemImage: "square.and.arrow.down")
                            .font(.system(size: 12 * fontScale, weight: .medium))
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                } else if item.kind == .url {
                    Button(action: onOpenURL) {
                        Label("Open", systemImage: "arrow.up.right")
                            .font(.system(size: 12 * fontScale, weight: .medium))
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)

                    if item.plainTextPreview.contains("?") {
                        Button(action: onCopyCleanedURL) {
                            Label("Clean URL", systemImage: "sparkles")
                                .font(.system(size: 12 * fontScale, weight: .medium))
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .accessibilityLabel("Strip tracking parameters & copy")
                        .help("Strip tracking parameters & copy")
                    }
                }

                Menu {
                    #if DIRECT_DISTRIBUTION
                    if item.kind != .image && item.kind != .file && item.sensitivity != .sensitiveSecret {
                        Button(action: onGhostType) {
                            Label("Ghost Type (⌃↵)", systemImage: "keyboard")
                        }
                    }
                    #endif
                    Divider()
                    Button(action: onOpenInspector) {
                        Label("Open Content Lens (⌘I)", systemImage: "sparkle.magnifyingglass")
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(ColorTokens.hairlineBorder, lineWidth: DesignTokens.Stroke.hairline))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .labelStyle(.titleAndIcon)
                .fixedSize()
                .accessibilityLabel("More paste & inspect modes")
                .help("More paste & inspect modes")
                }
            }
        }
    }
}
