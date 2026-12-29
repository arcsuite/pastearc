import AppKit
import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem
import PlatformServices

extension SpotlightLivePreviewPane {
    private static let sharedURLAnalyzer = DefaultContentAnalyzer()

    @ViewBuilder
    var urlTrackerDiffCard: some View {
        let cleaned = Self.sharedURLAnalyzer.apply(.stripURLTrackers, to: item.plainTextPreview)
        let original = item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned != original && !cleaned.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Trackers Detected", systemImage: "shield.lefthalf.filled")
                        .font(.system(size: 11 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.accent)
                    Spacer()
                    Button("Copy Clean URL") {
                        editor.trackerSnapTrigger += 1
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(220))
                            onCopyCleanedURL()
                        }
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.mini)
                }
                Text(cleaned)
                    .font(.system(size: 11.5 * fontScale, design: .monospaced))
                    .foregroundStyle(ColorTokens.primaryText)
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            .padding(11)
            .background(ColorTokens.accent.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(ThanosMicroBurstOverlay(trigger: editor.trackerSnapTrigger, tint: ColorTokens.accent))
            .overlay(GentlemanActionShimmerOverlay(trigger: editor.trackerSnapTrigger, tint: ColorTokens.accent, cornerRadius: 10))
        }
    }

    var fileInspectorBody: some View {
        let urls = FileVisualMetadataCache.shared.urls(for: item)
        let primaryMeta = urls.first.map { FileVisualMetadataCache.shared.metadata(for: $0) }
        return VStack(alignment: .leading, spacing: 12) {
            if urls.count == 1, let meta = primaryMeta {
                let accent = meta.accentColor
                if let qlThumb = meta.quickLookThumbnail {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(accent.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(accent.opacity(0.18), lineWidth: 0.75)
                            )
                        Image(nsImage: qlThumb)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 144)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .shadow(color: Color.black.opacity(0.20), radius: 8, y: 3)
                            .padding(10)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 164)
                } else if !meta.csvHeaders.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "tablecells")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(accent)
                            Text("CSV Preview (\(meta.csvHeaders.count) columns)")
                                .font(.system(size: 11 * fontScale, weight: .semibold))
                                .foregroundStyle(accent)
                        }
                        VStack(spacing: 0) {
                            HStack(spacing: 8) {
                                ForEach(Array(meta.csvHeaders.prefix(4).enumerated()), id: \.offset) { _, col in
                                    Text(col)
                                        .font(.system(size: 10.5 * fontScale, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(accent)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(accent.opacity(0.12))

                            if !meta.csvSampleRow.isEmpty {
                                Rectangle().fill(accent.opacity(0.20)).frame(height: 0.5)
                                HStack(spacing: 8) {
                                    ForEach(Array(meta.csvSampleRow.prefix(4).enumerated()), id: \.offset) { _, val in
                                        Text(val)
                                            .font(.system(size: 10.5 * fontScale, design: .monospaced))
                                            .foregroundStyle(ColorTokens.primaryText)
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            }
                        }
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(accent.opacity(0.22), lineWidth: 0.7))
                    }
                } else if !meta.miniPreviewLines.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(meta.miniPreviewLines.prefix(3).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11 * fontScale, design: .monospaced))
                                .foregroundStyle(ColorTokens.primaryText.opacity(0.88))
                                .lineLimit(1)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(accent.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(accent.opacity(0.18), lineWidth: 0.7))
                }
            }

            ForEach(urls, id: \.absoluteString) { url in
                let meta = FileVisualMetadataCache.shared.metadata(for: url)
                let accent = meta.accentColor

                HStack(spacing: 12) {
                    ZStack {
                        if meta.isApplication {
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [accent.opacity(0.28), accent.opacity(0.0)],
                                        center: .center,
                                        startRadius: 2,
                                        endRadius: 24
                                    )
                                )
                                .frame(width: 48, height: 48)
                        }
                        Image(nsImage: meta.systemIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 40, height: 40)
                            .shadow(color: Color.black.opacity(0.16), radius: 4, y: 2)
                    }
                    .saturation(meta.exists ? 1.0 : 0.25)
                    .opacity(meta.exists ? 1.0 : 0.70)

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
                                .fixedSize()

                            if !meta.exists {
                                Text("Missing on Disk")
                                    .font(.system(size: 9.5 * fontScale, weight: .semibold))
                                    .foregroundStyle(ColorTokens.sensitiveWarning)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(ColorTokens.sensitiveWarning.opacity(0.14))
                                    .clipShape(Capsule())
                                    .fixedSize()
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
                .padding(12)
                .background(accent.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(accent.opacity(0.16), lineWidth: 0.7)
                )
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

                    Button {
                        onCopyCustom(urls.map(\.path).joined(separator: "\n"), "Copied File Path")
                    } label: {
                        Label("Copy Path", systemImage: "doc.on.doc")
                            .font(.system(size: 11.5 * fontScale, weight: .medium))
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
            }
        }
    }

    var inlineEditorBody: some View {
        let titleIsRTL = BilingualFontEngine.prefersRightToLeft(editor.draftTitle)
        let bodyIsRTL = item.kind != .code && BilingualFontEngine.prefersRightToLeft(editor.draftBody)
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Optional title (e.g. Support Reply, SQL Query)…", text: Binding(
                get: { editor.draftTitle },
                set: { editor.draftTitle = $0 }
            ))
            .textFieldStyle(.plain)
            .font(BilingualFontEngine.font(for: editor.draftTitle, size: 13 * fontScale, weight: .medium))
            .environment(\.layoutDirection, titleIsRTL ? .rightToLeft : .leftToRight)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            TextEditor(text: Binding(
                get: { editor.draftBody },
                set: { editor.draftBody = $0 }
            ))
            .font(item.kind == .code
                ? .system(size: 13 * fontScale, design: .monospaced)
                : BilingualFontEngine.font(for: editor.draftBody, size: 13 * fontScale))
            .environment(\.layoutDirection, bodyIsRTL ? .rightToLeft : .leftToRight)
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Live word & character counter + 1-Click Dynamic Template Token Insert Strip
            HStack(spacing: 8) {
                let draftWords = editor.draftBody.split { $0.isWhitespace || $0.isNewline }.count
                let draftChars = editor.draftBody.count
                Text("\(draftWords) \(draftWords == 1 ? "word" : "words") · \(draftChars) chars")
                    .font(.system(size: 10 * fontScale, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(ColorTokens.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.primary.opacity(0.055))
                    .clipShape(Capsule())
                    .fixedSize()

                ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("Insert Token:")
                        .font(.system(size: 10.5 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                    ForEach(["{{date}}", "{{date_fa}}", "{{time}}", "{{clipboard}}", "{{name:Client}}"], id: \.self) { token in
                        Button {
                            editor.draftBody += (editor.draftBody.isEmpty || editor.draftBody.hasSuffix(" ") ? "" : " ") + token
                        } label: {
                            Text(token)
                                .font(.system(size: 10.5 * fontScale, weight: .medium, design: .monospaced))
                                .foregroundStyle(ColorTokens.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(ColorTokens.accent.opacity(0.12))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("Insert dynamic template placeholder \(token)")
                    }
                }
                }
            }

            HStack(spacing: 8) {
                Button {
                    onSaveEdit(editor.draftTitle, editor.draftBody, true)
                } label: {
                    Text("Save & Copy")
                        .font(.system(size: 12 * fontScale, weight: .semibold))
                        .padding(.horizontal, 13)
                        .frame(height: 28)
                        .background(ColorTokens.accent)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())

                Button {
                    onSaveEdit(editor.draftTitle, editor.draftBody, false)
                } label: {
                    Text("Save Only")
                        .font(.system(size: 12 * fontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.primaryText)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(Color.primary.opacity(0.08))
                        .clipShape(Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())

                if item.kind != .code {
                    Button {
                        let result = NativeSpellFixer.fixSpelling(in: editor.draftBody)
                        if result.fixCount > 0 {
                            editor.draftBody = result.correctedText
                            editor.flashCopiedPill("spell_\(result.fixCount)")
                        } else {
                            editor.flashCopiedPill("spell_clean")
                        }
                    } label: {
                        let feedbackText: String = {
                            if editor.copiedPillKey == "spell_clean" { return "No Typos" }
                            if let key = editor.copiedPillKey, key.hasPrefix("spell_") {
                                return "Fixed \(key.dropFirst(6))"
                            }
                            return "Fix Spelling"
                        }()
                        Label(feedbackText, systemImage: "textformat.abc.dottedunderline")
                            .font(.system(size: 11.5 * fontScale, weight: .medium))
                            .foregroundStyle(ColorTokens.primaryText)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Color.primary.opacity(0.07))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Fix spelling offline using macOS Spell Checker")
                    .help("Fix spelling offline using macOS Spell Checker")
                }

                Spacer()

                Button("Cancel") { onToggleEdit() }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
    }

    var ephemeralVaultCard: some View {
        VStack(spacing: 10) {
            Image(systemName: editor.isSecretRevealed ? "lock.open.fill" : "lock.shield.fill")
                .font(.system(size: 24))
                .foregroundStyle(ColorTokens.sensitiveWarning)
                .contentTransition(.symbolEffect(.replace))
            Text("Ephemeral Glass Vault")
                .font(.system(size: 14 * fontScale, weight: .semibold))

            if editor.isSecretRevealed {
                Text(item.plainTextPreview)
                    .font(.system(size: 13 * fontScale, weight: .medium, design: .monospaced))
                    .foregroundStyle(ColorTokens.primaryText)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                Text("Hidden from screen sharing and auto-vaporized on expiry.")
                    .font(.system(size: 12 * fontScale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            }

            Button {
                if !editor.isSecretRevealed && requireTouchIDForSecrets {
                    Task { @MainActor in
                        let ok = await BiometricAuthManager.authenticate(
                            reason: "Authenticate to reveal protected secret in PasteArc"
                        )
                        if ok {
                            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                editor.isSecretRevealed = true
                            }
                        }
                    }
                } else {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        editor.isSecretRevealed.toggle()
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: editor.isSecretRevealed ? "eye.slash" : "eye")
                        .contentTransition(.symbolEffect(.replace))
                    Text(editor.isSecretRevealed ? "Hide Secret" : "Reveal Temporarily")
                        .contentTransition(.interpolate)
                }
                .font(.system(size: 11.5 * fontScale, weight: .medium))
                .foregroundStyle(ColorTokens.primaryText)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Color.primary.opacity(0.08))
                .clipShape(Capsule())
            }
            .buttonStyle(TactilePressButtonStyle())
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: editor.isSecretRevealed)
    }

    var imagePreviewBody: some View {
        let hasOCR = !(item.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return VStack(alignment: .leading, spacing: 12) {
            if let thumbnail {
                ZStack(alignment: .topTrailing) {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 210)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(OCRScanLaserOverlay(isActive: isOCRInProgress, cornerRadius: 11))
                        .livingSpecularSurface(cornerRadius: 11, tint: ColorTokens.accent, intensity: 0.85, enableLift: true)
                        .onTapGesture {
                            onOpenLightbox()
                        }

                    Button(action: onOpenLightbox) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Color.black.opacity(0.55))
                            .clipShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Open Full-Size Lightbox")
                    .help("Open Full-Size Lightbox")
                    .padding(8)
                }
            }

            // Progressive Disclosure Smart Tool Pills (0% idle CPU until expanded)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    imageToolPill(
                        title: "Compress",
                        symbol: "arrow.down.right.and.arrow.up.left",
                        isActive: editor.activeImageTool == .squisher
                    ) {
                        editor.activeImageTool = (editor.activeImageTool == .squisher) ? .none : .squisher
                    }

                    if !extractedPalette.isEmpty {
                        Button {
                            editor.activeImageTool = (editor.activeImageTool == .colors) ? .none : .colors
                        } label: {
                            HStack(spacing: 5) {
                                HStack(spacing: -3) {
                                    ForEach(Array(extractedPalette.prefix(4).enumerated()), id: \.offset) { _, color in
                                        Circle()
                                            .fill(Color(red: color.red, green: color.green, blue: color.blue))
                                            .frame(width: 9, height: 9)
                                            .overlay(Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 0.6))
                                    }
                                }
                                Text("Colors")
                                    .font(.system(size: 11 * fontScale, weight: .medium))
                            }
                            .foregroundStyle(editor.activeImageTool == .colors ? ColorTokens.accent : ColorTokens.primaryText)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(editor.activeImageTool == .colors ? ColorTokens.accent.opacity(0.14) : Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().strokeBorder(
                                    editor.activeImageTool == .colors ? ColorTokens.accent.opacity(0.45) : ColorTokens.hairlineBorder,
                                    lineWidth: DesignTokens.Stroke.hairline
                                )
                            )
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .accessibilityLabel("Inspect extracted color palette")
                        .help("Inspect extracted color palette")
                    }

                    Button {
                        if hasOCR || isOCRInProgress {
                            editor.activeImageTool = (editor.activeImageTool == .ocr) ? .none : .ocr
                        } else {
                            editor.activeImageTool = .ocr
                            onRunOCR()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isOCRInProgress {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "text.viewfinder")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            Text(isOCRInProgress ? "Scanning…" : (hasOCR ? "Text (OCR)" : "Extract Text"))
                                .font(.system(size: 11 * fontScale, weight: .medium))
                        }
                        .foregroundStyle(editor.activeImageTool == .ocr ? ColorTokens.accent : ColorTokens.primaryText)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(editor.activeImageTool == .ocr ? ColorTokens.accent.opacity(0.14) : Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                editor.activeImageTool == .ocr ? ColorTokens.accent.opacity(0.45) : ColorTokens.hairlineBorder,
                                lineWidth: DesignTokens.Stroke.hairline
                            )
                        )
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help(hasOCR ? "Show extracted text" : "Run on-device Vision OCR")

                    Menu {
                        Button(action: onRemoveBackground) {
                            Label("Remove Background & Copy", systemImage: "person.crop.rectangle")
                        }
                        Button(action: onScanQR) {
                            Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                        }
                        Button(action: onQuickLook) {
                            Label("Quick Look", systemImage: "eye")
                        }
                        Button(action: onShare) {
                            Label("Share…", systemImage: "square.and.arrow.up")
                        }
                        Divider()
                        Button(action: onOpenInspector) {
                            Label("Full Image Lens (⌘I)", systemImage: "sparkle.magnifyingglass")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isTransformInProgress {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "ellipsis.circle")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            Text(isTransformInProgress ? "Working…" : "More")
                                .font(.system(size: 11 * fontScale, weight: .medium))
                        }
                        .foregroundStyle(isTransformInProgress ? ColorTokens.accent : ColorTokens.secondaryText)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(isTransformInProgress ? ColorTokens.accent.opacity(0.14) : Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(isTransformInProgress ? ColorTokens.accent.opacity(0.45) : ColorTokens.hairlineBorder, lineWidth: DesignTokens.Stroke.hairline))
                    }
                    .disabled(isTransformInProgress)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                }
            }

            // On-Demand Expanded Image Tool Surface
            switch editor.activeImageTool {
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
            case .colors:
                if !extractedPalette.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(extractedPalette.enumerated()), id: \.offset) { _, color in
                                let swiftColor = Color(red: color.red, green: color.green, blue: color.blue)
                                let fg: Color = color.prefersDarkForeground ? .black : .white
                                Button {
                                    onCopyCustom(color.hexString, "Copied \(color.hexString)")
                                } label: {
                                    Text(color.hexString)
                                        .font(.system(size: 10.5 * fontScale, weight: .medium, design: .monospaced))
                                        .foregroundStyle(fg)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(swiftColor)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(TactilePressButtonStyle())
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            case .ocr:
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
                    .transition(.opacity.combined(with: .move(edge: .top)))
                } else if let ocr = item.ocrText, !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ocrBlock(ocr)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    HStack(spacing: 8) {
                        Text("No text found in this image.")
                            .font(.system(size: 11.5 * fontScale))
                            .foregroundStyle(ColorTokens.secondaryText)
                        Spacer()
                        Button("Retry", action: onRunOCR)
                            .buttonStyle(.borderless)
                            .font(.system(size: 11 * fontScale, weight: .medium))
                            .foregroundStyle(ColorTokens.accent)
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private func imageToolPill(title: String, symbol: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11 * fontScale, weight: .medium))
            }
            .foregroundStyle(isActive ? ColorTokens.accent : ColorTokens.primaryText)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(isActive ? ColorTokens.accent.opacity(0.14) : Color.primary.opacity(0.06))
            .clipShape(Capsule())
            .overlay(
                Capsule().strokeBorder(
                    isActive ? ColorTokens.accent.opacity(0.45) : ColorTokens.hairlineBorder,
                    lineWidth: DesignTokens.Stroke.hairline
                )
            )
        }
        .buttonStyle(TactilePressButtonStyle())
    }

    func colorSwatchStage(_ color: ColorValue) -> some View {
        let swatch = Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
        let fg: Color = color.prefersDarkForeground ? .black : .white
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(color.hexString)
                    .font(.system(size: 24 * fontScale, weight: .bold, design: .monospaced))
                Text(color.oklchString)
                    .font(.system(size: 12.5 * fontScale, design: .monospaced))
                    .opacity(0.85)
            }
            .foregroundStyle(fg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
            .background(swatch)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
            )
            .overlay(
                GentlemanActionShimmerOverlay(
                    trigger: editor.shimmerCounter,
                    tint: Color.white,
                    cornerRadius: 14
                )
            )
            .livingSpecularSurface(cornerRadius: 14, tint: Color.white, intensity: 0.95, enableLift: true)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    colorCopyPill(color.hexString, label: "Copied Hex")
                    colorCopyPill(color.rgbString, label: "Copied RGB")
                    colorCopyPill(color.oklchString, label: "Copied OKLCH")
                }
            }

            // WCAG 2.1 Contrast Accessibility Readout (White & Black Text)
            let whiteRatio = color.contrastAgainstWhite
            let blackRatio = color.contrastAgainstBlack
            let whiteGrade = color.wcagGrade(against: ColorValue(red: 1, green: 1, blue: 1))
            let blackGrade = color.wcagGrade(against: ColorValue(red: 0, green: 0, blue: 0))
            HStack(spacing: 8) {
                Label(
                    String(format: "On White %.1f:1 (%@)", whiteRatio, whiteGrade),
                    systemImage: whiteRatio >= 4.5 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.system(size: 10.5 * fontScale, weight: .medium, design: .rounded))
                .foregroundStyle(whiteRatio >= 4.5 ? Color(nsColor: .systemGreen) : ColorTokens.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05))
                .clipShape(Capsule())

                Label(
                    String(format: "On Black %.1f:1 (%@)", blackRatio, blackGrade),
                    systemImage: blackRatio >= 4.5 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.system(size: 10.5 * fontScale, weight: .medium, design: .rounded))
                .foregroundStyle(blackRatio >= 4.5 ? Color(nsColor: .systemGreen) : ColorTokens.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05))
                .clipShape(Capsule())
            }
        }
    }

    private func colorCopyPill(_ value: String, label: String) -> some View {
        let isCopied = editor.copiedPillKey == value
        return Button {
            editor.flashCopiedPill(value)
            onCopyCustom(value, label)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isCopied ? "checkmark.circle.fill" : "doc.on.doc")
                    .font(.system(size: 10 * fontScale, weight: .medium))
                    .foregroundStyle(isCopied ? Color(nsColor: .systemGreen) : ColorTokens.secondaryText)
                    .contentTransition(.symbolEffect(.replace))
                Text(value)
                    .font(.system(size: 11 * fontScale, weight: .medium, design: .monospaced))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(isCopied ? Color(nsColor: .systemGreen).opacity(0.14) : Color.primary.opacity(0.065))
            .clipShape(Capsule())
            .overlay(
                Capsule().strokeBorder(isCopied ? Color(nsColor: .systemGreen).opacity(0.45) : ColorTokens.hairlineBorder, lineWidth: DesignTokens.Stroke.hairline)
            )
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isCopied)
        }
        .buttonStyle(TactilePressButtonStyle())
    }

    var codeStage: some View {
        let isLong = item.plainTextPreview.count > 1_800
        let slice = (isLong && !editor.showFullCode)
            ? String(item.plainTextPreview.prefix(1_800))
            : item.plainTextPreview
        return VStack(alignment: .leading, spacing: 8) {
            RichCodePreviewView(
                code: slice,
                language: report.detectedLanguage,
                fontScale: fontScale
            )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.primary.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .livingSpecularSurface(cornerRadius: 12, tint: Color(nsColor: .systemIndigo), intensity: 0.75, enableLift: false)

            if isLong {
                Button {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        editor.showFullCode.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(editor.showFullCode ? 180 : 0))
                        Text(editor.showFullCode ? "Collapse Code Preview" : "Show Full Code (\(item.plainTextPreview.count) chars)")
                            .contentTransition(.interpolate)
                    }
                    .font(.system(size: 11 * fontScale, weight: .medium))
                    .foregroundStyle(ColorTokens.accent)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    func ocrBlock(_ ocr: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Selectable OCR Text", systemImage: "text.viewfinder")
                    .font(.system(size: 11 * fontScale, weight: .medium))
                    .foregroundStyle(ColorTokens.secondaryText)
                Spacer()
                Button("Copy OCR") { onCopyCustom(ocr, "Copied OCR Text") }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11 * fontScale))
            }
            BilingualParagraphsView(
                text: ocr,
                font: BilingualFontEngine.font(for: ocr, size: 12.5 * fontScale),
                color: ColorTokens.primaryText,
                textSelectionEnabled: true
            )
        }
        .padding(12)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
