import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreModels
import ContentIntelligence
import DesignSystem
import PasteDispatch

@MainActor
@Observable
private final class StepRowHoverBox {
    var isHovered: Bool = false
}

/// Hover-aware step row for `PasteSequenceDrawerView` with drag-grip hint, quick Edit/Remove controls,
/// and active `NEXT` accent indicator. Hover state is strictly isolated per-row so hovering never
/// re-evaluates sibling rows or the drawer chrome.
struct SequenceStepRowView: View {
    let step: SequenceStep
    let index: Int
    let isNext: Bool
    let isPaused: Bool
    let fontScale: CGFloat
    let coordinator: AppCoordinator
    let sequence: PasteSequenceController
    let onSelectClip: (UUID) -> Void
    let onEditStep: () -> Void
    let onMakeNext: () -> Void
    let onRemove: () -> Void

    private let hoverBox = StepRowHoverBox()
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.pasteArcIsSolidSurface) private var isSolidSurface

    var body: some View {
        let isHovered = hoverBox.isHovered
        let preview = step.displayPreview
        let isAction = (step.actionStep != nil)
        let isRTL = step.clipItem?.kind != .code && BilingualFontEngine.prefersRightToLeft(preview)
        let activeTint = isPaused ? ColorTokens.sensitiveWarning : ColorTokens.accent

        HStack(alignment: .center, spacing: 7) {
            ZStack {
                if isHovered {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                } else {
                    Text("\(index + 1)")
                        .font(.system(size: 9.5 * fontScale, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isNext ? .white : ColorTokens.secondaryText)
                }
            }
            .frame(width: 19, height: 19)
            .background(isHovered ? Color.primary.opacity(0.08) : (isNext ? activeTint : Color.primary.opacity(0.10)))
            .clipShape(Circle())

            if let action = step.actionStep {
                Image(systemName: action.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(activeTint)
            } else if let clip = step.clipItem {
                stepMiniIcon(for: clip)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(preview)
                    .font(BilingualFontEngine.font(for: preview, size: 11.5 * fontScale, weight: isNext ? .semibold : .medium))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(2)
                    .bilingualTextLayout(isRTL: isRTL)

                if step.transform != nil || step.forcePlainText || isNext {
                    HStack(spacing: 5) {
                        if isNext {
                            Text(isPaused ? "PAUSED" : "NEXT")
                                .font(.system(size: 8 * fontScale, weight: .bold, design: .rounded))
                                .foregroundStyle(activeTint)
                        }
                        if let t = step.transform {
                            Text(t.displayName)
                                .font(.system(size: 8.5 * fontScale, weight: .medium))
                                .foregroundStyle(ColorTokens.secondaryText)
                        } else if step.forcePlainText {
                            Text("Plain Text")
                                .font(.system(size: 8.5 * fontScale, weight: .medium))
                                .foregroundStyle(ColorTokens.secondaryText)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            if isHovered {
                HStack(spacing: 2) {
                    Button(action: onEditStep) {
                        Image(systemName: "pencil")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .frame(width: 20, height: 20)
                            .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 20)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Edit Step \(index + 1)")
                    .help("Edit step")

                    Button(action: onRemove) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .frame(width: 20, height: 20)
                            .gentlemanHoverIcon(tint: Color(nsColor: .systemRed), diameter: 20)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Remove Step \(index + 1)")
                    .help("Remove step")
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
                .background {
                    if isSolidSurface || reduceTransparency {
                        Color(nsColor: .controlBackgroundColor)
                    } else {
                        Rectangle().fill(.ultraThinMaterial)
                    }
                }
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.6))
                .shadow(color: Color.black.opacity(0.10), radius: 4, y: 1)
                .padding(.trailing, 7)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    isNext
                        ? activeTint.opacity(isHovered ? 0.17 : 0.13)
                        : (isHovered
                            ? Color.primary.opacity(0.08)
                            : (isAction ? ColorTokens.accent.opacity(0.06) : ColorTokens.cardBackground))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isNext
                        ? activeTint.opacity(colorSchemeContrast == .increased ? 0.88 : 0.55)
                        : (isHovered
                            ? ColorTokens.accent.opacity(colorSchemeContrast == .increased ? 0.65 : 0.28)
                            : (colorSchemeContrast == .increased ? Color.primary.opacity(0.32) : ColorTokens.hairlineBorder)),
                    lineWidth: isNext ? (colorSchemeContrast == .increased ? 1.5 : 1.05) : (colorSchemeContrast == .increased ? 1.15 : 0.7)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in
            withAnimation(ProMotionPhysics.gentlemanHover(reduceMotion: reduceMotion)) {
                hoverBox.isHovered = hovering
            }
        }
        .onTapGesture {
            let clicks = NSApp.currentEvent?.clickCount ?? 1
            if clicks >= 2 {
                onEditStep()
            } else if let clipID = step.clipItem?.id {
                onSelectClip(clipID)
            }
        }
        .nativeContextMenu {
            var entries: [NativeMenuEntry] = [
                .item(title: "Edit Step / Label…", systemImage: "pencil", action: onEditStep)
            ]
            if step.clipItem != nil {
                entries.append(.item(
                    title: "Force Plain Text",
                    systemImage: "text.alignleft",
                    isChecked: step.forcePlainText
                ) {
                    sequence.updateStep(id: step.id, forcePlainText: !step.forcePlainText)
                })

                var transformChildren: [NativeMenuEntry] = [
                    .item(title: "None", systemImage: nil, isChecked: step.transform == nil) {
                        sequence.updateStep(id: step.id, transform: .some(nil))
                    },
                    .separator
                ]
                for t in [TextTransformation.trimWhitespace, .uppercase, .lowercase, .titleCase, .stripURLTrackers, .prettyPrintJSON] {
                    let icon: String = switch t {
                    case .trimWhitespace: "scissors"
                    case .uppercase: "textformat.size.larger"
                    case .lowercase: "textformat.size.smaller"
                    case .titleCase: "textformat"
                    case .stripURLTrackers: "link.badge.plus"
                    case .prettyPrintJSON: "curlybraces"
                    default: "wand.and.stars"
                    }
                    transformChildren.append(.item(
                        title: t.displayName,
                        systemImage: icon,
                        isChecked: step.transform == t
                    ) {
                        sequence.updateStep(id: step.id, transform: .some(t))
                    })
                }
                entries.append(.submenu(title: "Per-Step Transform", systemImage: "wand.and.stars", children: transformChildren))
            }
            entries.append(.separator)
            entries.append(.item(title: "Make Next Step", systemImage: "play.circle", action: onMakeNext))
            entries.append(.item(title: "Remove from Sequence", systemImage: "trash", action: onRemove))
            return entries
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Sequence step \(index + 1): \(preview)")
        .accessibilityValue(isNext ? (isPaused ? "Paused next step" : "Next to paste") : "Queued")
        .accessibilityHint("Click to inspect, double-click to edit, or open context menu for step options.")
        .accessibilityActions {
            Button("Edit Step", action: onEditStep)
            Button("Make Next Step", action: onMakeNext)
            Button("Remove Step", action: onRemove)
        }
        .help("Click to inspect · Double-click to edit · Drag to reorder")
    }

    @ViewBuilder
    private func stepMiniIcon(for item: ClipItem) -> some View {
        if item.kind == .color, let c = coordinator.analyzer.detectColor(in: item.plainTextPreview) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color(red: c.red, green: c.green, blue: c.blue))
                .frame(width: 15, height: 15)
        } else if item.kind == .image, let thumb = coordinator.thumbnail(for: item, maxPixelSize: 48) {
            Image(nsImage: thumb)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else if let icon = AppIconCache.shared.icon(bundleID: item.sourceBundleID, appName: item.sourceAppName) {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 16, height: 16)
        }
    }
}

/// Supports BOTH reordering existing steps inside the vertical rail, dropping a clip dragged from the main clipboard,
/// AND dropping external text/URLs/files directly before any specific step!
struct SequenceStepDropDelegate: DropDelegate {
    let targetID: UUID
    let ui: SequenceDrawerUIState
    let coordinator: AppCoordinator
    let sequence: PasteSequenceController
    let onSyncHUD: () -> Void
    let onExternalDrop: ([NSItemProvider], UUID) -> Bool

    func dropEntered(info: DropInfo) {
        if let draggedID = ui.draggedStepID, draggedID != targetID {
            HapticDetentEngine.scrubTick()
            withAnimation(ProMotionPhysics.morphFluid(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
                sequence.reorder(draggedID: draggedID, before: targetID)
            }
        } else if ui.draggedStepID == nil {
            ui.isDropTargeted = true
            ui.dropTargetStepID = targetID
            HapticDetentEngine.scrubTick()
        }
    }

    func dropExited(info: DropInfo) {
        if ui.dropTargetStepID == targetID {
            ui.dropTargetStepID = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        ui.isDropTargeted = false
        ui.dropTargetStepID = nil
        if ui.draggedStepID != nil {
            ui.draggedStepID = nil
            return true
        }
        let draggedClips = coordinator.consumeInternalDropItems()
        if !draggedClips.isEmpty {
            let added = withAnimation(ProMotionPhysics.morphFluid(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
                coordinator.enqueueClipsIntoSequence(draggedClips, insertBefore: targetID)
            }
            if added > 0 {
                ui.dropShimmerTrigger += 1
                onSyncHUD()
            }
            return true
        }
        let providers = info.itemProviders(for: AppCoordinator.internalDropTypes)
        return onExternalDrop(providers, targetID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: ui.draggedStepID != nil ? .move : .copy)
    }
}
