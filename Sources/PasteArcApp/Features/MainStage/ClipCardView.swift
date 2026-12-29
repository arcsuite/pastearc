import AppKit
import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem
import PlatformServices

/// Modular clip card presentation modes supporting all 4 center-stage views.
enum ClipCardPresentation {
    case spotlightRow
    case horizontalGridCard
}

@MainActor
@Observable
private final class CardHoverBox {
    var isHovered: Bool = false
}

/// Spotlight-clean list row or visual grid card featuring:
/// - Authentic macOS Source App Icons on every item (cached via AppIconCache)
/// - Live 60s relative timestamps + 1s countdown for self-destructing secrets
/// - Search match highlighting, live OCR indicator, Rich Text badge, and optional Single-Click-to-Paste.
struct ClipCardView: View {
    let item: ClipItem
    let quickIndex: Int?
    let isSelected: Bool
    let isMultiSelected: Bool
    let showMultiSelectCheckbox: Bool
    let isCompactDensity: Bool
    let singleClickToCopy: Bool
    var showShortcutHints: Bool = false
    let isOCRInProgress: Bool
    let searchHighlightQuery: String
    let presentation: ClipCardPresentation
    var horizontalCardHeight: CGFloat = 224
    var horizontalCardWidth: CGFloat = 264
    var isDissolving: Bool = false
    var isReassembling: Bool = false
    var snapStartedAt: Date? = nil
    var actionShimmerTrigger: Int = 0
    let fontScale: CGFloat
    let selectionNamespace: Namespace.ID
    let thumbnail: NSImage?
    let dragFileURL: URL?
    let detectedColor: ColorValue?
    let pinboards: [Pinboard]
    let isInTrash: Bool
    var isAutoPasteReady: Bool = true
    var isDefaultPlainText: Bool = false
    var isWindowVisible: Bool = true
    var airClipEnabled: Bool = true
    var pasteSequenceEnabled: Bool = true
    var selectedCount: Int = 0
    var canMergeSelectedText: Bool = false
    let onSelect: () -> Void
    let onCopy: (Bool) -> Void
    let onCopyKeepOpen: () -> Void
    let onQuickEdit: () -> Void
    let onOpenURL: () -> Void
    let onCopyCleanURL: () -> Void
    let onSaveImageAs: () -> Void
    var onRunOCR: () -> Void = {}
    let onApplyTransform: (TextTransformation) -> Void
    let onCopyCustom: (String, String) -> Void
    var onCopyCustomKeepOpen: (String, String) -> Void = { _, _ in }
    let onFilterByApp: (String) -> Void
    let onGhostType: () -> Void
    var onSendToSystemFind: () -> Void = {}
    var onCopyTextStyle: () -> Void = {}
    let onToggleMultiSelect: () -> Void
    var onCommandToggleMultiSelect: () -> Void = {}
    var onShiftSelectRange: () -> Void = {}
    var onCommitSelected: () -> Void = {}
    var onMergeSelected: (ClipMergeStyle, Bool, Bool) -> Void = { _, _, _ in }
    var onPinSelected: () -> Void = {}
    var onAssignSelectedPinboard: (UUID?) -> Void = { _ in }
    var onEnqueueSelected: () -> Void = {}
    var onDeleteSelected: () -> Void = {}
    var onRestoreSelected: () -> Void = {}
    var onClearSelection: () -> Void = {}
    let onInspect: () -> Void
    var onQuickLook: () -> Void = {}
    var onShare: () -> Void = {}
    var isSpeaking: Bool = false
    var onSpeak: () -> Void = {}
    let onTogglePin: () -> Void
    var onPinToAir: () -> Void = {}
    var tearOffDragEnabled: Bool = false
    var onTearOffToAir: ((NSPoint) -> Void)? = nil
    let onEnqueue: () -> Void
    let onAssignPinboard: (UUID?) -> Void
    let onCreateQuickPinboard: () -> Void
    var onMarkAsSecret: () -> Void = {}
    let onDelete: () -> Void
    let onRestore: () -> Void
    let onDragStart: () -> Void
    var dragProvider: (() -> NSItemProvider)? = nil
    var dragPasteboardItemsProvider: (() -> [NSPasteboardItem])? = nil
    var dragCountProvider: (() -> Int)? = nil
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency
    @Environment(\.pasteArcIsSolidSurface) var isSolidSurface
    private let hoverBox = CardHoverBox()

    private var liftState: CardLiftVisualState {
        CardDragScrollRouter.shared.liftState(for: item.id)
    }

    private var sourceAppIcon: NSImage? {
        AppIconCache.shared.icon(bundleID: item.sourceBundleID, appName: item.sourceAppName)
    }

    var fileSummary: FileClipVisualSummary? {
        guard item.kind == .file else { return nil }
        return FileVisualMetadataCache.shared.summary(for: item)
    }

    private var kindAccent: Color {
        switch item.kind {
        case .code: Color(nsColor: .systemIndigo)
        case .url: Color(nsColor: .systemTeal)
        case .image: Color(nsColor: .systemPurple)
        case .file: fileSummary?.primary.accentColor ?? Color(nsColor: .systemOrange)
        case .color:
            if let c = detectedColor {
                Color(red: c.red, green: c.green, blue: c.blue, opacity: 1.0)
            } else {
                ColorTokens.accent
            }
        case .richText: Color(nsColor: .systemBlue)
        case .plainText: ColorTokens.accent
        }
    }

    private var kindAccentNSColor: NSColor {
        switch item.kind {
        case .code: .systemIndigo
        case .url: .systemTeal
        case .image: .systemPurple
        case .file: .systemOrange
        case .color:
            if let c = detectedColor {
                NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1.0)
            } else {
                .controlAccentColor
            }
        case .richText: .systemBlue
        case .plainText: .controlAccentColor
        }
    }

    var body: some View {
        let snapTint: Color = item.sensitivity == .sensitiveSecret ? ColorTokens.sensitiveWarning : kindAccent
        let shimmerRadius: CGFloat = presentation == .spotlightRow ? 10 : 14
        let cardCore = Group {
            switch presentation {
            case .spotlightRow:
                spotlightRowBody
            case .horizontalGridCard:
                gridCardBody(
                    width: horizontalCardWidth,
                    fixedHeight: horizontalCardHeight,
                    previewLines: horizontalCardHeight >= 235 ? 6 : 5,
                    imageHeight: max(92, horizontalCardHeight - 112)
                )
            }
        }
        .overlay(GentlemanActionShimmerOverlay(trigger: actionShimmerTrigger, tint: kindAccent, cornerRadius: shimmerRadius))

        Group {
            if isDissolving || isReassembling {
                ThanosDissolveContainer(
                    isDissolving: isDissolving,
                    isReassembling: isReassembling,
                    startedAt: snapStartedAt,
                    tint: snapTint,
                    cornerRadius: shimmerRadius,
                    duration: 0.64,
                    particleCount: presentation == .spotlightRow ? 2400 : 3200
                ) {
                    cardCore
                }
            } else {
                cardCore
            }
        }
        .zIndex((isDissolving || isReassembling) ? 120 : 0)
        .contentShape(Rectangle())
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            let clickCount = NSApp.currentEvent?.clickCount ?? 1
            if clickCount >= 2 {
                if isMultiSelected && selectedCount > 1 {
                    if isInTrash {
                        onRestoreSelected()
                    } else {
                        onCommitSelected()
                    }
                    return
                }
                if isInTrash {
                    onRestore()
                } else {
                    onCopy(flags.contains(.shift))
                }
                return
            }
            if flags.contains(.command) {
                onCommandToggleMultiSelect()
            } else if flags.contains(.shift) {
                if singleClickToCopy && !showMultiSelectCheckbox && !isInTrash {
                    onCopy(true)
                } else {
                    onShiftSelectRange()
                }
            } else if flags.contains(.option), !isInTrash, pasteSequenceEnabled {
                onEnqueue()
            } else if singleClickToCopy && !showMultiSelectCheckbox && !isInTrash {
                onCopy(false)
            } else {
                onSelect()
            }
        }
        .scaleEffect(liftState.isDragging ? 0.93 : (liftState.isHoldLifted ? 0.975 : 1.0))
        .opacity(liftState.isDragging ? 0.42 : (liftState.isHoldLifted ? 0.88 : 1.0))
        .overlay {
            if liftState.isHoldLifted {
                RoundedRectangle(cornerRadius: shimmerRadius, style: .continuous)
                    .strokeBorder(kindAccent.opacity(0.65), lineWidth: 1.4)
                    .shadow(color: kindAccent.opacity(0.28), radius: 8, y: 2)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: liftState.isHoldLifted)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: liftState.isDragging)
        .background(
            CardDragSourceBridge(
                scrollAxis: presentation == .horizontalGridCard ? .horizontal : .vertical,
                liftState: liftState,
                hasBottomRightButtons: presentation == .horizontalGridCard,
                hasTrailingRowButtons: presentation == .spotlightRow && hoverBox.isHovered,
                hasLeadingCheckbox: showMultiSelectCheckbox || isMultiSelected,
                tokenMetadata: CardDragTokenMetadata(
                    title: item.title ?? fileSummary?.titleLine ?? primaryLine,
                    subtitle: item.sourceAppName ?? item.kind.displayName,
                    symbolName: item.kind.symbolName,
                    accentNSColor: kindAccentNSColor,
                    thumbnail: thumbnail ?? fileSummary?.primary.quickLookThumbnail,
                    sourceAppIcon: item.kind == .file ? fileSummary?.primary.systemIcon : sourceAppIcon,
                    swatchNSColor: detectedColor.map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha) },
                    isSecret: item.sensitivity == .sensitiveSecret,
                    isDark: colorScheme == .dark
                ),
                dragCountProvider: { dragCountProvider?() ?? 1 },
                onDragStart: onDragStart,
                tearOffEnabled: tearOffDragEnabled && !isInTrash,
                onTearOffAtPoint: onTearOffToAir,
                pasteboardItemsProvider: {
                    if let dragPasteboardItemsProvider {
                        return dragPasteboardItemsProvider()
                    }
                    let pbItem = NSPasteboardItem()
                    pbItem.setString(morphedDragPayload(), forType: .string)
                    return [pbItem]
                }
            )
        )
        .nativeContextMenu { buildCardContextMenuEntries() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityHint(
            isInTrash
                ? "Click to select, double-click or press Return to restore, or use actions to delete permanently."
                : "Click to select, double-click or press Return to paste, Shift-Return for plain text."
        )
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityActions {
            if isInTrash {
                Button("Restore Clip", action: onRestore)
                Button("Delete Permanently", action: onDelete)
            } else {
                Button(isAutoPasteReady ? "Paste" : "Copy") { onCopy(false) }
                Button(isAutoPasteReady ? "Paste Plain Text" : "Copy Plain Text") { onCopy(true) }
                Button(item.isPinned ? "Unpin Clip" : "Pin Clip", action: onTogglePin)
                Button("Inspect in Content Lens", action: onInspect)
                if pasteSequenceEnabled && item.sensitivity != .sensitiveSecret {
                    Button("Add to Paste Sequence", action: onEnqueue)
                }
                Button("Move to Trash", action: onDelete)
            }
        }
    }

    private var spotlightRowBody: some View {
        HStack(spacing: 10) {
            if showMultiSelectCheckbox || isMultiSelected {
                Button(action: onToggleMultiSelect) {
                    Image(systemName: isMultiSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(isMultiSelected ? ColorTokens.accent : ColorTokens.secondaryText)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.72).combined(with: .opacity))
            }

            leadingIconBadge(size: isCompactDensity ? 24 : 28)

            VStack(alignment: .leading, spacing: isCompactDensity ? 1 : 2) {
                if item.sensitivity == .sensitiveSecret {
                    HStack(spacing: 5) {
                        Text("Protected Secret")
                            .font(.system(size: 13 * fontScale, weight: .medium))
                            .foregroundStyle(ColorTokens.primaryText)
                        if let expiresAt = item.expiresAt, isWindowVisible {
                            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                let remaining = max(0, Int(expiresAt.timeIntervalSince(context.date)))
                                Text("\(remaining)s")
                                    .font(.system(size: 10.5 * fontScale, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                                    .foregroundStyle(ColorTokens.sensitiveWarning)
                            }
                        }
                    }
                } else if let summary = fileSummary {
                    let rowText = item.title ?? summary.titleLine
                    HStack(spacing: 6) {
                        highlightedText(rowText)
                            .font(BilingualFontEngine.font(for: rowText, size: (isCompactDensity ? 12.5 : 13) * fontScale, weight: .medium))
                            .foregroundStyle(summary.primary.exists ? ColorTokens.primaryText : ColorTokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if isCompactDensity {
                            fileExtensionPill(summary.isMultiFile ? "\(summary.totalCount) FILES" : summary.primary.extensionBadge, accent: summary.primary.accentColor, compact: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    let rowText = item.title ?? primaryLine
                    let isRTL = item.kind != .code && item.kind != .url && BilingualFontEngine.prefersRightToLeft(rowText)
                    highlightedText(rowText)
                        .font(item.kind == .code
                            ? .system(size: (isCompactDensity ? 12 : 12.5) * fontScale, weight: .medium, design: .monospaced)
                            : BilingualFontEngine.font(for: rowText, size: (isCompactDensity ? 12.5 : 13) * fontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .bilingualTextLayout(isRTL: isRTL)
                }

                if !isCompactDensity {
                    if let summary = fileSummary {
                        HStack(spacing: 5) {
                            fileExtensionPill(summary.isMultiFile ? "\(summary.totalCount) FILES" : summary.primary.extensionBadge, accent: summary.primary.accentColor, compact: true)
                            if !summary.subtitleMeta.isEmpty {
                                Text(summary.subtitleMeta)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            Text("·")
                            Text(RelativeTimeFormatter.string(for: item.createdAt))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .font(.system(size: 11 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                    } else {
                        HStack(spacing: 5) {
                            Text(item.sourceAppName ?? item.kind.displayName)
                                .lineLimit(1)
                            Text("·")
                            Text(RelativeTimeFormatter.string(for: item.createdAt))
                                .monospacedDigit()
                                .lineLimit(1)
                            if isOCRInProgress {
                                Text("· OCR…")
                                    .foregroundStyle(ColorTokens.accent)
                            } else if item.kind == .richText {
                                Text("· Rich")
                                    .foregroundStyle(ColorTokens.accent.opacity(0.85))
                            }
                        }
                        .font(.system(size: 11 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                    }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(ColorTokens.accent)
                }

                if showShortcutHints, let quickIndex {
                    KeycapBadge("⌘\(quickIndex)", fontScale: fontScale)
                }
            }
            .opacity((hoverBox.isHovered && !liftState.isDragging) ? 0.0 : 1.0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isCompactDensity ? 5.5 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let highContrast = colorSchemeContrast == .increased
            if isSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(kindAccent.opacity(highContrast ? 0.22 : 0.15))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(kindAccent.opacity(highContrast ? 0.80 : 0.32), lineWidth: highContrast ? 1.45 : 0.9)
                    )
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(kindAccent)
                            .frame(width: highContrast ? 3.0 : 2.5, height: isCompactDensity ? 14 : 18)
                            .padding(.leading, 2.5)
                            .matchedGeometryEffect(id: "ActiveClipRowRail", in: selectionNamespace)
                    }
                    .matchedGeometryEffect(id: "ActiveClipRowSelection", in: selectionNamespace)
            } else if isMultiSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ColorTokens.accent.opacity(highContrast ? 0.18 : 0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(ColorTokens.accent.opacity(highContrast ? 0.72 : 0.0), lineWidth: highContrast ? 1.2 : 0)
                    )
            }
        }
        .overlay(alignment: .trailing) {
            // Float quick actions over the trailing edge so hovering NEVER shrinks or shifts LTR/RTL row text
            if hoverBox.isHovered && !liftState.isDragging {
                let useSolidPill = isSolidSurface || reduceTransparency
                spotlightRowQuickActions
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 3)
                    .background {
                        if useSolidPill {
                            Capsule()
                                .fill(colorScheme == .dark
                                    ? Color(nsColor: .windowBackgroundColor)
                                    : Color(nsColor: .controlBackgroundColor))
                        } else {
                            Capsule()
                                .fill(.ultraThinMaterial)
                                .overlay(
                                    Capsule()
                                        .fill(colorScheme == .dark
                                            ? Color.black.opacity(0.28)
                                            : Color.white.opacity(0.72))
                                )
                        }
                    }
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                useSolidPill
                                    ? Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12)
                                    : (colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.09)),
                                lineWidth: 0.65
                            )
                    )
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.09), radius: 5, y: 1.5)
                    .padding(.trailing, 7)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
            }
        }
        .livingRowSurface(isSelected: isSelected || isMultiSelected, tint: kindAccent, cornerRadius: 10)
        .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: hoverBox.isHovered)
        .onHover { hovering in
            hoverBox.isHovered = hovering
        }
    }

    @ViewBuilder
    private var spotlightRowQuickActions: some View {
        let controlHeight: CGFloat = isCompactDensity ? 21 : 23
        let neutralFill: Color = colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.065)
        HStack(spacing: 4) {
            if isInTrash {
                Button(action: onDelete) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(nsColor: .systemRed))
                        .frame(width: controlHeight, height: controlHeight)
                        .background(Color(nsColor: .systemRed).opacity(0.14))
                        .clipShape(Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .fixedSize()
                .accessibilityLabel("Delete Permanently")
                .help("Delete Permanently")

                Button(action: onRestore) {
                    Text("Restore")
                        .font(.system(size: 10 * fontScale, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: controlHeight)
                        .background(isSelected ? ColorTokens.accent : (colorScheme == .dark ? Color.white.opacity(0.15) : Color.black.opacity(0.10)))
                        .foregroundStyle(isSelected ? .white : ColorTokens.primaryText)
                        .clipShape(Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .fixedSize()
            } else {
                Button(action: onInspect) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ColorTokens.primaryText.opacity(0.76))
                        .frame(width: controlHeight, height: controlHeight)
                        .background(neutralFill)
                        .clipShape(Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .fixedSize()
                .accessibilityLabel("Inspect in Content Lens")
                .help(showShortcutHints ? "Content Lens (⌘I)" : "Content Lens")

                if item.kind != .image && item.sensitivity != .sensitiveSecret {
                    Button {
                        onCopy(true)
                    } label: {
                        Text(item.kind == .file ? "Path" : (isDefaultPlainText && item.kind == .richText ? "Rich" : "Plain"))
                            .font(.system(size: 10 * fontScale, weight: .medium))
                            .lineLimit(1)
                            .padding(.horizontal, 7.5)
                            .frame(height: controlHeight)
                            .background(neutralFill)
                            .foregroundStyle(ColorTokens.primaryText.opacity(0.84))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .fixedSize()
                    .help(item.kind == .file ? "Paste File Path (⇧↵)" : "Paste as Plain Text (⇧↵)")
                }

                Button {
                    onCopy(false)
                } label: {
                    Text(isAutoPasteReady ? "Paste" : "Copy")
                        .font(.system(size: 10 * fontScale, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: controlHeight)
                        .background(isSelected ? ColorTokens.accent : (colorScheme == .dark ? Color.white.opacity(0.15) : Color.black.opacity(0.10)))
                        .foregroundStyle(isSelected ? .white : ColorTokens.primaryText)
                        .clipShape(Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .fixedSize()
                .help(isAutoPasteReady ? "Paste now (↵)" : "Copy now (↵)")
            }
        }
        .fixedSize()
    }

    private func highlightedText(_ source: String) -> Text {
        guard !searchHighlightQuery.isEmpty, !source.isEmpty else {
            return Text(source)
        }
        let tokens = searchHighlightQuery
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return Text(source) }

        var attr = AttributedString(source)
        var matchedAny = false

        // Build a 1-to-1 character-folded projection for Persian/Arabic letters & digits
        // so highlighting matches "ی/ي", "ک/ك", "ه/ة", "ا/أ/آ", and Persian/Arabic digits without index drift.
        let sourceChars = Array(source)
        let foldedSource = String(sourceChars.map(Self.highlightFoldCharacter))

        for token in tokens {
            if let range = source.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]),
               let attrRange = Range(range, in: attr) {
                attr[attrRange].backgroundColor = ColorTokens.accent.opacity(0.24)
                attr[attrRange].foregroundColor = ColorTokens.primaryText
                matchedAny = true
                continue
            }
            let foldedToken = String(token.map(Self.highlightFoldCharacter))
            guard !foldedToken.isEmpty,
                  let foldedRange = foldedSource.range(of: foldedToken, options: [.caseInsensitive, .diacriticInsensitive]) else {
                continue
            }
            let startOffset = foldedSource.distance(from: foldedSource.startIndex, to: foldedRange.lowerBound)
            let endOffset = foldedSource.distance(from: foldedSource.startIndex, to: foldedRange.upperBound)
            if startOffset >= 0, endOffset <= sourceChars.count, startOffset < endOffset {
                let sIdx = source.index(source.startIndex, offsetBy: startOffset)
                let eIdx = source.index(source.startIndex, offsetBy: endOffset)
                if let attrRange = Range(sIdx..<eIdx, in: attr) {
                    attr[attrRange].backgroundColor = ColorTokens.accent.opacity(0.24)
                    attr[attrRange].foregroundColor = ColorTokens.primaryText
                    matchedAny = true
                }
            }
        }
        return matchedAny ? Text(attr) : Text(source)
    }

    private static func highlightFoldCharacter(_ ch: Character) -> Character {
        switch ch {
        case "ي", "ى", "ئ": return "ی"
        case "ك": return "ک"
        case "ة", "ۀ": return "ه"
        case "أ", "إ", "آ", "ٱ": return "ا"
        case "ؤ": return "و"
        case "۰", "٠": return "0"
        case "۱", "١": return "1"
        case "۲", "٢": return "2"
        case "۳", "٣": return "3"
        case "۴", "٤": return "4"
        case "۵", "٥": return "5"
        case "۶", "٦": return "6"
        case "۷", "٧": return "7"
        case "۸", "٨": return "8"
        case "۹", "٩": return "9"
        default: return ch
        }
    }

    private func gridCardBody(width: CGFloat?, fixedHeight: CGFloat?, previewLines: Int, imageHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if showMultiSelectCheckbox || isMultiSelected {
                    Button(action: onToggleMultiSelect) {
                        Image(systemName: isMultiSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 13))
                            .foregroundStyle(isMultiSelected ? ColorTokens.accent : ColorTokens.secondaryText)
                    }
                    .buttonStyle(.plain)
                }

                if let summary = fileSummary {
                    let fileTitle = item.title ?? summary.titleLine
                    VStack(alignment: .leading, spacing: 1) {
                        highlightedText(fileTitle)
                            .font(BilingualFontEngine.font(for: fileTitle, size: 12 * fontScale, weight: .semibold))
                            .foregroundStyle(summary.primary.exists ? ColorTokens.primaryText : ColorTokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .bilingualTextLayout(isRTL: BilingualFontEngine.prefersRightToLeft(fileTitle), expandWidth: false)
                        Text(summary.subtitleMeta.isEmpty ? summary.primary.category.displayLabel : summary.subtitleMeta)
                            .font(.system(size: 10 * fontScale))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)

                    fileExtensionPill(
                        summary.isMultiFile ? "\(summary.totalCount) FILES" : summary.primary.extensionBadge,
                        accent: summary.primary.accentColor,
                        compact: false
                    )
                } else {
                    sourceAppSmallIcon(size: 20)

                    VStack(alignment: .leading, spacing: 0) {
                        let headerTitle = item.title ?? item.sourceAppName ?? item.kind.displayName
                        Text(headerTitle)
                            .font(BilingualFontEngine.font(for: headerTitle, size: 12 * fontScale, weight: .semibold))
                            .foregroundStyle(ColorTokens.primaryText)
                            .lineLimit(1)
                            .bilingualTextLayout(isRTL: BilingualFontEngine.prefersRightToLeft(headerTitle), expandWidth: false)
                        Text(isOCRInProgress ? "OCR extracting…" : item.kind.displayName)
                            .font(.system(size: 10 * fontScale))
                            .foregroundStyle(isOCRInProgress ? ColorTokens.accent : ColorTokens.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                }

                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(ColorTokens.accent)
                }

                if showShortcutHints, let quickIndex {
                    KeycapBadge("⌘\(quickIndex)", fontScale: fontScale)
                }
            }

            if item.sensitivity == .sensitiveSecret {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(ColorTokens.sensitiveWarning)
                    Text("Ephemeral Glass Vault")
                        .font(.system(size: 12 * fontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.sensitiveWarning)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if let summary = fileSummary {
                fileGridHeroStage(summary: summary, stageHeight: imageHeight)
            } else if let color = detectedColor {
                let swatch = Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
                let fg: Color = color.prefersDarkForeground ? .black : .white
                VStack(alignment: .leading, spacing: 2) {
                    Text(color.hexString)
                        .font(.system(size: 15 * fontScale, weight: .bold, design: .monospaced))
                    Text(color.oklchString)
                        .font(.system(size: 10.5 * fontScale, design: .monospaced))
                        .opacity(0.85)
                }
                .foregroundStyle(fg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(swatch)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: imageHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(OCRScanLaserOverlay(isActive: isOCRInProgress, cornerRadius: 9))
            } else {
                let displayPreview = displayPreviewText
                let isRTL = item.kind != .code && item.kind != .url && BilingualFontEngine.prefersRightToLeft(displayPreview)
                let spacing = isRTL ? 4.5 : (BilingualFontEngine.recommendedLineSpacing(for: displayPreview) + 1.5)
                highlightedText(displayPreview)
                    .font(item.kind == .code
                        ? .system(size: 11.5 * fontScale, design: .monospaced)
                        : BilingualFontEngine.font(for: displayPreview, size: 12.5 * fontScale))
                    .lineSpacing(spacing)
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(previewLines)
                    .bilingualTextLayout(isRTL: isRTL)
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                Text(RelativeTimeFormatter.string(for: item.createdAt))
                    .font(.system(size: 10.5 * fontScale))
                    .monospacedDigit()
                    .foregroundStyle(ColorTokens.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if presentation == .horizontalGridCard {
                    let showActions = isSelected || hoverBox.isHovered
                    HStack(spacing: 5) {
                        if isInTrash {
                            Button(action: onDelete) {
                                Image(systemName: "trash.fill")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Color(nsColor: .systemRed))
                                    .frame(width: 24, height: 24)
                                    .background(Color(nsColor: .systemRed).opacity(0.14))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .fixedSize()
                            .accessibilityLabel("Delete Permanently")
                            .help("Delete Permanently")

                            Button(action: onRestore) {
                                Text("Restore")
                                    .font(.system(size: 10.5 * fontScale, weight: .semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10.5)
                                    .frame(height: 24)
                                    .background(isSelected ? ColorTokens.accent : (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)))
                                    .foregroundStyle(isSelected ? .white : ColorTokens.primaryText)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .fixedSize()
                        } else {
                            Button(action: onInspect) {
                                Image(systemName: "sparkle.magnifyingglass")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(ColorTokens.primaryText.opacity(0.76))
                                    .frame(width: 24, height: 24)
                                    .background(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .fixedSize()
                            .help(showShortcutHints ? "Content Lens (⌘I)" : "Content Lens")

                            if item.kind == .file || item.kind == .richText {
                                Button {
                                    onCopy(true)
                                } label: {
                                    Text(item.kind == .file ? "Path" : (isDefaultPlainText ? "Rich" : "Plain"))
                                        .font(.system(size: 10.5 * fontScale, weight: .medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 8.5)
                                        .frame(height: 24)
                                        .background(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065))
                                        .foregroundStyle(ColorTokens.primaryText.opacity(0.82))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(TactilePressButtonStyle())
                                .fixedSize()
                            }

                            Button {
                                onCopy(false)
                            } label: {
                                Text(isAutoPasteReady ? "Paste" : "Copy")
                                    .font(.system(size: 10.5 * fontScale, weight: .semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10.5)
                                    .frame(height: 24)
                                    .background(isSelected ? ColorTokens.accent : (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)))
                                    .foregroundStyle(isSelected ? .white : ColorTokens.primaryText)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .fixedSize()
                        }
                    }
                    .opacity(showActions ? 1.0 : 0.0)
                    .allowsHitTesting(showActions)
                    .animation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion), value: showActions)
                } else {
                    Text("\(item.characterCount) chars")
                        .font(.system(size: 10 * fontScale))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(ColorTokens.secondaryText)

                    Button(action: onInspect) {
                        Image(systemName: "sparkle.magnifyingglass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(0.05))
                            .clipShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help(showShortcutHints ? "Content Lens (⌘I)" : "Content Lens")
                }
            }
            .frame(height: 24)
        }
        .padding(14)
        .frame(width: width, height: fixedHeight, alignment: .topLeading)
        .frame(maxWidth: width ?? .infinity, maxHeight: fixedHeight ?? .infinity, alignment: .topLeading)
        .specularGlassCard(isSelected: isSelected || isMultiSelected, accentColor: kindAccent, isBento: true)
        .onHover { hovering in
            hoverBox.isHovered = hovering
        }
    }



    @ViewBuilder
    private func leadingIconBadge(size: CGFloat) -> some View {
        let radius: CGFloat = size * 0.26

        if let summary = fileSummary {
            ZStack(alignment: .bottomTrailing) {
                if let ql = summary.primary.quickLookThumbnail, !summary.isMultiFile {
                    Image(nsImage: ql)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                        )
                } else {
                    Image(nsImage: summary.primary.systemIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size, height: size)
                }

                if summary.isMultiFile {
                    Text("+" + String(summary.totalCount - 1))
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3.5)
                        .padding(.vertical, 1)
                        .background(summary.primary.accentColor)
                        .clipShape(Capsule())
                        .offset(x: 4, y: 3)
                }
            }
            .saturation(summary.primary.exists ? 1.0 : 0.25)
            .opacity(summary.primary.exists ? 1.0 : 0.68)
        } else if let color = detectedColor {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha))
                    .frame(width: size, height: size)
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.7)
                    )
                if let appIcon = sourceAppIcon {
                    Image(nsImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 13, height: 13)
                        .offset(x: 3, y: 3)
                }
            }
        } else if let thumbnail {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                if let appIcon = sourceAppIcon {
                    Image(nsImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 13, height: 13)
                        .offset(x: 3, y: 3)
                }
            }
        } else if item.sensitivity == .sensitiveSecret {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(ColorTokens.sensitiveWarning.opacity(0.18))
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: size * 0.48, weight: .medium))
                    .foregroundStyle(ColorTokens.sensitiveWarning)
            }
            .frame(width: size, height: size)
        } else if let appIcon = sourceAppIcon {
            Image(nsImage: appIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(kindAccent.opacity(isSelected ? 0.22 : 0.12))
                Image(systemName: item.kind.symbolName)
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(kindAccent)
            }
            .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private func sourceAppSmallIcon(size: CGFloat) -> some View {
        if let appIcon = sourceAppIcon {
            Image(nsImage: appIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(kindAccent.opacity(0.16))
                Image(systemName: item.kind.symbolName)
                    .font(.system(size: size * 0.54, weight: .medium))
                    .foregroundStyle(kindAccent)
            }
            .frame(width: size, height: size)
        }
    }

    private var displayPreviewText: String {
        if item.kind == .url, let humanized = URLHumanizer.humanize(item.plainTextPreview) {
            return String(humanized.prefix(320))
        }
        if item.plainTextPreview.count > 600 {
            return String(item.plainTextPreview.prefix(600))
        }
        return item.plainTextPreview
    }

    private var primaryLine: String {
        let snippet = displayPreviewText.count > 200 ? String(displayPreviewText.prefix(200)) : displayPreviewText
        let trimmed = snippet
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? item.kind.displayName : trimmed
    }

    private func morphedDragPayload() -> String {
        let flags = NSEvent.modifierFlags
        let morph: DragMorphModifier
        if flags.contains(.option) {
            morph = .optionSmartMorph
        } else if flags.contains(.shift) {
            morph = .shiftPlainText
        } else {
            morph = .none
        }
        return DragMorphEngine.morphedText(for: item, modifier: morph)
    }



    private var accessibilityTitle: String {
        if item.sensitivity == .sensitiveSecret {
            return "Ephemeral protected secret clip"
        }
        return "\(item.kind.displayName): \(primaryLine.prefix(120))"
    }
}
