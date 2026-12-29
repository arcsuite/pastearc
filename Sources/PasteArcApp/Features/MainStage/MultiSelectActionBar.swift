import AppKit
import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem
import PasteDispatch

/// Zero-layout-shift inline multi-select footer bar:
/// Left: Close (×), Delete (Trash), selection count | Right: Native AppKit Multi-Drag, Merge (text-only), Sequence, Paste/Copy N (or Restore in Trash).
struct MultiSelectActionBar: View {
    let selectedCount: Int
    var totalVisibleCount: Int = 0
    let fontScale: CGFloat
    var isInTrash: Bool = false
    var isAutoPasteReady: Bool = true
    var canMergeText: Bool = true
    var pasteSequenceEnabled: Bool = true
    var pinboards: [Pinboard] = []
    var dragItemsProvider: () -> [ClipItem] = { [] }
    var materializedDragURLsProvider: () -> [URL] = { [] }
    var onToggleSelectAll: () -> Void = {}
    var onPinSelected: () -> Void = {}
    var onAssignSelectedPinboard: (UUID?) -> Void = { _ in }
    var onCommitSelected: () -> Void = {}
    let onMerge: (ClipMergeStyle, Bool, Bool) -> Void
    let onEnqueueSelected: () -> Void
    var onRestoreSelected: () -> Void = {}
    let onDeleteSelected: () -> Void
    let onClearSelection: () -> Void

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var multiSelectMorphNamespace

    var body: some View {
        HStack(spacing: 8) {
            NativeGlassMorphContainer(spacing: 8) {
                HStack(spacing: 6) {
                    Button(action: onClearSelection) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13.5))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .frame(width: 24, height: 24)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .nativeGlassEffectID("msClear", in: multiSelectMorphNamespace, transition: .materialize)
                    .help("Clear Selection (Esc)")
                    .accessibilityLabel("Clear Selection")

                    if selectedCount > 0 {
                        Button(role: .destructive, action: onDeleteSelected) {
                            Image(systemName: isInTrash ? "trash.fill" : "trash")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color(nsColor: .systemRed))
                                .frame(width: 24, height: 24)
                                .background(Color(nsColor: .systemRed).opacity(0.10))
                                .clipShape(Circle())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .nativeGlassEffectID("msDelete", in: multiSelectMorphNamespace, transition: .matchedGeometry)
                        .help(isInTrash ? "Delete selected permanently" : "Move selected to Trash")
                        .accessibilityLabel(isInTrash ? "Delete selected clips permanently" : "Delete selected clips")
                    }
                }
            }

            Rectangle()
                .fill(ColorTokens.hairlineBorder)
                .frame(width: 0.75, height: 12)

            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11 * fontScale, weight: .semibold))
                Text(selectedCount == 0 ? "Select clips" : "\(selectedCount) selected")
                    .font(.system(size: 11 * fontScale, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .foregroundStyle(ColorTokens.accent)
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: selectedCount)

            if totalVisibleCount > 0 {
                let allSelected = selectedCount >= totalVisibleCount && totalVisibleCount > 0
                Button(action: onToggleSelectAll) {
                    Text(allSelected ? "None" : "All")
                        .font(.system(size: 10.5 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .accessibilityLabel(allSelected ? "Deselect all visible clips" : "Select all visible clips")
                .help(allSelected ? "Deselect All" : "Select All Visible (⌘A)")
            }

            Spacer(minLength: 8)

            NativeGlassMorphContainer(spacing: 8) {
                HStack(spacing: 6) {
                    if isInTrash {
                        Button(action: onRestoreSelected) {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("Restore Selected")
                                    .font(.system(size: 11 * fontScale, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 24)
                            .background(ColorTokens.accent)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .disabled(selectedCount == 0)
                        .opacity(selectedCount == 0 ? 0.45 : 1.0)
                        .nativeGlassEffectID("msRestore", in: multiSelectMorphNamespace, transition: .matchedGeometry)
                        .accessibilityLabel("Restore selected clips from Trash")
                        .help("Restore selected clips from Trash")
                    } else {
                        if selectedCount > 0 {
                            Button(action: onPinSelected) {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(ColorTokens.primaryText)
                                    .frame(width: 24, height: 24)
                                    .background(Color.primary.opacity(0.07))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .accessibilityLabel("Pin selected clips")
                            .help("Pin Selected Clips")

                            if !pinboards.isEmpty {
                                Menu {
                                    Button {
                                        onAssignSelectedPinboard(nil)
                                    } label: {
                                        Label("Remove from Pinboard", systemImage: "bookmark.slash")
                                    }
                                    Divider()
                                    ForEach(pinboards) { board in
                                        Button {
                                            onAssignSelectedPinboard(board.id)
                                        } label: {
                                            Label(board.name, systemImage: board.symbolName)
                                        }
                                    }
                                } label: {
                                    Image(systemName: "bookmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(ColorTokens.primaryText)
                                        .frame(width: 24, height: 24)
                                        .background(Color.primary.opacity(0.07))
                                        .clipShape(Circle())
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .labelStyle(.titleAndIcon)
                                .fixedSize()
                                .accessibilityLabel("Assign selected clips to Pinboard")
                                .help("Assign Selected to Pinboard")
                            }
                        }

                        if selectedCount >= 2 {
                            MultiItemAppKitDragHandle(
                                selectedCount: selectedCount,
                                fontScale: fontScale,
                                dragItemsProvider: dragItemsProvider,
                                materializedDragURLsProvider: materializedDragURLsProvider
                            )
                            .frame(width: 78, height: 24)
                            .nativeGlassEffectID("msDrag", in: multiSelectMorphNamespace, transition: .matchedGeometry)
                            .help("Drag all \(selectedCount) selected clips together into Finder, Mail, Telegram, Slack, or Notes")
                        }

                        if selectedCount >= 2 && canMergeText {
                            let hc = colorSchemeContrast == .increased
                            Menu {
                                ForEach(ClipMergeStyle.allCases) { style in
                                    Button {
                                        onMerge(style, false, false)
                                    } label: {
                                        Label(style.displayName, systemImage: style.symbolName)
                                    }
                                }
                                Divider()
                                Menu {
                                    ForEach(ClipMergeStyle.allCases) { style in
                                        Button {
                                            onMerge(style, true, false)
                                        } label: {
                                            Label(style.displayName, systemImage: style.symbolName)
                                        }
                                    }
                                } label: {
                                    Label("Reverse Order", systemImage: "arrow.up.arrow.down")
                                }
                                Divider()
                                Button {
                                    onMerge(.doubleNewline, false, true)
                                } label: {
                                    Label("Save Merged as New Clip", systemImage: "plus.rectangle.on.rectangle")
                                }
                            } label: {
                                Label("Merge", systemImage: "arrow.triangle.merge")
                                    .font(.system(size: 11 * fontScale, weight: .medium))
                                    .foregroundStyle(ColorTokens.primaryText)
                                    .padding(.horizontal, 9)
                                    .frame(height: 24)
                                    .background(Color.primary.opacity(hc ? 0.14 : 0.08))
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(Color.primary.opacity(hc ? 0.45 : 0.0), lineWidth: hc ? 1.0 : 0)
                                    )
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .labelStyle(.titleAndIcon)
                            .fixedSize()
                            .nativeGlassEffectID("msMerge", in: multiSelectMorphNamespace, transition: .matchedGeometry)
                            .accessibilityLabel("Merge selected text and OCR clips into one")
                            .help("Merge selected text and OCR clips into one")
                        }

                        if pasteSequenceEnabled {
                            Button(action: onEnqueueSelected) {
                                let hc = colorSchemeContrast == .increased
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.right.to.line.compact")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text("Sequence")
                                        .font(.system(size: 11 * fontScale, weight: .medium))
                                }
                                .foregroundStyle(ColorTokens.primaryText)
                                .padding(.horizontal, 9)
                                .frame(height: 24)
                                .background(Color.primary.opacity(hc ? 0.14 : 0.08))
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color.primary.opacity(hc ? 0.45 : 0.0), lineWidth: hc ? 1.0 : 0)
                                )
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .disabled(selectedCount == 0)
                            .opacity(selectedCount == 0 ? 0.45 : 1.0)
                            .nativeGlassEffectID("msSequence", in: multiSelectMorphNamespace, transition: .matchedGeometry)
                            .accessibilityLabel("Load selected clips in click order into Paste Sequence")
                            .help("Load selected clips in click order into Paste Sequence")
                        }

                        Button(action: onCommitSelected) {
                            HStack(spacing: 4) {
                                Image(systemName: isAutoPasteReady ? "doc.on.clipboard" : "doc.on.doc")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(selectedCount > 0 ? "\(isAutoPasteReady ? "Paste" : "Copy") \(selectedCount)" : (isAutoPasteReady ? "Paste" : "Copy"))
                                    .font(.system(size: 11 * fontScale, weight: .semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .frame(height: 24)
                            .background(
                                LinearGradient(
                                    colors: [ColorTokens.accent, ColorTokens.accent.opacity(0.88)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(0.26), lineWidth: 0.8)
                            )
                            .shadow(color: ColorTokens.accent.opacity(0.24), radius: 5, y: 1.5)
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .disabled(selectedCount == 0)
                        .opacity(selectedCount == 0 ? 0.45 : 1.0)
                        .nativeGlassEffectID("msCommit", in: multiSelectMorphNamespace, transition: .matchedGeometry)
                        .help(isAutoPasteReady ? "Paste all selected clips (Return)" : "Copy all selected clips (⌘C)")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(ColorTokens.accent.opacity(0.07))
    }
}

/// Native AppKit `NSDraggingSource` capsule handle so dragging N selected files, images, or mixed clips
/// emits `[NSDraggingItem]` directly to Finder, Mail, Telegram, Slack, Notes, and other macOS apps
/// (bypassing SwiftUI `.onDrag`'s single-`NSItemProvider` limitation without blocking card buttons).
private struct MultiItemAppKitDragHandle: NSViewRepresentable {
    let selectedCount: Int
    let fontScale: CGFloat
    let dragItemsProvider: () -> [ClipItem]
    let materializedDragURLsProvider: () -> [URL]

    func makeNSView(context: Context) -> MultiItemDragPillNSView {
        let view = MultiItemDragPillNSView()
        view.update(
            count: selectedCount,
            fontScale: fontScale,
            dragItemsProvider: dragItemsProvider,
            materializedDragURLsProvider: materializedDragURLsProvider
        )
        return view
    }

    func updateNSView(_ nsView: MultiItemDragPillNSView, context: Context) {
        nsView.update(
            count: selectedCount,
            fontScale: fontScale,
            dragItemsProvider: dragItemsProvider,
            materializedDragURLsProvider: materializedDragURLsProvider
        )
    }
}

private final class MultiItemDragPillNSView: NSView, NSDraggingSource {
    private var count: Int = 0
    private var fontScale: CGFloat = 1.0
    private var dragItemsProvider: () -> [ClipItem] = { [] }
    private var materializedDragURLsProvider: () -> [URL] = { [] }
    private var mouseDownLocation: NSPoint?
    private var isHovered: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    func update(
        count: Int,
        fontScale: CGFloat,
        dragItemsProvider: @escaping () -> [ClipItem],
        materializedDragURLsProvider: @escaping () -> [URL]
    ) {
        self.count = count
        self.fontScale = fontScale
        self.dragItemsProvider = dragItemsProvider
        self.materializedDragURLsProvider = materializedDragURLsProvider
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.openHand.set()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        let fillAlpha: CGFloat = isHovered ? 0.16 : 0.09
        NSColor.labelColor.withAlphaComponent(fillAlpha).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(isHovered ? 0.22 : 0.12).setStroke()
        path.lineWidth = 0.75
        path.stroke()

        let title = "Drag \(count)"
        let font = NSFont.systemFont(ofSize: 11 * fontScale, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor
        ]
        let textSize = (title as NSString).size(withAttributes: attrs)
        let iconSize: CGFloat = 11
        let spacing: CGFloat = 4
        let totalW = iconSize + spacing + textSize.width
        let startX = max(6, (bounds.width - totalW) / 2)

        if let sym = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "Drag multiple clips") {
            let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            let configured = sym.withSymbolConfiguration(config) ?? sym
            configured.isTemplate = true
            let iconRect = NSRect(x: startX, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
            configured.draw(in: iconRect)
        }

        let textRect = NSRect(
            x: startX + iconSize + spacing,
            y: (bounds.height - textSize.height) / 2 - 0.5,
            width: textSize.width,
            height: textSize.height
        )
        (title as NSString).draw(in: textRect, withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
        NSCursor.openHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance >= 3 else { return }
        mouseDownLocation = nil

        let items = dragItemsProvider()
        guard !items.isEmpty else { return }

        let draggingItems = buildDraggingItems(for: items, at: current)
        guard !draggingItems.isEmpty else { return }

        HapticDetentEngine.dragLift()
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    private func buildDraggingItems(for items: [ClipItem], at origin: NSPoint) -> [NSDraggingItem] {
        var result: [NSDraggingItem] = []
        let allMediaOrFiles = items.allSatisfy { $0.kind == .file || $0.kind == .image }
        let allText = items.allSatisfy { $0.kind != .file && $0.kind != .image }

        if allMediaOrFiles {
            let urls = materializedDragURLsProvider()
            for (idx, url) in urls.enumerated() {
                let dragItem = NSDraggingItem(pasteboardWriter: url as NSURL)
                let icon = NSWorkspace.shared.icon(forFile: url.path)
                icon.size = NSSize(width: 44, height: 44)
                let offset = CGFloat(min(idx, 5) * 4)
                let frame = NSRect(x: origin.x - 22 + offset, y: origin.y - 22 + offset, width: 44, height: 44)
                dragItem.setDraggingFrame(frame, contents: icon)
                result.append(dragItem)
            }
            return result
        }

        if allText {
            let merged = items.map(\.plainTextPreview).joined(separator: "\n")
            let dragItem = NSDraggingItem(pasteboardWriter: merged as NSString)
            let badge = makeTextBadgeImage(label: "\(items.count) text clips")
            let frame = NSRect(x: origin.x - badge.size.width / 2, y: origin.y - badge.size.height / 2, width: badge.size.width, height: badge.size.height)
            dragItem.setDraggingFrame(frame, contents: badge)
            return [dragItem]
        }

        // Mixed batch: emit every real/materialized file URL plus each text clip as its own NSDraggingItem
        let urls = materializedDragURLsProvider()
        for (idx, url) in urls.enumerated() {
            let dragItem = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 44, height: 44)
            let offset = CGFloat(min(idx, 5) * 4)
            let frame = NSRect(x: origin.x - 22 + offset, y: origin.y - 22 + offset, width: 44, height: 44)
            dragItem.setDraggingFrame(frame, contents: icon)
            result.append(dragItem)
        }
        let textClips = items.filter { $0.kind != .file && $0.kind != .image }
        for (idx, clip) in textClips.enumerated() {
            let dragItem = NSDraggingItem(pasteboardWriter: clip.plainTextPreview as NSString)
            let badge = makeTextBadgeImage(label: clip.title ?? String(clip.plainTextPreview.prefix(24)))
            let offset = CGFloat(min(urls.count + idx, 6) * 4)
            let frame = NSRect(x: origin.x - badge.size.width / 2 + offset, y: origin.y - badge.size.height / 2 + offset, width: badge.size.width, height: badge.size.height)
            dragItem.setDraggingFrame(frame, contents: badge)
            result.append(dragItem)
        }
        return result
    }

    private func makeTextBadgeImage(label: String) -> NSImage {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = trimmed.isEmpty ? "Clip" : trimmed
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let textSize = (display as NSString).size(withAttributes: attrs)
        let size = NSSize(width: min(210, max(76, textSize.width + 24)), height: 28)
        let image = NSImage(size: size)
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 13, yRadius: 13)
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 1.2
        path.stroke()
        let drawRect = NSRect(x: 12, y: (size.height - textSize.height) / 2, width: size.width - 24, height: textSize.height)
        (display as NSString).draw(in: drawRect, withAttributes: attrs)
        image.unlockFocus()
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : [.copy, .generic]
    }
}
