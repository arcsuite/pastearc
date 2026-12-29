import AppKit
import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem
import PasteDispatch
import PlatformServices

@MainActor
@Observable
final class RevolverPaletteTracker {
    var hoveredChamberIndex: Int?
    var isDraggingDrum: Bool = false
    var didDragDrum: Bool = false
    var lastDragY: CGFloat?
    var dragAccumulator: CGFloat = 0
    var hasFiredDragBoundary: Bool = false
    @ObservationIgnored private var dragMouseUpMonitor: ScopedEventMonitor?

    func armOutsideMouseUpGuard(onMouseUp: @escaping @MainActor () -> Void) {
        disarmOutsideMouseUpGuard()
        dragMouseUpMonitor = ScopedEventMonitor.global(matching: .leftMouseUp) { [weak self] _ in
            guard let self else { return }
            self.disarmOutsideMouseUpGuard()
            if self.isDraggingDrum {
                onMouseUp()
            }
        }
    }

    func disarmOutsideMouseUpGuard() {
        dragMouseUpMonitor?.invalidate()
        dragMouseUpMonitor = nil
    }
}

/// Iconic 120Hz 3D Revolving Cylinder **Revolver** Quick-Paste Drum (Optimized Edition):
/// - Signature curved 3D mechanical cylinder with crisp, ZERO-blur center chamber & readable ±1 / ±2 neighbors
/// - Live 120Hz continuous `scrollFraction` rubber-band tilt + calm, zero-catapult scroll physics
/// - Mouse: single-click ANY visible chamber to paste immediately (`⇧Click` for plain text)
/// - Keyboard: `↑/↓/Tab` spin drum, `1–9` instant paste, `↵` paste, `⇧↵` plain, `⌘⌫` delete, `⌘Z` undo, `⌘F` full stage, `Esc` close.
struct InlineGhostPasteView: View {
    @Bindable var session: InlineGhostSessionState
    @Bindable var coordinator: AppCoordinator
    let onCommit: (Bool) -> Void
    var onConfirmDelete: () -> Void = {}
    var onCancelDelete: () -> Void = {}
    var onDeleteItem: (ClipItem) -> Void = { _ in }
    var onUndoDelete: () -> Void = {}
    var onTogglePin: (ClipItem) -> Void = { _ in }
    var onPinToAir: (ClipItem) -> Void = { _ in }

    @State private var tracker = RevolverPaletteTracker()

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isSolid: Bool {
        coordinator.surfaceAppearance == .solid || reduceTransparency
    }

    private var isHighContrast: Bool {
        contrast == .increased
    }

    private func accentTint(for item: ClipItem) -> Color {
        if item.sensitivity == .sensitiveSecret {
            return ColorTokens.sensitiveWarning
        }
        switch item.kind {
        case .code: return Color(nsColor: .systemIndigo)
        case .url: return Color(nsColor: .systemTeal)
        case .image: return Color(nsColor: .systemPurple)
        case .file: return Color(nsColor: .systemOrange)
        case .color:
            if let c = coordinator.analyzer.detectColor(in: item.plainTextPreview) {
                return Color(red: c.red, green: c.green, blue: c.blue, opacity: 1.0)
            }
            return ColorTokens.accent
        case .richText, .plainText:
            return ColorTokens.accent
        }
    }

    var body: some View {
        let activeTint = session.activeItem.map(accentTint(for:)) ?? ColorTokens.accent

        GeometryReader { geo in
            let horizontalShadowPad: CGFloat = 20
            let verticalShadowPad: CGFloat = 14
            let innerWidth = max(300, geo.size.width - horizontalShadowPad * 2)
            let drumHeight: CGFloat = session.items.count <= 1 ? 70 : (session.items.count == 2 ? 120 : 154)

            // Frameless 3D Revolving Cylinder Drum — independent floating cards, ZERO outer box container
            HStack(alignment: .center, spacing: 5) {
                revolverDrumStage(
                    drumWidth: innerWidth - (session.items.count > 1 ? 15 : 0),
                    drumHeight: drumHeight,
                    activeTint: activeTint
                )
                if session.items.count > 1 {
                    chamberIndexRail(activeTint: activeTint)
                        .frame(width: 10, height: 54)
                }
            }
            .frame(width: innerWidth, height: drumHeight)
            .overlay(alignment: .topLeading) {
                if session.isPinnedFilterActive {
                    HStack(spacing: 4) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text("Pinned Only · ⇧Tab")
                            .font(.system(size: 9.5 * coordinator.userFontScale, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(ColorTokens.accent.opacity(0.92))
                    .clipShape(Capsule())
                    .shadow(color: Color.black.opacity(0.22), radius: 4, y: 1)
                    .offset(x: 4, y: -10)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .accessibilityLabel("Pinned Only filter active")
                }
            }
            .padding(.horizontal, horizontalShadowPad)
            .padding(.vertical, verticalShadowPad)
            .frame(width: geo.size.width, height: geo.size.height, alignment: session.dockEdge == .top ? .top : .bottom)
            .opacity(session.isAppeared ? 1.0 : 0.0)
            .scaleEffect(
                session.isAppeared || reduceMotion ? 1.0 : 0.94,
                anchor: session.dockEdge == .top ? .top : .bottom
            )
            .offset(y: session.isAppeared || reduceMotion ? 0 : (session.dockEdge == .top ? -6 : 6))
        }
        .background(Color.clear)
        .animation(
            reduceMotion ? .easeOut(duration: 0.10) : .spring(response: 0.22, dampingFraction: 0.84),
            value: session.isAppeared
        )
        .animation(
            ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion),
            value: session.activeIndex
        )
        .animation(
            ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion),
            value: session.pendingDeleteClipID
        )
        .onChange(of: session.activeIndex) { _, _ in
            tracker.hoveredChamberIndex = nil
        }
        .onChange(of: session.isAppeared) { _, appeared in
            if !appeared {
                tracker.disarmOutsideMouseUpGuard()
                tracker.hoveredChamberIndex = nil
                tracker.isDraggingDrum = false
                tracker.didDragDrum = false
                tracker.lastDragY = nil
                tracker.dragAccumulator = 0
            }
        }
        .onDisappear {
            tracker.disarmOutsideMouseUpGuard()
            tracker.hoveredChamberIndex = nil
            tracker.isDraggingDrum = false
            tracker.didDragDrum = false
            tracker.lastDragY = nil
            tracker.dragAccumulator = 0
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Revolver 3D quick paste cylinder")
    }

    // MARK: - 3D Revolving Cylinder Drum Stage

    private func revolverDrumStage(drumWidth: CGFloat, drumHeight: CGFloat, activeTint: Color) -> some View {
        let count = session.items.count
        let visibleRangeStart = max(0, session.activeIndex - 2)
        let visibleRangeEnd = min(count - 1, session.activeIndex + 2)
        let visibleIndices: [Int] = (count > 0 && visibleRangeStart <= visibleRangeEnd)
            ? Array(visibleRangeStart...visibleRangeEnd)
            : []

        return ZStack {
            // Render visible chambers (-2 ... +2) floating independently along the 3D cylinder.
            // 120Hz `session.scrollFraction` is read ONLY inside `RevolverChamberTransformWrapper`
            // so scrolling/dragging never re-evaluates `chamberCard` text, icons, thumbnails, or menus.
            ForEach(visibleIndices, id: \.self) { idx in
                let item = session.items[idx]
                let isActive = (idx == session.activeIndex)
                let isHovered = (tracker.hoveredChamberIndex == idx)

                RevolverChamberTransformWrapper(
                    session: session,
                    tracker: tracker,
                    index: idx,
                    isActive: isActive,
                    isHovered: isHovered,
                    reduceMotion: reduceMotion
                ) {
                    chamberCard(item: item, index: idx, isActive: isActive, isHovered: isHovered && !tracker.isDraggingDrum)
                        .frame(width: max(260, drumWidth - 6), height: isActive ? 54 : 44)
                }
            }
        }
        .frame(width: drumWidth, height: drumHeight)
        .contentShape(Rectangle())
        .animation(reduceMotion ? .easeOut(duration: 0.08) : .easeOut(duration: 0.15), value: tracker.hoveredChamberIndex)
        .simultaneousGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .local)
                .onChanged { value in
                    let finishDrumDrag: @MainActor () -> Void = {
                        tracker.disarmOutsideMouseUpGuard()
                        tracker.isDraggingDrum = false
                        tracker.lastDragY = nil
                        tracker.dragAccumulator = 0
                        tracker.hasFiredDragBoundary = false
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            session.scrollFraction = 0
                        }
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(90))
                            tracker.didDragDrum = false
                        }
                    }
                    guard session.isAppeared, !session.isStamping, session.items.count > 1,
                          (NSEvent.pressedMouseButtons & 1) != 0 else {
                        if tracker.isDraggingDrum {
                            finishDrumDrag()
                        }
                        return
                    }
                    if !tracker.isDraggingDrum {
                        tracker.isDraggingDrum = true
                        tracker.didDragDrum = true
                        tracker.hoveredChamberIndex = nil
                        tracker.lastDragY = value.location.y
                        tracker.dragAccumulator = 0
                        tracker.hasFiredDragBoundary = false
                        tracker.armOutsideMouseUpGuard(onMouseUp: finishDrumDrag)
                    }
                    let previousY = tracker.lastDragY ?? value.location.y
                    let deltaY = value.location.y - previousY
                    tracker.lastDragY = value.location.y
                    // Pulling cards upward (deltaY < 0) advances to next chamber (+1); pulling downward goes to previous (-1).
                    let dragDir = -deltaY
                    let atTopWall = (session.activeIndex == 0 && dragDir < 0)
                    let atBottomWall = (session.activeIndex >= session.items.count - 1 && dragDir > 0)
                    if atTopWall || atBottomWall {
                        tracker.dragAccumulator = 0
                        if !tracker.hasFiredDragBoundary && abs(dragDir) >= 2.0 {
                            tracker.hasFiredDragBoundary = true
                            HapticDetentEngine.boundaryStop()
                            RevolverSoundEngine.shared.playBoundaryStop()
                        }
                        let rubber = min(max(-value.translation.height / 240.0, -0.14), 0.14)
                        session.scrollFraction = rubber
                        return
                    }
                    tracker.hasFiredDragBoundary = false
                    tracker.dragAccumulator += dragDir
                    let pixelsPerChamber: CGFloat = 44.0
                    if abs(tracker.dragAccumulator) >= pixelsPerChamber {
                        let steps = Int((tracker.dragAccumulator / pixelsPerChamber).rounded(.towardZero))
                        tracker.dragAccumulator -= CGFloat(steps) * pixelsPerChamber
                        if steps != 0 {
                            let moved = session.step(by: steps, isMomentum: false, allowBoundaryFeedback: !tracker.hasFiredDragBoundary)
                            if !moved {
                                tracker.hasFiredDragBoundary = true
                                tracker.dragAccumulator = 0
                            }
                        }
                    }
                    session.scrollFraction = min(max(tracker.dragAccumulator / pixelsPerChamber, -0.42), 0.42)
                }
                .onEnded { _ in
                    tracker.disarmOutsideMouseUpGuard()
                    tracker.isDraggingDrum = false
                    tracker.lastDragY = nil
                    tracker.dragAccumulator = 0
                    tracker.hasFiredDragBoundary = false
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        session.scrollFraction = 0
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(90))
                        tracker.didDragDrum = false
                    }
                }
        )
    }

    // MARK: - Compact 54pt Vertical Chamber Index Rail (Matches 1 Active Card Height)

    private func chamberIndexRail(activeTint: Color) -> some View {
        let count = max(session.items.count, 1)
        let railHeight: CGFloat = 54
        let innerPad: CGFloat = 5
        let trackHeight = railHeight - innerPad * 2
        let thumbHeight = max(10, min(18, trackHeight / CGFloat(max(count, 2)) * 1.4))
        let maxTravel = max(0, trackHeight - thumbHeight)
        let progress: CGFloat = count > 1
            ? CGFloat(min(max(session.activeIndex, 0), count - 1)) / CGFloat(count - 1)
            : 0
        let thumbOffsetY = progress * maxTravel

        return ZStack(alignment: .top) {
            Capsule(style: .continuous)
                .fill(colorScheme == .dark ? Color.primary.opacity(0.16) : Color.black.opacity(0.16))
                .frame(width: 3, height: trackHeight)
                .padding(.top, innerPad)

            Capsule(style: .continuous)
                .fill(activeTint)
                .frame(width: 4, height: thumbHeight)
                .padding(.top, innerPad + thumbOffsetY)
                .shadow(color: activeTint.opacity(0.35), radius: 2, y: 0)
        }
        .frame(width: 10, height: railHeight, alignment: .top)
        .revolverGlassSurface(
            in: Capsule(style: .continuous),
            isSolid: isSolid,
            colorScheme: colorScheme,
            tintOpacity: colorScheme == .dark ? 0.30 : 0.36,
            useLiveGlass: false
        )
        .overlay(Capsule(style: .continuous).strokeBorder(colorScheme == .dark ? ColorTokens.hairlineBorder : Color.black.opacity(0.14), lineWidth: colorScheme == .dark ? 0.5 : 0.75))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.14), radius: 4, y: 1)
        .contentShape(Rectangle().inset(by: -4))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard session.isAppeared, !session.isStamping, count > 1,
                          (NSEvent.pressedMouseButtons & 1) != 0 else { return }
                    let ratio = min(max((value.location.y - innerPad) / max(trackHeight, 1), 0), 1)
                    let targetIdx = Int(round(ratio * CGFloat(count - 1)))
                    session.jump(to: targetIdx)
                }
        )
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: session.activeIndex)
    }

    // MARK: - Chamber Card (Active Center & Sharp Curved Neighbors)

    @ViewBuilder
    private func chamberCard(item: ClipItem, index: Int, isActive: Bool, isHovered: Bool) -> some View {
        let tint = accentTint(for: item)
        let isPendingDelete = (session.pendingDeleteClipID == item.id)
        let isDissolving = (session.dissolvingClipID == item.id)
        let isReassembling = (session.reassemblingClipID == item.id)

        let cardBody = HStack(spacing: 10) {
            if coordinator.revolverShowItemIcons {
                leadingIcon(for: item, tint: tint, isActive: isActive)
            }

            VStack(alignment: .leading, spacing: 2) {
                if item.sensitivity == .sensitiveSecret {
                    HStack(spacing: 5) {
                        Text("Protected Secret")
                            .font(.system(size: (isActive ? 13 : 11.5) * coordinator.userFontScale, weight: .semibold))
                            .foregroundStyle(ColorTokens.sensitiveWarning)
                            .lineLimit(1)
                        Text("Vault")
                            .font(.system(size: 8.5 * coordinator.userFontScale, weight: .semibold))
                            .foregroundStyle(ColorTokens.sensitiveWarning)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(ColorTokens.sensitiveWarning.opacity(0.16))
                            .clipShape(Capsule())
                    }
                } else {
                    let rawPreview = item.title ?? (item.plainTextPreview.count > 180 ? String(item.plainTextPreview.prefix(180)) : item.plainTextPreview)
                    let previewStr = rawPreview.replacingOccurrences(of: "\n", with: " ")
                    let isRTL = item.kind != .code && item.kind != .url && BilingualFontEngine.prefersRightToLeft(previewStr)
                    Text(previewStr)
                        .font(item.kind == .code
                            ? .system(size: (isActive ? 12 : 11) * coordinator.userFontScale, weight: isActive ? .semibold : .medium, design: .monospaced)
                            : BilingualFontEngine.font(
                                for: previewStr,
                                size: (isActive ? 13 : 11.5) * coordinator.userFontScale,
                                weight: isActive ? .semibold : .medium
                            ))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .bilingualTextLayout(isRTL: isRTL)
                }

                HStack(spacing: 4) {
                    Text(item.sourceAppName ?? item.kind.displayName)
                        .lineLimit(1)
                    Text("·")
                    Text(RelativeTimeFormatter.string(for: item.createdAt))
                        .lineLimit(1)
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(tint)
                    }
                }
                .font(.system(size: (isActive ? 10 : 9.2) * coordinator.userFontScale))
                .foregroundStyle(ColorTokens.secondaryText)
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            if isActive {
                if isPendingDelete {
                    HStack(spacing: 4) {
                        Button("Cancel") {
                            onCancelDelete()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10 * coordinator.userFontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(Color.primary.opacity(0.08))
                        .clipShape(Capsule())

                        Button("Delete ↵") {
                            onConfirmDelete()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10 * coordinator.userFontScale, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(Color(nsColor: .systemRed))
                        .clipShape(Capsule())
                    }
                    .fixedSize()
                } else if session.isStamping {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Pasted")
                            .font(.system(size: 10.5 * coordinator.userFontScale, weight: .semibold))
                    }
                    .foregroundStyle(Color(nsColor: .systemGreen))
                    .fixedSize()
                } else {
                    HStack(spacing: 4) {
                        if coordinator.airClipConfig.isEnabled && isHovered {
                            Button {
                                onPinToAir(item)
                            } label: {
                                Image(systemName: "macwindow.on.rectangle")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(colorScheme == .dark ? ColorTokens.secondaryText : ColorTokens.primaryText.opacity(0.76))
                                    .frame(width: 24, height: 24)
                                    .background(colorScheme == .dark ? Color.primary.opacity(0.08) : Color.black.opacity(0.07))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .accessibilityLabel("Pin to Air")
                            .help("Pin to Air (⇧⌘P or ⌃Click)")
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                        }

                        if item.kind != .image {
                            Button {
                                onCommit(true)
                            } label: {
                                Text(item.kind == .file ? "Path" : "Plain")
                                    .font(.system(size: 10 * coordinator.userFontScale, weight: .medium))
                                    .foregroundStyle(colorScheme == .dark ? ColorTokens.secondaryText : ColorTokens.primaryText.opacity(0.76))
                                    .padding(.horizontal, 7)
                                    .frame(height: 24)
                                    .background(colorScheme == .dark ? Color.primary.opacity(0.08) : Color.black.opacity(0.07))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .help(item.kind == .file ? "Paste File Path (⇧↵)" : "Paste as Plain Text (⇧↵)")
                        }

                        Image(systemName: "return")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(tint)
                            .clipShape(Circle())
                            .accessibilityLabel("Click or press Return to Paste")
                            .help("Click or press Return to Paste")
                    }
                    .fixedSize()
                }
            } else if index < 9 {
                Text("\(index + 1)")
                    .font(.system(size: 9.5 * coordinator.userFontScale, weight: .medium, design: .monospaced))
                    .foregroundStyle(ColorTokens.secondaryText.opacity(colorScheme == .dark ? 0.75 : 0.88))
                    .frame(minWidth: 18, minHeight: 18)
                    .background(colorScheme == .dark ? Color.primary.opacity(0.08) : Color.black.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            chamberCardBackground(tint: tint, isActive: isActive, isHovered: isHovered)
        }
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onHover { hovering in
            guard !tracker.isDraggingDrum else { return }
            if hovering {
                tracker.hoveredChamberIndex = index
            } else if tracker.hoveredChamberIndex == index {
                tracker.hoveredChamberIndex = nil
            }
        }
        .onTapGesture {
            guard !session.isStamping, !tracker.isDraggingDrum, !tracker.didDragDrum else { return }
            let flags = NSEvent.modifierFlags
            let pinOnTap: Bool = {
                guard coordinator.airClipConfig.isEnabled else { return false }
                switch coordinator.airClipConfig.dragHoldKey {
                case .control:
                    return flags.contains(.control)
                case .controlShift:
                    return flags.contains(.control) && flags.contains(.shift)
                case .shift, .aKey, .disabled:
                    return false
                }
            }()
            if pinOnTap {
                onPinToAir(item)
                return
            }
            let asPlain = flags.contains(.shift)
            if session.activeIndex != index {
                session.jump(to: index, silent: true)
            }
            onCommit(asPlain)
        }
        .nativeContextMenu {
            var entries: [NativeMenuEntry] = [
                .item(title: "Paste", systemImage: "doc.on.clipboard") {
                    session.jump(to: index, silent: true)
                    onCommit(false)
                }
            ]
            if item.kind != .image {
                entries.append(.item(
                    title: item.kind == .file ? "Paste File Path" : "Paste as Plain Text",
                    systemImage: "text.alignleft"
                ) {
                    session.jump(to: index, silent: true)
                    onCommit(true)
                })
            }
            if coordinator.airClipConfig.isEnabled && item.sensitivity != .sensitiveSecret {
                entries.append(.item(title: "Pin to Air (Float on Screen)", systemImage: "macwindow.on.rectangle") {
                    onPinToAir(item)
                })
            }
            entries.append(.separator)
            if item.sensitivity != .sensitiveSecret {
                entries.append(.item(
                    title: item.isPinned ? "Unpin Clip" : "Pin Clip",
                    systemImage: item.isPinned ? "pin.slash" : "pin.fill"
                ) {
                    onTogglePin(item)
                })
            }
            entries.append(.item(title: "Remove", systemImage: "trash") {
                onDeleteItem(item)
            })
            if !session.deletedUndoStack.isEmpty {
                entries.append(.item(title: "Undo Remove (⌘Z)", systemImage: "arrow.uturn.backward", action: onUndoDelete))
            }
            return entries
        }
        .accessibilityElement(children: isActive ? .contain : .combine)
        .accessibilityLabel(rowAccessibilityLabel(for: item, index: index))
        .accessibilityAddTraits(isActive ? [.isSelected] : [])

        if isActive && (isDissolving || isReassembling) {
            ThanosDissolveContainer(
                isDissolving: isDissolving,
                isReassembling: isReassembling,
                startedAt: isReassembling ? session.reassembleStartedAt : session.dissolveStartedAt,
                tint: tint,
                cornerRadius: 13
            ) {
                cardBody
            }
        } else {
            cardBody
        }
    }


    // MARK: - Helpers

    @ViewBuilder
    private func chamberCardBackground(tint: Color, isActive: Bool, isHovered: Bool) -> some View {
        if isActive {
            let strokeTop = isHighContrast
                ? tint
                : tint.opacity(colorScheme == .dark ? (isHovered ? 0.90 : 0.72) : (isHovered ? 0.84 : 0.68))
            let strokeBottom = tint.opacity(colorScheme == .dark ? (isHovered ? 0.45 : 0.30) : (isHovered ? 0.44 : 0.32))
            let hoverFill = colorScheme == .dark
                ? Color.white.opacity(isHovered ? 0.035 : 0)
                : tint.opacity(isHovered ? 0.035 : 0)
            Color.clear
                .revolverGlassSurface(
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    isSolid: isSolid,
                    colorScheme: colorScheme,
                    tintOpacity: 0.42,
                    accentWash: tint,
                    useLiveGlass: false
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(hoverFill)
                        .allowsHitTesting(false)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [strokeTop, strokeBottom],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: isHighContrast ? 1.5 : (colorScheme == .dark ? 1.1 : 1.2)
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.16),
                    radius: colorScheme == .dark ? 7 : 8,
                    x: 0,
                    y: colorScheme == .dark ? 3 : 3.5
                )
        } else {
            let inactiveFill = isHovered
                ? (colorScheme == .dark ? Color.white.opacity(0.055) : tint.opacity(0.06))
                : Color.clear
            let inactiveStroke = isHovered
                ? tint.opacity(colorScheme == .dark ? 0.52 : 0.50)
                : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14))
            Color.clear
                .revolverGlassSurface(
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                    isSolid: isSolid,
                    colorScheme: colorScheme,
                    tintOpacity: colorScheme == .dark ? 0.28 : 0.34,
                    showLightSpecularRim: !isHovered,
                    useLiveGlass: false
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(inactiveFill)
                        .allowsHitTesting(false)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            inactiveStroke,
                            lineWidth: isHovered ? 0.95 : (colorScheme == .dark ? 0.75 : 0.85)
                        )
                )
        }
    }

    private func rowAccessibilityLabel(for item: ClipItem, index: Int) -> String {
        let app = item.sourceAppName ?? item.kind.displayName
        if item.sensitivity == .sensitiveSecret {
            return "Chamber \(index + 1) of \(session.items.count): Protected Secret from \(app)"
        }
        let preview = (item.title ?? item.plainTextPreview.replacingOccurrences(of: "\n", with: " ")).prefix(90)
        return "Chamber \(index + 1) of \(session.items.count): \(preview), from \(app)"
    }

    @ViewBuilder
    private func leadingIcon(for item: ClipItem, tint: Color, isActive: Bool) -> some View {
        let size: CGFloat = isActive ? 30 : 24
        let corner: CGFloat = isActive ? 7.5 : 6

        if item.kind == .file, let summary = FileVisualMetadataCache.shared.summary(for: item) {
            Image(nsImage: summary.primary.systemIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else if item.kind == .color, let color = coordinator.analyzer.detectColor(in: item.plainTextPreview) {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha))
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.8)
                )
        } else if let thumbnail = coordinator.thumbnail(for: item, maxPixelSize: 96) {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.7)
                )
        } else if let appIcon = AppIconCache.shared.icon(bundleID: item.sourceBundleID, appName: item.sourceAppName) {
            Image(nsImage: appIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(tint.opacity(0.15))
                Image(systemName: item.sensitivity == .sensitiveSecret ? "lock.shield.fill" : item.kind.symbolName)
                    .font(.system(size: isActive ? 13 : 11, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: size, height: size)
        }
    }
}


/// Isolates 120Hz `session.scrollFraction` reads to pure GPU 3D projection modifiers so scrolling
/// and mouse-dragging the Revolver never re-evaluate chamber card content, fonts, thumbnails, or menus.
private struct RevolverChamberTransformWrapper<Content: View>: View {
    let session: InlineGhostSessionState
    let tracker: RevolverPaletteTracker
    let index: Int
    let isActive: Bool
    let isHovered: Bool
    let reduceMotion: Bool
    let content: Content

    init(
        session: InlineGhostSessionState,
        tracker: RevolverPaletteTracker,
        index: Int,
        isActive: Bool,
        isHovered: Bool,
        reduceMotion: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.session = session
        self.tracker = tracker
        self.index = index
        self.isActive = isActive
        self.isHovered = isHovered
        self.reduceMotion = reduceMotion
        self.content = content()
    }

    var body: some View {
        let relOffset = CGFloat(index - session.activeIndex) - session.scrollFraction
        let absOffset = abs(relOffset)
        let yOffset: CGFloat = {
            if absOffset <= 1.0 {
                return relOffset * 46.0
            } else {
                let sign: CGFloat = relOffset >= 0 ? 1.0 : -1.0
                return sign * (46.0 + (absOffset - 1.0) * 30.0)
            }
        }()
        let scale: CGFloat = max(0.76, 1.0 - absOffset * 0.09)
        let pitchDeg: Double = reduceMotion ? 0 : Double(-relOffset * 22.0)
        let opacity: Double = {
            if isActive { return 1.0 }
            if absOffset <= 1.25 {
                let base = max(0.60, 0.84 - Double(absOffset - 0.25) * 0.20)
                return (isHovered && !tracker.isDraggingDrum) ? min(0.90, base + 0.08) : base
            }
            return max(0.0, 0.36 - Double(absOffset - 1.25) * 0.30)
        }()
        let zOrder: Double = 10.0 - Double(absOffset) * 3.0

        content
            .scaleEffect(scale)
            .rotation3DEffect(
                .degrees(abs(pitchDeg) > 0.05 ? pitchDeg : 0),
                axis: (x: 1, y: 0, z: 0),
                anchor: .center,
                perspective: abs(pitchDeg) > 0.05 ? 0.48 : 0
            )
            .offset(y: yOffset)
            .opacity(opacity)
            .zIndex(zOrder)
            .allowsHitTesting(absOffset < 1.45)
    }
}

private extension View {
    @ViewBuilder
    func revolverGlassSurface<S: InsettableShape>(
        in shape: S,
        isSolid: Bool,
        colorScheme: ColorScheme,
        tintOpacity: Double,
        accentWash: Color? = nil,
        showLightSpecularRim: Bool = true,
        useLiveGlass: Bool = true
    ) -> some View {
        if isSolid {
            self
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(shape)
        } else if colorScheme == .dark {
            if !useLiveGlass {
                // Lightweight GPU-composited Dark Mode frosted surface (zero .glassEffect shader
                // teardown/reallocation on 3D-transformed moving cards during 60-120Hz scrolling).
                self
                    .background {
                        ZStack {
                            LinearGradient(
                                colors: [
                                    Color(red: 0.17, green: 0.18, blue: 0.205).opacity(min(0.96, tintOpacity + 0.54)),
                                    Color(red: 0.11, green: 0.12, blue: 0.145).opacity(min(0.97, tintOpacity + 0.56))
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            if let accentWash {
                                LinearGradient(
                                    colors: [accentWash.opacity(0.14), Color.clear],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            }
                        }
                        .allowsHitTesting(false)
                    }
                    .clipShape(shape)
            } else if #available(macOS 26.0, *) {
                let scrim = Color(nsColor: .windowBackgroundColor).opacity(max(0.74, tintOpacity + 0.40))
                self
                    .background {
                        if let accentWash {
                            LinearGradient(
                                colors: [accentWash.opacity(0.12), Color.clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            .allowsHitTesting(false)
                        }
                    }
                    .clipShape(shape)
                    .glassEffect(.regular.tint(scrim), in: shape)
            } else {
                self
                    .background {
                        ZStack {
                            SurfaceMaterialView(material: .hudWindow)
                            Color(nsColor: .windowBackgroundColor).opacity(0.86)
                            if let accentWash {
                                LinearGradient(
                                    colors: [accentWash.opacity(0.14), Color.clear],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            }
                        }
                    }
                    .clipShape(shape)
            }
        } else {
            // Light Mode: avoid `.glassEffect` inside 3D-transformed non-activating NSPanels,
            // where macOS 26's offscreen CABackdropLayer fallback turns cards dark/grey.
            // Render a crisp, luminous frosted-white Light Mode glass surface instead.
            let topOpacity = min(0.97, tintOpacity + 0.56)
            let bottomOpacity = min(0.95, tintOpacity + 0.52)
            self
                .background {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: 0.992, green: 0.994, blue: 0.998).opacity(topOpacity),
                                Color(red: 0.955, green: 0.962, blue: 0.974).opacity(bottomOpacity)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        if let accentWash {
                            LinearGradient(
                                colors: [accentWash.opacity(0.085), Color.clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        }
                    }
                    .allowsHitTesting(false)
                }
                .overlay {
                    if showLightSpecularRim {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.92), Color.white.opacity(0.28)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.9
                            )
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(shape)
        }
    }
}
