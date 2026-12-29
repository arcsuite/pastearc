import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// SRP Chrome Module for `ShakeWheelStudioView`:
/// - Symmetrical 3-zone top floating header capsules (`Edit | Live Test`, Content-Type Tabs, `Sensitivity · Reset · Done`)
/// - Bottom floating horizontal Action Dock
/// - 120Hz floating drag ghost chip & high-legibility glass capsule surfaces.
extension ShakeWheelStudioView {

    // MARK: - Symmetrical 3-Zone Top Header Capsules

    var modeSwitchCapsule: some View {
        let scale = min(max(coordinator.userFontScale, 0.90), 1.15)
        return HStack(spacing: 3) {
            ForEach([false, true], id: \.self) { testMode in
                let isSelected = ui.isTestMode == testMode
                Button {
                    guard ui.isTestMode != testMode else { return }
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        ui.isTestMode = testMode
                        resetTestSimulation()
                        ui.selectedParentIndex = nil
                        ui.hover.editHoveredIndex = nil
                        ui.hover.editHoveredSubIndex = nil
                    }
                    HapticDetentEngine.scrubTick()
                    RevolverSoundEngine.shared.playDetentTick(stepIndex: testMode ? 1 : 0)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: testMode ? "play.fill" : "slider.horizontal.3")
                            .font(.system(size: 10 * scale, weight: .bold))
                        Text(testMode ? "Live Test" : "Edit")
                            .font(.system(size: 11.5 * scale, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? .white : ColorTokens.primaryText)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(ColorTokens.accent)
                                .matchedGeometryEffect(id: "StudioModePill", in: modeNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .studioGlassSurface(in: Capsule(), colorScheme: colorScheme, reduceTransparency: reduceTransparency, contrast: colorSchemeContrast)
        .overlay(studioCapsuleBorder)
        .accessibilityLabel("Switch between spatial editing and 1:1 Live Shake Wheel test")
        .help("Switch between spatial editing and 1:1 Live Shake Wheel test")
    }

    var contentTypeTabsCapsule: some View {
        let scale = min(max(coordinator.userFontScale, 0.90), 1.15)
        return HStack(spacing: 2.5) {
            ForEach(ShakeWheelStudioGeometry.editableCategories, id: \.self) { category in
                let isSelected = ui.selectedCategory == category
                Button {
                    switchKind(to: category)
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: category.symbolName)
                            .font(.system(size: 10.5 * scale, weight: .semibold))
                        Text(category.compactLabel)
                            .font(.system(size: 11 * scale, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? .white : ColorTokens.primaryText)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(ColorTokens.accent)
                                .matchedGeometryEffect(id: "StudioKindTab", in: tabNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(category.displayName)
            }
        }
        .padding(4)
        .studioGlassSurface(in: Capsule(), colorScheme: colorScheme, reduceTransparency: reduceTransparency, contrast: colorSchemeContrast)
        .overlay(studioCapsuleBorder)
    }

    func utilityControlsCapsule(wheelCenter: CGPoint) -> some View {
        let scale = min(max(coordinator.userFontScale, 0.90), 1.15)
        return HStack(spacing: 7) {
            Button(action: onClose) {
                Text("Done")
                    .font(.system(size: 11.5 * scale, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .frame(height: 28)
                    .background(ColorTokens.accent, in: Capsule())
            }
            .buttonStyle(TactilePressButtonStyle())
            .accessibilityLabel("Close Studio (Esc)")
            .help("Close Studio (Esc)")

            Menu {
                Button {
                    triggerThanosPoof(at: wheelCenter, tint: ColorTokens.accent)
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        coordinator.radialWheelConfig.resetCategory(ui.selectedCategory)
                        ui.selectedParentIndex = nil
                        resetTestSimulation()
                    }
                    HapticDetentEngine.deleteSnap()
                    RevolverSoundEngine.shared.playUndoShimmer()
                } label: {
                    Label("Reset \(ui.selectedCategory.displayName) Wheel", systemImage: "arrow.counterclockwise")
                }
                Button(role: .destructive) {
                    triggerThanosPoof(at: wheelCenter, tint: Color(nsColor: .systemRed))
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        coordinator.radialWheelConfig.resetAll()
                        ui.selectedParentIndex = nil
                        resetTestSimulation()
                    }
                    HapticDetentEngine.deleteSnap()
                    RevolverSoundEngine.shared.playSnapDissolve()
                } label: {
                    Label("Reset All Wheels", systemImage: "trash")
                }
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 11 * scale, weight: .semibold))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .labelStyle(.titleAndIcon)
            .fixedSize()
            .accessibilityLabel("Reset Wheel")
            .help("Reset Wheel")

            Menu {
                ForEach(RadialShakeSensitivity.allCases) { level in
                    Button {
                        coordinator.radialWheelConfig.sensitivity = level
                        HapticDetentEngine.scrubTick()
                    } label: {
                        HStack {
                            Text(level.displayName)
                            if coordinator.radialWheelConfig.sensitivity == level {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Toggle("Enable Shake Wheel", isOn: $coordinator.radialWheelConfig.isEnabled)
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 10.5 * scale, weight: .semibold))
                    Text(coordinator.radialWheelConfig.sensitivity.rawValue.capitalized)
                        .font(.system(size: 11 * scale, weight: .medium))
                }
                .foregroundStyle(ColorTokens.primaryText)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Color.primary.opacity(0.08))
                .clipShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .labelStyle(.titleAndIcon)
            .fixedSize()
            .accessibilityLabel("Shake sensitivity & enable toggle")
            .help("Shake sensitivity & enable toggle")
        }
        .padding(4)
        .studioGlassSurface(in: Capsule(), colorScheme: colorScheme, reduceTransparency: reduceTransparency, contrast: colorSchemeContrast)
        .overlay(studioCapsuleBorder)
    }

    // MARK: - Bottom Floating Horizontal Action Dock

    func bottomActionDock(wheelCenter: CGPoint, wheelScale: CGFloat) -> some View {
        let scale = min(max(coordinator.userFontScale, 0.90), 1.16)
        return VStack(spacing: 7) {
            Text(
                lockedParentAction != nil
                    ? "Editing \"\(lockedParentAction!.shortLabel)\" sub-menu · Drag actions onto outer arc or drag outward to remove"
                    : "Drag actions onto the wheel to add · Drag slices around to reorder or outward to remove · Click any slice for sub-menu"
            )
            .font(.system(size: 10.5 * scale, weight: .medium))
            .foregroundStyle(ColorTokens.primaryText.opacity(0.84))
            .padding(.horizontal, 13)
            .padding(.vertical, 4.5)
            .studioGlassSurface(in: Capsule(), colorScheme: colorScheme, reduceTransparency: reduceTransparency, contrast: colorSchemeContrast)
            .overlay(studioCapsuleBorder)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(catalogActions) { action in
                        dockActionChip(action: action, scale: scale, wheelCenter: wheelCenter, wheelScale: wheelScale)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .id(ui.selectedCategory)
            .transition(.opacity)
            .frame(maxWidth: 960)
            .studioGlassSurface(
                in: RoundedRectangle(cornerRadius: 20, style: .continuous),
                colorScheme: colorScheme,
                reduceTransparency: reduceTransparency,
                contrast: colorSchemeContrast
            )
            .overlay(
                ZStack {
                    RoundedRectangle(cornerRadius: 19, style: .continuous)
                        .inset(by: 1.0)
                        .strokeBorder(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.32), Color.white.opacity(0.10)]
                                    : [Color.white.opacity(0.95), Color.white.opacity(0.42)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(
                            colorSchemeContrast == .increased
                                ? Color.primary.opacity(0.55)
                                : (colorScheme == .dark ? Color.black.opacity(0.68) : Color.black.opacity(0.24)),
                            lineWidth: colorSchemeContrast == .increased ? 1.5 : 1.15
                        )
                }
                .allowsHitTesting(false)
            )
        }
    }

    private func dockActionChip(
        action: RadialMorphAction,
        scale: CGFloat,
        wheelCenter: CGPoint,
        wheelScale: CGFloat
    ) -> some View {
        let onLevel1 = activeSlices.contains(action)
        let isPickedUp: Bool = {
            if case .dock(let dragged) = ui.drag.source, dragged == action { return true }
            return false
        }()
        let tint = RadialTintResolver.color(for: action.tint)
        let fillColor: Color = onLevel1
            ? Color(nsColor: .systemGreen).opacity(colorScheme == .dark ? 0.18 : 0.12)
            : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.76))
        let strokeColor: Color = onLevel1 ? Color(nsColor: .systemGreen).opacity(0.50) : tint.opacity(0.36)

        return HStack(spacing: 6) {
            Image(systemName: action.symbolName)
                .font(.system(size: 12 * scale, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)
            Text(action.shortLabel)
                .font(.system(size: 11.5 * scale, weight: .semibold))
                .foregroundStyle(ColorTokens.primaryText)
                .lineLimit(1)
            if onLevel1 {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color(nsColor: .systemGreen))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Capsule().fill(fillColor))
        .overlay(Capsule().strokeBorder(strokeColor, lineWidth: 0.9))
        .opacity(isPickedUp ? 0.30 : 1.0)
        .scaleEffect(isPickedUp ? 0.92 : 1.0)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isPickedUp)
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("ShakeStudioSpace"))
                .onChanged { value in
                    if ui.drag.source == nil {
                        ui.drag.source = .dock(action)
                        HapticDetentEngine.scrubTick()
                    }
                    updateSpatialDrag(at: value.location, wheelCenter: wheelCenter, wheelScale: wheelScale)
                }
                .onEnded { value in
                    commitSpatialDrag(at: value.location, wheelCenter: wheelCenter)
                }
        )
        .help(action.detailTitle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Action: \(action.detailTitle)")
        .accessibilityValue(onLevel1 ? "On wheel" : "Available")
        .accessibilityHint("Drag onto the Shake Wheel to add")
    }

    // MARK: - High-Legibility Optical Borders (100% aligned with PasteArc LiquidStageContainer)

    var studioCapsuleBorder: some View {
        let increased = colorSchemeContrast == .increased
        return ZStack {
            if !increased {
                Capsule()
                    .inset(by: 1.0)
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.32), Color.white.opacity(0.10)]
                                : [Color.white.opacity(0.95), Color.white.opacity(0.42)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
            }
            Capsule()
                .strokeBorder(
                    increased ? Color.primary.opacity(0.55) : Color.black.opacity(colorScheme == .dark ? 0.68 : 0.24),
                    lineWidth: increased ? 1.5 : 1.1
                )
        }
        .allowsHitTesting(false)
    }
}

/// Leaf host that observes `ShakeStudioDragState` so starting/ending a drag or crossing slots NEVER invalidates `ShakeWheelStudioView.body`.
struct FloatingStudioDragOverlayHost: View {
    let drag: ShakeStudioDragState
    let cursor: ShakeStudioDragCursorState

    var body: some View {
        if let source = drag.source {
            FloatingStudioDragOverlayView(
                source: source,
                cursor: cursor,
                isSnappedToSlot: drag.hoverInsertSlot != nil || drag.hoverSubInsertSlot != nil
            )
        }
    }
}

/// Isolated 120Hz floating drag chip that ONLY observes `ShakeStudioDragCursorState` so dragging never re-renders the wheel or dock.
struct FloatingStudioDragOverlayView: View {
    let source: StudioDragSource
    let cursor: ShakeStudioDragCursorState
    let isSnappedToSlot: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let action = source.action
        let isDeleting = cursor.isDraggingOutToDelete
        let tint = isDeleting ? Color(nsColor: .systemRed) : RadialTintResolver.color(for: action.tint)
        HStack(spacing: 7) {
            Image(systemName: isDeleting ? "trash.fill" : action.symbolName)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
            Text(isDeleting ? "Release to Remove" : action.shortLabel)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(
            Capsule().fill(
                LinearGradient(
                    colors: [tint, tint.opacity(0.84)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        )
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.60), lineWidth: 1.0))
        .scaleEffect(isDeleting ? 1.06 : (isSnappedToSlot ? 0.88 : 1.0))
        .opacity(isSnappedToSlot && !isDeleting ? 0.72 : 1.0)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isDeleting)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isSnappedToSlot)
        .position(cursor.location)
        .allowsHitTesting(false)
    }
}

private extension View {
    /// Zero-nested-blur translucent optical surface designed specifically to sit on top of the Studio's
    /// single full-screen GPU `NSVisualEffectView` backdrop (eliminates 5 nested real-time `.glassEffect`
    /// WindowServer blur passes so Studio stays locked at silky 120Hz ProMotion).
    @ViewBuilder
    func studioGlassSurface<S: Shape>(
        in shape: S,
        colorScheme: ColorScheme,
        reduceTransparency: Bool,
        contrast: ColorSchemeContrast
    ) -> some View {
        if reduceTransparency || contrast == .increased {
            self
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(shape)
        } else {
            self
                .background {
                    shape.fill(
                        colorScheme == .dark
                            ? Color(nsColor: .windowBackgroundColor).opacity(0.76)
                            : Color.white.opacity(0.84)
                    )
                }
                .clipShape(shape)
        }
    }
}
