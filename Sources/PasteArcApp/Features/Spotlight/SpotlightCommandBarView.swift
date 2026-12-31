import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Crisp, zero-CPU-idle specular focus aura around the Search Bar while actively focused or searching.
/// Uses pure static GPU-composited stroke layers (no continuous 30fps TimelineView or live Gaussian blur).
private struct LiveSearchAuraOverlay: View {
    let isActive: Bool
    let isPaused: Bool
    let reduceMotion: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        if isActive {
            let accent = isPaused ? ColorTokens.sensitiveWarning : ColorTokens.accent
            let highContrast = colorSchemeContrast == .increased
            ZStack {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                accent.opacity(highContrast ? 1.0 : (colorScheme == .dark ? 0.85 : 0.78)),
                                Color(nsColor: .systemCyan).opacity(highContrast ? 0.85 : (colorScheme == .dark ? 0.65 : 0.52)),
                                accent.opacity(highContrast ? 0.90 : (colorScheme == .dark ? 0.55 : 0.45))
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: highContrast ? 2.0 : 1.45
                    )
                if !reduceMotion {
                    Capsule()
                        .stroke(accent.opacity(colorScheme == .dark ? 0.22 : 0.16), lineWidth: 3.0)
                }
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}

/// Clean 2-island floating top dock:
/// 1) Modular Search Bar island with organic live shining aura, 2) Detached Timeline pill (right).
/// (Timed Pause is available via Settings, Shortcuts, and Deep Links so the clipboard header stays ultra-focused.)
@MainActor
@Observable
private final class CommandBarDropState {
    var isSequenceDropTargeted: Bool = false
}

struct SpotlightCommandBarView: View {
    @Bindable var coordinator: AppCoordinator
    var onDismiss: () -> Void
    var onOpenRevolver: () -> Void = {}
    var onOpenShakeWheelStudio: () -> Void = {}
    var onOpenSettings: (SettingsSection) -> Void = { _ in }
    var onSyncQueuePill: () -> Void = {}
    @FocusState private var isSearchFocused: Bool
    private let dropState = CommandBarDropState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isSolid: Bool {
        coordinator.surfaceAppearance == .solid
    }

    private var isSearchLive: Bool {
        isSearchFocused || !coordinator.searchText.isEmpty
    }

    private var searchPlaceholder: String {
        if coordinator.isCapturePaused {
            return "Capture Paused — Search \(coordinator.activeCollectionName)…"
        }
        return "Search \(coordinator.activeCollectionName)…"
    }

    var body: some View {
        GeometryReader { geo in
            let isNarrow = geo.size.width < 760
            HStack(spacing: isNarrow ? 8 : 10) {
                // Island 1: Independent Modular Search Bar with Organic Live Aura (stays crisply detached from Sequence & Timeline)
                FloatingGlassPill(
                    isActive: !coordinator.searchText.isEmpty,
                    isSolid: isSolid,
                    activeTint: ColorTokens.accent
                ) {
                    HStack(spacing: isNarrow ? 8 : 10) {
                        WindowDragHandleView(onDoubleClick: recenterWindow)
                        .frame(width: 18, height: 30)
                        .help("Drag to move window · Double-click to center")
                        .accessibilityLabel("Move window handle")

                        Image(systemName: coordinator.isCapturePaused ? "pause.circle.fill" : "magnifyingglass")
                            .font(.system(size: 16 * coordinator.userFontScale, weight: .medium))
                            .foregroundStyle(coordinator.isCapturePaused ? ColorTokens.sensitiveWarning : (isSearchLive ? ColorTokens.accent : ColorTokens.secondaryText))
                            .contentTransition(.symbolEffect(.replace))
                            .accessibilityHidden(true)

                        let isSearchRTL = BilingualFontEngine.prefersRightToLeft(coordinator.searchText)
                        TextField(searchPlaceholder, text: $coordinator.searchText)
                            .textFieldStyle(.plain)
                            .focused($isSearchFocused)
                            .font(BilingualFontEngine.font(for: coordinator.searchText, size: 15.5 * coordinator.userFontScale, weight: .regular))
                            .multilineTextAlignment(isSearchRTL ? .trailing : .leading)
                            .environment(\.layoutDirection, isSearchRTL ? .rightToLeft : .leftToRight)
                            .foregroundStyle(ColorTokens.primaryText)
                            .accessibilityLabel("Spotlight clipboard search")
                            .onChange(of: coordinator.searchFocusTrigger) { _, _ in
                                isSearchFocused = true
                            }

                        if !coordinator.searchText.isEmpty {
                            Button {
                                coordinator.searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(ColorTokens.secondaryText)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .transition(.scale(scale: 0.72).combined(with: .opacity))
                            .accessibilityLabel("Clear search")
                        }



                        if coordinator.effectiveHideInScreenSharing {
                            Button {
                                HapticDetentEngine.scrubTick()
                                if coordinator.isPresentationModeActive {
                                    coordinator.togglePresentationMode()
                                } else {
                                    coordinator.hideInScreenSharing = false
                                    coordinator.notifyTransientFeedback("Visible in Screen Sharing & Recording")
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "eye.slash.fill")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    if !isNarrow {
                                        Text(coordinator.isPresentationModeActive ? "Presenting" : "Hidden")
                                            .font(.system(size: 10.5 * coordinator.userFontScale, weight: .semibold))
                                    }
                                }
                                .foregroundStyle(ColorTokens.sensitiveWarning)
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 4)
                                .background(ColorTokens.sensitiveWarning.opacity(0.14))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(TactilePressButtonStyle())
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                            .help(coordinator.isPresentationModeActive
                                  ? "Presentation Mode active (hidden in screen sharing & recordings) — Click to exit"
                                  : "Hidden in Screen Sharing & Recording — Click to make visible")
                            .accessibilityLabel(coordinator.isPresentationModeActive ? "Exit Presentation Mode" : "Show in screen sharing and recordings")
                        }

                        Button {
                            coordinator.isWindowPinned.toggle()
                        } label: {
                            Image(systemName: coordinator.isWindowPinned ? "pin.circle.fill" : "pin.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(coordinator.isWindowPinned ? ColorTokens.accent : ColorTokens.secondaryText)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 30, height: 30)
                                .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 28)
                                .contentShape(Circle())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help(coordinator.isWindowPinned ? "Pinned Open (Clicking outside won't close)" : "Keep Window Open on Outside Click")
                        .accessibilityLabel(coordinator.isWindowPinned ? "Unpin window" : "Keep window open")

                        workspaceOptionsMenu
                    }
                    .padding(.horizontal, isNarrow ? 12 : 16)
                    .frame(height: 44)
                    .background(WindowDragBackgroundView(onDoubleClick: recenterWindow))
                }
                .overlay(
                    LiveSearchAuraOverlay(
                        isActive: isSearchLive,
                        isPaused: coordinator.isCapturePaused,
                        reduceMotion: reduceMotion
                    )
                )
                .frame(minWidth: 260, maxWidth: .infinity)

                // Island 2 (Dynamic Contextual): Appears cleanly ONLY when Paste Sequence is active/recording/expanded
                // or while dragging a clip (drag-to-queue target), keeping the resting top dock focused on Search + Timeline.
                let seqActive = coordinator.pasteQueue.isDrawerExpanded || !coordinator.pasteQueue.isEmpty || coordinator.pasteQueue.isRecording
                let showSequenceIsland = coordinator.pasteSequenceEnabled && (seqActive || coordinator.activeDraggedItem != nil || dropState.isSequenceDropTargeted)
                if showSequenceIsland {
                    let seqTint: Color = coordinator.pasteQueue.isRecording
                        ? Color(nsColor: .systemRed)
                        : (coordinator.pasteQueue.isPaused ? ColorTokens.sensitiveWarning : ColorTokens.accent)
                    Button {
                        withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                            coordinator.pasteQueue.isDrawerExpanded.toggle()
                        }
                    } label: {
                        FloatingGlassPill(
                            isActive: seqActive || dropState.isSequenceDropTargeted,
                            isSolid: isSolid,
                            activeTint: seqTint
                        ) {
                            HStack(spacing: 6) {
                                if coordinator.pasteQueue.isRecording {
                                    LiveBeaconDot(color: Color(nsColor: .systemRed), size: 6, isPulsing: coordinator.isMainPanelVisible)
                                } else if coordinator.pasteQueue.isPaused && !coordinator.pasteQueue.isEmpty {
                                    LiveBeaconDot(color: ColorTokens.sensitiveWarning, size: 6, isPulsing: false)
                                } else {
                                    Image(systemName: dropState.isSequenceDropTargeted ? "plus.circle.fill" : "list.number")
                                        .font(.system(size: 12.5, weight: (seqActive || dropState.isSequenceDropTargeted) ? .semibold : .regular))
                                        .foregroundStyle((seqActive || dropState.isSequenceDropTargeted) ? seqTint : ColorTokens.secondaryText)
                                }
                                if !isNarrow {
                                    Text(dropState.isSequenceDropTargeted ? "Drop to Queue" : "Sequence")
                                        .font(.system(size: 12 * coordinator.userFontScale, weight: (seqActive || dropState.isSequenceDropTargeted) ? .semibold : .medium))
                                        .foregroundStyle((seqActive || dropState.isSequenceDropTargeted) ? ColorTokens.primaryText : ColorTokens.secondaryText)
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                                if !coordinator.pasteQueue.isEmpty {
                                    Text("\(coordinator.pasteQueue.count)")
                                        .font(.system(size: 10 * coordinator.userFontScale, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .contentTransition(.numericText())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(seqTint)
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.horizontal, isNarrow ? 11 : 12)
                            .frame(height: 44)
                            .contentShape(Capsule())
                        }
                        .gentlemanHoverPill(tint: seqTint, isActive: seqActive || dropState.isSequenceDropTargeted)
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .fixedSize()
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .onDrop(of: AppCoordinator.internalDropTypes, isTargeted: Binding(get: { dropState.isSequenceDropTargeted }, set: { dropState.isSequenceDropTargeted = $0 })) { _ in
                        dropState.isSequenceDropTargeted = false
                        let dragged = coordinator.consumeInternalDropItems()
                        guard !dragged.isEmpty else { return false }
                        withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                            _ = coordinator.enqueueClipsIntoSequence(dragged, openDrawer: true)
                        }
                        onSyncQueuePill()
                        return true
                    }
                    .help(coordinator.showShortcutHints ? "Toggle Paste Sequence Rail (⌘⇧S) · Drop clips to queue" : "Toggle Paste Sequence Rail · Drop clips to queue")
                    .accessibilityLabel("Toggle Paste Sequence")
                }

                // Island 3 (Right): Timeline + Dynamic Live Pill using the exact same resting Liquid Glass
                // optical material as the Search Island and Main Stage.
                HStack(spacing: isNarrow ? 6 : 8) {
                    let timelineActive = coordinator.showTimeMachine || coordinator.timeMachineMinutesBack > 0
                    Button {
                        withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                            coordinator.showTimeMachine.toggle()
                        }
                    } label: {
                        FloatingGlassPill(
                            isActive: timelineActive,
                            isSolid: isSolid,
                            activeTint: ColorTokens.accent
                        ) {
                            HStack(spacing: 6) {
                                Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                                    .font(.system(size: 12.5, weight: timelineActive ? .semibold : .regular))
                                    .foregroundStyle(timelineActive ? ColorTokens.accent : ColorTokens.secondaryText)
                                    .rotationEffect(.degrees(timelineActive ? -28 : 0))
                                    .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: timelineActive)
                                if !isNarrow {
                                    Text("Timeline")
                                        .font(.system(size: 12 * coordinator.userFontScale, weight: timelineActive ? .semibold : .medium))
                                        .foregroundStyle(timelineActive ? ColorTokens.primaryText : ColorTokens.secondaryText)
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                            }
                            .padding(.horizontal, isNarrow ? 12 : 13)
                            .frame(height: 44)
                            .contentShape(Capsule())
                        }
                        .gentlemanHoverPill(tint: ColorTokens.accent, isActive: timelineActive)
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .fixedSize()
                    .help(coordinator.showShortcutHints ? "Toggle Detached Timeline (⌘T)" : "Toggle Detached Timeline")
                    .accessibilityLabel("Toggle Timeline")

                    if coordinator.timeMachineMinutesBack > 0 {
                        Button {
                            withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                                coordinator.timeMachineMinutesBack = 0
                            }
                        } label: {
                            FloatingGlassPill(
                                isActive: true,
                                isSolid: isSolid,
                                activeTint: ColorTokens.accent
                            ) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.counterclockwise")
                                        .font(.system(size: 11, weight: .semibold))
                                    if !isNarrow {
                                        Text("Live")
                                            .font(.system(size: 11.5 * coordinator.userFontScale, weight: .semibold))
                                    }
                                }
                                .foregroundStyle(ColorTokens.accent)
                                .padding(.horizontal, 12)
                                .frame(height: 44)
                                .contentShape(Capsule())
                            }
                            .gentlemanHoverPill(tint: ColorTokens.accent, isActive: true)
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .fixedSize()
                        .transition(.scale(scale: 0.88).combined(with: .opacity))
                        .help("Return Timeline to Live")
                        .accessibilityLabel("Return Timeline to Live")
                    }
                }
            }
        }
        .frame(height: 44)
        .background(WindowDragBackgroundView(onDoubleClick: recenterWindow))
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: coordinator.timeMachineMinutesBack > 0)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: coordinator.pasteQueue.isDrawerExpanded)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: coordinator.activeDraggedItem != nil)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.pasteQueue.count)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.pasteQueue.isRecording)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.searchText.isEmpty)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isSearchFocused)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.isWindowPinned)
    }

    private func recenterWindow() {
        coordinator.onResetWindowPosition?()
        HapticDetentEngine.stampConfirm()
        coordinator.notifyTransientFeedback("Window Centered")
    }

    private var workspaceOptionsMenu: some View {
        NativeMenuButton {
            buildWorkspaceOptionsEntries()
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 14))
                .foregroundStyle(ColorTokens.secondaryText)
                .frame(width: 30, height: 30)
                .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 28)
                .contentShape(Circle())
        }
        .fixedSize()
        .help("Workspace & Quick Actions")
        .accessibilityLabel("Workspace options")
    }

    private func buildWorkspaceOptionsEntries() -> [NativeMenuEntry] {
        var entries: [NativeMenuEntry] = [
            .sectionHeader("Workspace"),
            .item(
                title: "Show Shortcut Hints",
                systemImage: "command",
                isChecked: coordinator.showShortcutHints
            ) {
                coordinator.showShortcutHints.toggle()
            }
        ]

        entries.append(.item(
            title: coordinator.isPresentationModeActive ? "Exit Presentation Mode" : "Presentation Mode",
            systemImage: coordinator.isPresentationModeActive ? "eye.slash.fill" : "display",
            isChecked: coordinator.isPresentationModeActive
        ) {
            coordinator.togglePresentationMode()
        })

        if coordinator.isCapturePaused {
            entries.append(.item(title: "Resume Capture Now", systemImage: "play.circle.fill") {
                coordinator.resumeCapture()
            })
        } else {
            entries.append(.submenu(
                title: "Pause Capture",
                systemImage: "pause.circle",
                children: [
                    .item(title: "For 15 Minutes", systemImage: "timer") { coordinator.pauseCapture(for: 15 * 60) },
                    .item(title: "For 1 Hour", systemImage: "clock") { coordinator.pauseCapture(for: 60 * 60) },
                    .separator,
                    .item(title: "Until Switching Apps", systemImage: "app.badge.clock") { coordinator.pauseCaptureUntilAppSwitch() },
                    .item(title: "Until Resumed", systemImage: "pause.circle") { coordinator.pauseCapture(for: nil) }
                ]
            ))
        }

        entries.append(.separator)
        entries.append(.sectionHeader("Quick Access"))
        entries.append(.item(
            title: coordinator.showShortcutHints ? "New Snippet (⌘N)" : "New Snippet…",
            systemImage: "square.and.pencil"
        ) {
            coordinator.resetTransientOverlays()
            coordinator.showNewSnippetSheet = true
        })

        if coordinator.pasteSequenceEnabled {
            entries.append(.item(
                title: coordinator.showShortcutHints ? "Paste Sequence (⌘⇧S)" : "Paste Sequence",
                systemImage: "list.number"
            ) {
                withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                    coordinator.pasteQueue.isDrawerExpanded.toggle()
                }
            })
            entries.append(.item(
                title: coordinator.pasteQueue.isRecording ? "Stop Recording Sequence" : "Record Paste Sequence",
                systemImage: coordinator.pasteQueue.isRecording ? "stop.circle.fill" : "record.circle"
            ) {
                coordinator.pasteQueue.isRecording.toggle()
                if coordinator.pasteQueue.isRecording {
                    coordinator.pasteQueue.isPaused = false
                    coordinator.pasteQueue.isDrawerExpanded = true
                }
                onSyncQueuePill()
            })
        }

        if coordinator.revolverEnabled {
            let revolverKey = coordinator.shortcutConfig.bindings[.inlineGhostPaste]?.displayString ?? "⌃⌥V"
            entries.append(.item(
                title: coordinator.showShortcutHints ? "Revolver (\(revolverKey))" : "Revolver",
                systemImage: "dial.medium.fill"
            ) {
                onOpenRevolver()
            })
        }

        if coordinator.airClipConfig.isEnabled {
            let pinAirKey = coordinator.shortcutConfig.bindings[.pinLatestToAir]?.displayString ?? "⌃⌥⌘A"
            entries.append(.item(
                title: coordinator.showShortcutHints ? "Pin Latest to Air (\(pinAirKey))" : "Pin Latest to Air",
                systemImage: "macwindow.on.rectangle"
            ) {
                coordinator.pinLatestClipToAir()
            })
            if coordinator.activeAirClipCount > 0 {
                entries.append(.item(
                    title: coordinator.hasGhostAirClips ? "Exit Ghost Mode on Air Clips" : "Ghost Mode on Air Clips",
                    systemImage: coordinator.hasGhostAirClips ? "eye" : "eye.slash"
                ) {
                    coordinator.toggleAllAirClipsGhostMode()
                })
                entries.append(.item(
                    title: "Close All Air Clips (\(coordinator.activeAirClipCount))",
                    systemImage: "xmark.square"
                ) {
                    coordinator.closeAllAirClips()
                })
            }
        }

        if coordinator.radialWheelConfig.isEnabled {
            entries.append(.item(title: "Edit Shake Wheel…", systemImage: "circle.hexagongrid.fill") {
                onOpenShakeWheelStudio()
            })
        }

        entries.append(.item(title: "Feature & Gesture Guide", systemImage: "sparkles") {
            coordinator.openFeatureGuide()
        })

        #if DIRECT_DISTRIBUTION
        entries.append(.item(title: "Check for Updates…", systemImage: "arrow.triangle.2.circlepath") {
            SparkleUpdaterController.shared.checkForUpdates { message in
                coordinator.notifyTransientFeedback(message)
            }
        })
        #endif

        entries.append(.item(
            title: coordinator.showShortcutHints ? "Keyboard Shortcuts (⌘/)" : "Keyboard Shortcuts",
            systemImage: "keyboard"
        ) {
            coordinator.showShortcutsSheet.toggle()
        })
        entries.append(.item(
            title: coordinator.showShortcutHints ? "Settings… (⌘,)" : "Settings…",
            systemImage: "gearshape"
        ) {
            onOpenSettings(.general)
        })

        entries.append(.separator)
        entries.append(.item(title: "Clear System Clipboard", systemImage: "xmark.bin") {
            coordinator.clearSystemClipboard()
        })
        entries.append(.separator)

        let unpinnedCount = coordinator.clearableUnpinnedCount
        let secretCount = coordinator.ephemeralSecrets.count
        let totalClearable = coordinator.totalClearableHistoryCount
        entries.append(.item(
            title: totalClearable > 0 ? "Clear Unpinned History (\(totalClearable))…" : "Clear Unpinned History…",
            systemImage: "trash",
            isEnabled: totalClearable > 0,
            isDestructive: true
        ) {
            let wasPinned = coordinator.isWindowPinned
            coordinator.isWindowPinned = true
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            if secretCount > 0 && unpinnedCount > 0 {
                alert.messageText = "Clear \(unpinnedCount) unpinned clip\(unpinnedCount == 1 ? "" : "s") & \(secretCount) secret\(secretCount == 1 ? "" : "s")?"
                alert.informativeText = "Unpinned clips will be moved to Recently Deleted (recoverable for 30 days). Ephemeral RAM secrets will be permanently cleared. Pinned clips and Pinboards stay safe."
            } else if secretCount > 0 {
                alert.messageText = "Clear \(secretCount) ephemeral secret\(secretCount == 1 ? "" : "s")?"
                alert.informativeText = "RAM-only secrets will be permanently cleared from memory. Pinned clips and Pinboards stay safe."
            } else {
                alert.messageText = "Clear \(unpinnedCount) unpinned clip\(unpinnedCount == 1 ? "" : "s")?"
                alert.informativeText = "Unpinned clips will be moved to Recently Deleted (recoverable for 30 days or via ⌘Z). Pinned clips and Pinboards stay safe."
            }
            alert.alertStyle = .warning
            let confirmButton = alert.addButton(withTitle: unpinnedCount > 0 ? "Move to Trash" : "Clear Secrets")
            confirmButton.hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            let response = ModalPresentationHelper.runAlert(alert)
            coordinator.isWindowPinned = wasPinned
            if response == .alertFirstButtonReturn {
                coordinator.clearUnpinnedHistory()
            }
        })

        return entries
    }
}

@MainActor
@Observable
private final class WindowDragHandleState {
    var isHovered: Bool = false
}

/// Subtle 6-dot drag grip on the leading edge of the top Search island.
/// Because the Main Clipboard panel has `isMovableByWindowBackground = false` (so empty-space dragging scrolls cards),
/// this dedicated handle provides an intentional, predictable way to reposition the window—plus double-click to recenter.
private struct WindowDragHandleView: View {
    var onDoubleClick: () -> Void
    private let state = WindowDragHandleState()

    var body: some View {
        ZStack {
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 3) {
                        Circle().frame(width: 2.4, height: 2.4)
                        Circle().frame(width: 2.4, height: 2.4)
                    }
                }
            }
            .foregroundStyle(state.isHovered ? ColorTokens.primaryText.opacity(0.68) : ColorTokens.secondaryText.opacity(0.45))
            .animation(.easeOut(duration: 0.14), value: state.isHovered)

            WindowDragHitTarget(
                onDoubleClick: onDoubleClick,
                onHoverChanged: { hovering in
                    state.isHovered = hovering
                }
            )
        }
        .contentShape(Rectangle())
    }
}

/// Reusable AppKit-backed drag surface for non-interactive chrome regions (Top Dock, Filter Strip, Footer).
/// Foreground buttons, menus, and text fields still receive clicks normally; dragging any empty chrome space
/// moves the floating panel natively at 120Hz, and double-clicking recenters it.
struct WindowDragBackgroundView: NSViewRepresentable {
    var onDoubleClick: (() -> Void)? = nil
    var showHandCursor: Bool = false
    var onHoverChanged: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> DragSurfaceNSView {
        let view = DragSurfaceNSView()
        view.onDoubleClick = onDoubleClick
        view.showHandCursor = showHandCursor
        view.onHoverChanged = onHoverChanged
        return view
    }

    func updateNSView(_ nsView: DragSurfaceNSView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
        nsView.showHandCursor = showHandCursor
        nsView.onHoverChanged = onHoverChanged
    }

    final class DragSurfaceNSView: NSView {
        var onDoubleClick: (() -> Void)?
        var showHandCursor: Bool = false
        var onHoverChanged: ((Bool) -> Void)?
        private var trackingAreaRef: NSTrackingArea?
        private var pushedHandCursor: Bool = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingAreaRef {
                removeTrackingArea(existing)
            }
            guard showHandCursor || onHoverChanged != nil else {
                trackingAreaRef = nil
                return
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
            onHoverChanged?(true)
            if showHandCursor, !pushedHandCursor {
                NSCursor.openHand.push()
                pushedHandCursor = true
            }
        }

        override func mouseExited(with event: NSEvent) {
            onHoverChanged?(false)
            if pushedHandCursor {
                NSCursor.pop()
                pushedHandCursor = false
            }
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2, let onDoubleClick {
                onDoubleClick()
                return
            }
            if let spotlightPanel = window as? SpotlightPanel {
                spotlightPanel.beginWindowDrag(with: event)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

private struct WindowDragHitTarget: NSViewRepresentable {
    var onDoubleClick: () -> Void
    var onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> WindowDragBackgroundView.DragSurfaceNSView {
        let view = WindowDragBackgroundView.DragSurfaceNSView()
        view.onDoubleClick = onDoubleClick
        view.showHandCursor = true
        view.onHoverChanged = onHoverChanged
        return view
    }

    func updateNSView(_ nsView: WindowDragBackgroundView.DragSurfaceNSView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
        nsView.showHandCursor = true
        nsView.onHoverChanged = onHoverChanged
    }
}
