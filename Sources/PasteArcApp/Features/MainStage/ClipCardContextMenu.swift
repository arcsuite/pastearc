import AppKit
import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem

/// Context menu actions for `ClipCardView`, extracted for single-responsibility clarity.
/// Supports both single-clip contextual actions and batch actions when right-clicking a multi-selected clip.
extension ClipCardView {
    private var primaryActionVerb: String {
        isAutoPasteReady ? "Paste" : "Copy"
    }

    @ViewBuilder
    var cardContextMenu: some View {
        if isMultiSelected && selectedCount > 1 {
            batchSelectionContextMenu
        } else if isInTrash {
            Button(action: onRestore) {
                Label("Restore from Trash", systemImage: "arrow.uturn.backward")
            }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label("Delete Permanently", systemImage: "trash.slash")
            }
        } else {
            singleClipContextMenu
        }
    }

    @ViewBuilder
    private var batchSelectionContextMenu: some View {
        if isInTrash {
            Button(action: onRestoreSelected) {
                Label("Restore \(selectedCount) Clips", systemImage: "arrow.uturn.backward")
            }
            Divider()
            Button(role: .destructive, action: onDeleteSelected) {
                Label("Delete \(selectedCount) Clips Permanently", systemImage: "trash.slash")
            }
            Divider()
            Button(action: onClearSelection) {
                Label("Clear Selection", systemImage: "xmark.circle")
            }
        } else {
            Button(action: onCommitSelected) {
                Label(
                    "\(primaryActionVerb) \(selectedCount) Selected Clips",
                    systemImage: isAutoPasteReady ? "doc.on.clipboard" : "doc.on.doc"
                )
            }

            if canMergeSelectedText {
                Menu {
                    ForEach(ClipMergeStyle.allCases) { style in
                        Button {
                            onMergeSelected(style, false, false)
                        } label: {
                            Label(style.displayName, systemImage: style.symbolName)
                        }
                    }
                    Divider()
                    Menu {
                        ForEach(ClipMergeStyle.allCases) { style in
                            Button {
                                onMergeSelected(style, true, false)
                            } label: {
                                Label(style.displayName, systemImage: style.symbolName)
                            }
                        }
                    } label: {
                        Label("Reverse Order", systemImage: "arrow.up.arrow.down")
                    }
                    Divider()
                    Button {
                        onMergeSelected(.doubleNewline, false, true)
                    } label: {
                        Label("Save Merged as New Clip", systemImage: "plus.rectangle.on.rectangle")
                    }
                } label: {
                    Label("Merge & \(primaryActionVerb)", systemImage: "arrow.triangle.merge")
                }
            }

            if pasteSequenceEnabled {
                Button(action: onEnqueueSelected) {
                    Label("Add \(selectedCount) Clips to Paste Sequence", systemImage: "arrow.right.to.line.compact")
                }
            }

            Divider()

            Button(action: onPinSelected) {
                Label("Pin \(selectedCount) Clips", systemImage: "pin.fill")
            }

            if !pinboards.isEmpty {
                Menu {
                    Button { onAssignSelectedPinboard(nil) } label: {
                        Text("None")
                    }
                    Divider()
                    ForEach(pinboards) { board in
                        Button { onAssignSelectedPinboard(board.id) } label: {
                            Label(board.name, systemImage: board.symbolName)
                        }
                    }
                } label: {
                    Label("Assign \(selectedCount) Clips to Pinboard", systemImage: "bookmark")
                }
            }

            Divider()

            Button(action: onClearSelection) {
                Label("Clear Selection", systemImage: "xmark.circle")
            }

            Button(role: .destructive, action: onDeleteSelected) {
                Label("Move \(selectedCount) Clips to Trash", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var singleClipContextMenu: some View {
        Button { onCopy(false) } label: {
            let primaryTitle = (item.kind == .richText && isDefaultPlainText)
                ? "\(primaryActionVerb) (Plain Text)"
                : primaryActionVerb
            Label(primaryTitle, systemImage: isAutoPasteReady ? "doc.on.clipboard" : "doc.on.doc")
        }

        if item.kind == .richText {
            Button { onCopy(true) } label: {
                if isDefaultPlainText {
                    Label("\(primaryActionVerb) with Formatting", systemImage: "textformat")
                } else {
                    Label("\(primaryActionVerb) as Plain Text", systemImage: "text.alignleft")
                }
            }
        } else if item.kind == .file {
            Button { onCopy(true) } label: {
                Label("\(primaryActionVerb) File Path", systemImage: "link")
            }
        }

        Menu {
            Button(action: onCopyKeepOpen) {
                Label("Copy & Keep Open", systemImage: "rectangle.on.rectangle")
            }
            if item.kind == .file, let summary = fileSummary {
                Button {
                    onCopyCustomKeepOpen(summary.urls.map(\.path).joined(separator: "\n"), "Copied File Path")
                } label: {
                    Label("Copy File Path & Keep Open", systemImage: "doc.on.doc")
                }
            }
            #if DIRECT_DISTRIBUTION
            if item.kind != .image && item.kind != .file && item.sensitivity != .sensitiveSecret {
                Button(action: onGhostType) {
                    Label("Ghost Type (Locked Fields)", systemImage: "keyboard")
                }
            }
            #endif
            if item.kind != .image && item.kind != .file && item.sensitivity != .sensitiveSecret {
                Button(action: onSendToSystemFind) {
                    Label("Send to System Find", systemImage: "text.magnifyingglass")
                }
            }
            if item.kind == .richText {
                Button(action: onCopyTextStyle) {
                    Label("Copy Text Style", systemImage: "textformat")
                }
            }
            if item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file {
                Divider()
                Button(action: onSpeak) {
                    Label(isSpeaking ? "Stop Speaking" : "Speak Clip", systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2")
                }
            }
        } label: {
            Label(isAutoPasteReady ? "More Paste Options" : "More Copy Options", systemImage: "ellipsis.circle")
        }

        Divider()

        if item.kind == .file, let summary = fileSummary {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting(summary.urls)
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .disabled(!summary.primary.exists)
        }

        if item.kind == .image {
            Button(action: onSaveImageAs) {
                Label("Save Image As…", systemImage: "square.and.arrow.down")
            }
        }

        if item.kind == .url {
            Button(action: onOpenURL) {
                Label("Open Link in Browser", systemImage: "safari")
            }
            Button(action: onCopyCleanURL) {
                Label("\(primaryActionVerb) Clean URL (Strip Trackers)", systemImage: "sparkles")
            }
        }

        if let color = detectedColor {
            Menu {
                Button { onCopyCustom(color.hexString, "\(primaryActionVerb == "Paste" ? "Pasted" : "Copied") HEX") } label: {
                    Label("HEX  (\(color.hexString))", systemImage: "number")
                }
                Button { onCopyCustom(color.rgbString, "\(primaryActionVerb == "Paste" ? "Pasted" : "Copied") RGB") } label: {
                    Label("RGB  (\(color.rgbString))", systemImage: "paintpalette")
                }
                Button { onCopyCustom(color.oklchString, "\(primaryActionVerb == "Paste" ? "Pasted" : "Copied") OKLCH") } label: {
                    Label("OKLCH  (\(color.oklchString))", systemImage: "circle.lefthalf.filled")
                }
                Button {
                    let swiftUI = String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", color.red, color.green, color.blue)
                    onCopyCustom(swiftUI, "\(primaryActionVerb == "Paste" ? "Pasted" : "Copied") SwiftUI Color")
                } label: {
                    Label("SwiftUI Color(…)", systemImage: "swift")
                }
            } label: {
                Label("\(primaryActionVerb) Color Format", systemImage: "eyedropper")
            }
        }

        if let ocr = item.ocrText, !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button {
                onCopyCustom(ocr, "\(primaryActionVerb == "Paste" ? "Pasted" : "Copied") OCR Text")
            } label: {
                Label("\(primaryActionVerb) Extracted OCR Text", systemImage: "text.viewfinder")
            }
        } else if item.kind == .image {
            Button(action: onRunOCR) {
                Label(
                    isOCRInProgress ? "Extracting Text (OCR)…" : "Extract Text from Image (OCR)",
                    systemImage: "text.viewfinder"
                )
            }
            .disabled(isOCRInProgress)
        }

        if item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file {
            Button(action: onQuickEdit) {
                Label("Quick Edit Clip…", systemImage: "pencil")
            }

            Menu {
                Button { onApplyTransform(.uppercase) } label: { Label("UPPERCASE", systemImage: "textformat.size.larger") }
                Button { onApplyTransform(.lowercase) } label: { Label("lowercase", systemImage: "textformat.size.smaller") }
                Button { onApplyTransform(.titleCase) } label: { Label("Title Case", systemImage: "textformat") }
                Divider()
                Button { onApplyTransform(.trimWhitespace) } label: { Label("Trim Whitespace", systemImage: "scissors") }
                Button { onApplyTransform(.unwrapPDFLines) } label: { Label("Unwrap PDF Lines", systemImage: "text.alignleft") }
                Button { onApplyTransform(.prettyPrintJSON) } label: { Label("Format JSON", systemImage: "curlybraces") }
                if item.kind != .url {
                    Button { onApplyTransform(.stripURLTrackers) } label: { Label("Strip URL Trackers", systemImage: "link.badge.plus") }
                }
                if URLHumanizer.humanize(item.plainTextPreview) != nil {
                    Button { onApplyTransform(.humanizeURL) } label: { Label("Humanize International URL", systemImage: "globe") }
                }
                if DefaultContentAnalyzer.hasSmartOrInvisibleCodePunctuation(item.plainTextPreview) {
                    Button { onApplyTransform(.cleanCodePunctuation) } label: { Label("Clean Smart Quotes & Invisible Chars", systemImage: "chevron.left.forwardslash.chevron.right") }
                }
                if DefaultContentAnalyzer.hasMixedBiDi(item.plainTextPreview) {
                    Button { onApplyTransform(.isolateBiDi) } label: { Label("BiDi-Safe Isolate (RTL / LTR)", systemImage: "arrow.left.arrow.right") }
                }
                if DefaultContentAnalyzer.hasFullwidthCJK(item.plainTextPreview) {
                    Button { onApplyTransform(.cjkWidthNormalize) } label: { Label("Fullwidth → Halfwidth (CJK)", systemImage: "character.ja") }
                }
                if BilingualFontEngine.containsArabicScript(item.plainTextPreview)
                    || item.plainTextPreview.unicodeScalars.contains(where: { (0x0660...0x0669).contains($0.value) || (0x06F0...0x06F9).contains($0.value) }) {
                    Divider()
                    Button { onApplyTransform(.normalizePersian) } label: { Label("Normalize Persian (ی / ک)", systemImage: "character.textbox") }
                    Button { onApplyTransform(.digitsToPersian) } label: { Label("Digits → Persian (۰-۹)", systemImage: "textformat.123") }
                    Button { onApplyTransform(.digitsToEnglish) } label: { Label("Digits → English (0-9)", systemImage: "number") }
                }
            } label: {
                Label("Transform & \(primaryActionVerb)", systemImage: "wand.and.stars")
            }
        }

        Button(action: onInspect) {
            Label(item.kind == .image ? "Content Lens, Palette & Squish…" : "Open Content Lens…", systemImage: "sparkle.magnifyingglass")
        }

        if item.sensitivity != .sensitiveSecret {
            if item.kind == .image || item.kind == .file {
                Button(action: onQuickLook) {
                    Label("Quick Look Preview", systemImage: "eye")
                }
            }

            Button(action: onShare) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        }

        Divider()

        if airClipEnabled && item.sensitivity != .sensitiveSecret {
            Button(action: onPinToAir) {
                Label("Pin to Air (Float on Screen)", systemImage: "macwindow.on.rectangle")
            }
        }

        Button(action: onTogglePin) {
            Label(item.isPinned ? "Unpin Clip" : "Pin Permanently", systemImage: item.isPinned ? "pin.slash" : "pin.fill")
        }

        Menu {
            if pinboards.isEmpty {
                Button {
                    onCreateQuickPinboard()
                } label: {
                    Label("Create \"Favorites\" Pinboard & Assign", systemImage: "plus.circle")
                }
            } else {
                Button { onAssignPinboard(nil) } label: {
                    if item.pinboardID == nil {
                        Label("None", systemImage: "checkmark")
                    } else {
                        Text("None")
                    }
                }
                Divider()
                ForEach(pinboards) { board in
                    Button { onAssignPinboard(board.id) } label: {
                        if item.pinboardID == board.id {
                            Label(board.name, systemImage: "checkmark")
                        } else {
                            Label(board.name, systemImage: board.symbolName)
                        }
                    }
                }
            }
        } label: {
            Label("Assign to Pinboard", systemImage: "bookmark")
        }

        if pasteSequenceEnabled && item.sensitivity != .sensitiveSecret {
            Button(action: onEnqueue) {
                Label("Add to Paste Sequence", systemImage: "arrow.right.to.line.compact")
            }
        }

        Button(action: onToggleMultiSelect) {
            Label(
                isMultiSelected ? "Deselect" : "Select",
                systemImage: isMultiSelected ? "checkmark.circle.fill" : "checkmark.circle"
            )
        }

        if let appName = item.sourceAppName, !appName.isEmpty {
            Button { onFilterByApp(appName) } label: {
                Label("Filter Clips from \(appName)", systemImage: "line.3.horizontal.decrease.circle")
            }
        }

        if item.sensitivity != .sensitiveSecret {
            Button(action: onMarkAsSecret) {
                Label("Move to Secret Vault (RAM-Only)", systemImage: "lock.shield")
            }
        }

        Divider()

        Button(role: .destructive, action: onDelete) {
            Label("Move to Trash", systemImage: "trash")
        }
    }
}
