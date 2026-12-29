import AppKit
import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem

/// Native AppKit `NSMenu` context menu builder for `ClipCardView`, extracted for single-responsibility clarity.
/// Supports single-clip contextual actions, multi-select batch actions, and Trash restoration with guaranteed SF Symbol icons.
extension ClipCardView {
    private var primaryActionVerb: String {
        isAutoPasteReady ? "Paste" : "Copy"
    }

    func buildCardContextMenuEntries() -> [NativeMenuEntry] {
        if isMultiSelected && selectedCount > 1 {
            return buildBatchSelectionMenuEntries()
        } else if isInTrash {
            return [
                .item(title: "Restore from Trash", systemImage: "arrow.uturn.backward", action: onRestore),
                .separator,
                .item(title: "Delete Permanently", systemImage: "trash.slash", action: onDelete)
            ]
        } else {
            return buildSingleClipMenuEntries()
        }
    }

    private func buildBatchSelectionMenuEntries() -> [NativeMenuEntry] {
        if isInTrash {
            return [
                .item(title: "Restore \(selectedCount) Clips", systemImage: "arrow.uturn.backward", action: onRestoreSelected),
                .separator,
                .item(title: "Delete \(selectedCount) Clips Permanently", systemImage: "trash.slash", action: onDeleteSelected),
                .separator,
                .item(title: "Clear Selection", systemImage: "xmark.circle", action: onClearSelection)
            ]
        }

        var entries: [NativeMenuEntry] = [
            .item(
                title: "\(primaryActionVerb) \(selectedCount) Selected Clips",
                systemImage: isAutoPasteReady ? "doc.on.clipboard" : "doc.on.doc",
                action: onCommitSelected
            )
        ]

        if canMergeSelectedText {
            var mergeChildren: [NativeMenuEntry] = ClipMergeStyle.allCases.map { style in
                .item(title: style.displayName, systemImage: style.symbolName) {
                    onMergeSelected(style, false, false)
                }
            }
            mergeChildren.append(.separator)
            let reverseChildren: [NativeMenuEntry] = ClipMergeStyle.allCases.map { style in
                .item(title: style.displayName, systemImage: style.symbolName) {
                    onMergeSelected(style, true, false)
                }
            }
            mergeChildren.append(.submenu(title: "Reverse Order", systemImage: "arrow.up.arrow.down", children: reverseChildren))
            mergeChildren.append(.separator)
            mergeChildren.append(.item(title: "Save Merged as New Clip", systemImage: "plus.rectangle.on.rectangle") {
                onMergeSelected(.doubleNewline, false, true)
            })
            entries.append(.submenu(title: "Merge & \(primaryActionVerb)", systemImage: "arrow.triangle.merge", children: mergeChildren))
        }

        if pasteSequenceEnabled {
            entries.append(.item(
                title: "Add \(selectedCount) Clips to Paste Sequence",
                systemImage: "arrow.right.to.line.compact",
                action: onEnqueueSelected
            ))
        }

        entries.append(.separator)
        entries.append(.item(title: "Pin \(selectedCount) Clips", systemImage: "pin.fill", action: onPinSelected))

        if !pinboards.isEmpty {
            var boardChildren: [NativeMenuEntry] = [
                .item(title: "None", systemImage: nil) { onAssignSelectedPinboard(nil) },
                .separator
            ]
            for board in pinboards {
                boardChildren.append(.item(title: board.name, systemImage: board.symbolName) {
                    onAssignSelectedPinboard(board.id)
                })
            }
            entries.append(.submenu(title: "Assign \(selectedCount) Clips to Pinboard", systemImage: "bookmark", children: boardChildren))
        }

        entries.append(.separator)
        entries.append(.item(title: "Clear Selection", systemImage: "xmark.circle", action: onClearSelection))
        entries.append(.item(title: "Move \(selectedCount) Clips to Trash", systemImage: "trash", action: onDeleteSelected))
        return entries
    }

    private func buildSingleClipMenuEntries() -> [NativeMenuEntry] {
        var entries: [NativeMenuEntry] = []

        let primaryTitle = (item.kind == .richText && isDefaultPlainText)
            ? "\(primaryActionVerb) (Plain Text)"
            : primaryActionVerb
        entries.append(.item(
            title: primaryTitle,
            systemImage: isAutoPasteReady ? "doc.on.clipboard" : "doc.on.doc"
        ) { onCopy(false) })

        if item.kind == .richText {
            if isDefaultPlainText {
                entries.append(.item(title: "\(primaryActionVerb) with Formatting", systemImage: "textformat") { onCopy(true) })
            } else {
                entries.append(.item(title: "\(primaryActionVerb) as Plain Text", systemImage: "text.alignleft") { onCopy(true) })
            }
        } else if item.kind == .file {
            entries.append(.item(title: "\(primaryActionVerb) File Path", systemImage: "link") { onCopy(true) })
        }

        var morePasteChildren: [NativeMenuEntry] = [
            .item(title: "Copy & Keep Open", systemImage: "rectangle.on.rectangle", action: onCopyKeepOpen)
        ]
        if item.kind == .file, let summary = fileSummary {
            morePasteChildren.append(.item(title: "Copy File Path & Keep Open", systemImage: "doc.on.doc") {
                onCopyCustomKeepOpen(summary.urls.map(\.path).joined(separator: "\n"), "Copied File Path")
            })
        }
        #if DIRECT_DISTRIBUTION
        if item.kind != .image && item.kind != .file && item.sensitivity != .sensitiveSecret {
            morePasteChildren.append(.item(title: "Ghost Type (Locked Fields)", systemImage: "keyboard", action: onGhostType))
        }
        #endif
        if item.kind != .image && item.kind != .file && item.sensitivity != .sensitiveSecret {
            morePasteChildren.append(.item(title: "Send to System Find", systemImage: "text.magnifyingglass", action: onSendToSystemFind))
        }
        if item.kind == .richText {
            morePasteChildren.append(.item(title: "Copy Text Style", systemImage: "textformat", action: onCopyTextStyle))
        }
        if item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file {
            morePasteChildren.append(.separator)
            morePasteChildren.append(.item(
                title: isSpeaking ? "Stop Speaking" : "Speak Clip",
                systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2",
                action: onSpeak
            ))
        }
        entries.append(.submenu(
            title: isAutoPasteReady ? "More Paste Options" : "More Copy Options",
            systemImage: "ellipsis.circle",
            children: morePasteChildren
        ))

        entries.append(.separator)

        if item.kind == .file, let summary = fileSummary {
            entries.append(.item(
                title: "Reveal in Finder",
                systemImage: "folder",
                isEnabled: summary.primary.exists
            ) {
                NSWorkspace.shared.activateFileViewerSelecting(summary.urls)
            })
        }

        if item.kind == .image {
            entries.append(.item(title: "Save Image As…", systemImage: "square.and.arrow.down", action: onSaveImageAs))
        }

        if item.kind == .url {
            entries.append(.item(title: "Open Link in Browser", systemImage: "safari", action: onOpenURL))
            entries.append(.item(title: "\(primaryActionVerb) Clean URL (Strip Trackers)", systemImage: "sparkles", action: onCopyCleanURL))
        }

        if let color = detectedColor {
            let verbPast = primaryActionVerb == "Paste" ? "Pasted" : "Copied"
            let swiftUI = String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", color.red, color.green, color.blue)
            entries.append(.submenu(
                title: "\(primaryActionVerb) Color Format",
                systemImage: "eyedropper",
                children: [
                    .item(title: "HEX  (\(color.hexString))", systemImage: "number") { onCopyCustom(color.hexString, "\(verbPast) HEX") },
                    .item(title: "RGB  (\(color.rgbString))", systemImage: "paintpalette") { onCopyCustom(color.rgbString, "\(verbPast) RGB") },
                    .item(title: "OKLCH  (\(color.oklchString))", systemImage: "circle.lefthalf.filled") { onCopyCustom(color.oklchString, "\(verbPast) OKLCH") },
                    .item(title: "SwiftUI Color(…)", systemImage: "swift") { onCopyCustom(swiftUI, "\(verbPast) SwiftUI Color") }
                ]
            ))
        }

        if let ocr = item.ocrText, !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entries.append(.item(title: "\(primaryActionVerb) Extracted OCR Text", systemImage: "text.viewfinder") {
                onCopyCustom(ocr, "\(primaryActionVerb == "Paste" ? "Pasted" : "Copied") OCR Text")
            })
        } else if item.kind == .image {
            entries.append(.item(
                title: isOCRInProgress ? "Extracting Text (OCR)…" : "Extract Text from Image (OCR)",
                systemImage: "text.viewfinder",
                isEnabled: !isOCRInProgress,
                action: onRunOCR
            ))
        }

        if item.sensitivity != .sensitiveSecret && item.kind != .image && item.kind != .file {
            entries.append(.item(title: "Quick Edit Clip…", systemImage: "pencil", action: onQuickEdit))

            var transformChildren: [NativeMenuEntry] = [
                .item(title: "UPPERCASE", systemImage: "textformat.size.larger") { onApplyTransform(.uppercase) },
                .item(title: "lowercase", systemImage: "textformat.size.smaller") { onApplyTransform(.lowercase) },
                .item(title: "Title Case", systemImage: "textformat") { onApplyTransform(.titleCase) },
                .separator,
                .item(title: "Trim Whitespace", systemImage: "scissors") { onApplyTransform(.trimWhitespace) },
                .item(title: "Unwrap PDF Lines", systemImage: "text.alignleft") { onApplyTransform(.unwrapPDFLines) },
                .item(title: "Format JSON", systemImage: "curlybraces") { onApplyTransform(.prettyPrintJSON) }
            ]
            if item.kind != .url {
                transformChildren.append(.item(title: "Strip URL Trackers", systemImage: "link.badge.plus") { onApplyTransform(.stripURLTrackers) })
            }
            if URLHumanizer.humanize(item.plainTextPreview) != nil {
                transformChildren.append(.item(title: "Humanize International URL", systemImage: "globe") { onApplyTransform(.humanizeURL) })
            }
            if DefaultContentAnalyzer.hasSmartOrInvisibleCodePunctuation(item.plainTextPreview) {
                transformChildren.append(.item(title: "Clean Smart Quotes & Invisible Chars", systemImage: "chevron.left.forwardslash.chevron.right") { onApplyTransform(.cleanCodePunctuation) })
            }
            if DefaultContentAnalyzer.hasMixedBiDi(item.plainTextPreview) {
                transformChildren.append(.item(title: "BiDi-Safe Isolate (RTL / LTR)", systemImage: "arrow.left.arrow.right") { onApplyTransform(.isolateBiDi) })
            }
            if DefaultContentAnalyzer.hasFullwidthCJK(item.plainTextPreview) {
                transformChildren.append(.item(title: "Fullwidth → Halfwidth (CJK)", systemImage: "character.ja") { onApplyTransform(.cjkWidthNormalize) })
            }
            if BilingualFontEngine.containsArabicScript(item.plainTextPreview)
                || item.plainTextPreview.unicodeScalars.contains(where: { (0x0660...0x0669).contains($0.value) || (0x06F0...0x06F9).contains($0.value) }) {
                transformChildren.append(.separator)
                transformChildren.append(.item(title: "Normalize Persian (ی / ک)", systemImage: "character.textbox") { onApplyTransform(.normalizePersian) })
                transformChildren.append(.item(title: "Digits → Persian (۰-۹)", systemImage: "textformat.123") { onApplyTransform(.digitsToPersian) })
                transformChildren.append(.item(title: "Digits → English (0-9)", systemImage: "number") { onApplyTransform(.digitsToEnglish) })
            }
            entries.append(.submenu(title: "Transform & \(primaryActionVerb)", systemImage: "wand.and.stars", children: transformChildren))
        }

        entries.append(.item(
            title: item.kind == .image ? "Content Lens, Palette & Squish…" : "Open Content Lens…",
            systemImage: "sparkle.magnifyingglass",
            action: onInspect
        ))

        if item.sensitivity != .sensitiveSecret {
            if item.kind == .image || item.kind == .file {
                entries.append(.item(title: "Quick Look Preview", systemImage: "eye", action: onQuickLook))
            }
            entries.append(.item(title: "Share…", systemImage: "square.and.arrow.up", action: onShare))
        }

        entries.append(.separator)

        if airClipEnabled && item.sensitivity != .sensitiveSecret {
            entries.append(.item(title: "Pin to Air (Float on Screen)", systemImage: "macwindow.on.rectangle", action: onPinToAir))
        }

        entries.append(.item(
            title: item.isPinned ? "Unpin Clip" : "Pin Permanently",
            systemImage: item.isPinned ? "pin.slash" : "pin.fill",
            action: onTogglePin
        ))

        var pinboardChildren: [NativeMenuEntry] = []
        if pinboards.isEmpty {
            pinboardChildren.append(.item(title: "Create \"Favorites\" Pinboard & Assign", systemImage: "plus.circle", action: onCreateQuickPinboard))
        } else {
            pinboardChildren.append(.item(title: "None", systemImage: nil, isChecked: item.pinboardID == nil) { onAssignPinboard(nil) })
            pinboardChildren.append(.separator)
            for board in pinboards {
                pinboardChildren.append(.item(
                    title: board.name,
                    systemImage: board.symbolName,
                    isChecked: item.pinboardID == board.id
                ) { onAssignPinboard(board.id) })
            }
        }
        entries.append(.submenu(title: "Assign to Pinboard", systemImage: "bookmark", children: pinboardChildren))

        if pasteSequenceEnabled && item.sensitivity != .sensitiveSecret {
            entries.append(.item(title: "Add to Paste Sequence", systemImage: "arrow.right.to.line.compact", action: onEnqueue))
        }

        entries.append(.item(
            title: isMultiSelected ? "Deselect" : "Select",
            systemImage: isMultiSelected ? "checkmark.circle.fill" : "checkmark.circle",
            action: onToggleMultiSelect
        ))

        if let appName = item.sourceAppName, !appName.isEmpty {
            entries.append(.item(title: "Filter Clips from \(appName)", systemImage: "line.3.horizontal.decrease.circle") {
                onFilterByApp(appName)
            })
        }

        if item.sensitivity != .sensitiveSecret {
            entries.append(.item(title: "Move to Secret Vault (RAM-Only)", systemImage: "lock.shield", action: onMarkAsSecret))
        }

        entries.append(.separator)
        entries.append(.item(title: "Move to Trash", systemImage: "trash", action: onDelete))

        return entries
    }
}
