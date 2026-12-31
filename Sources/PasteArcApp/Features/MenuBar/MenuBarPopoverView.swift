import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Observable keyboard navigation & local quick-search state for the Menu Bar control sheet.
/// Kept strictly isolated from `AppCoordinator.searchText` so quick lookups in the Menu Bar
/// never mutate or disturb the Main Stage's active search or filters.
@MainActor
@Observable
final class MenuBarPopoverState {
    var query: String = ""
    var showPinnedOnly: Bool = false
    var selectedIndex: Int = 0
    var hoveredClipID: UUID?
    var hoveredActionID: String?
    var didClearClipboard: Bool = false
    private var clearResetTask: Task<Void, Never>?
    /// Mouse screen position captured on keyboard arrow navigation so a stationary pointer
    /// resting over the list never steals selection back until the user actually moves the mouse.
    var keyboardNavMouseAnchor: NSPoint? = nil

    func reset() {
        query = ""
        showPinnedOnly = false
        selectedIndex = 0
        hoveredClipID = nil
        hoveredActionID = nil
        keyboardNavMouseAnchor = nil
        cancelClearFeedback()
    }

    func triggerClearFeedback() {
        clearResetTask?.cancel()
        didClearClipboard = true
        clearResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, let self else { return }
            self.didClearClipboard = false
            self.clearResetTask = nil
        }
    }

    func cancelClearFeedback() {
        clearResetTask?.cancel()
        clearResetTask = nil
        didClearClipboard = false
    }

    func moveSelection(by delta: Int, count: Int) {
        guard count > 0 else { return }
        let next = min(max(selectedIndex + delta, 0), count - 1)
        if next != selectedIndex {
            selectedIndex = next
            HapticDetentEngine.scrubTick()
        } else {
            HapticDetentEngine.boundaryStop()
        }
        keyboardNavMouseAnchor = NSEvent.mouseLocation
        hoveredClipID = nil
    }

    func shouldAcceptPointerHover() -> Bool {
        guard let anchor = keyboardNavMouseAnchor else { return true }
        let current = NSEvent.mouseLocation
        if hypot(current.x - anchor.x, current.y - anchor.y) < 4.0 {
            return false
        }
        keyboardNavMouseAnchor = nil
        return true
    }

    func filteredClips(from coordinator: AppCoordinator) -> [ClipItem] {
        let base = coordinator.recentUnfilteredItems.isEmpty ? coordinator.items : coordinator.recentUnfilteredItems
        let scoped = showPinnedOnly ? base.filter(\.isPinned) : base
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Array(scoped.prefix(10))
        }
        let direct = scoped.filter { SearchTextNormalizer.matches(query: trimmed, in: $0) }
        if direct.count >= 5 {
            return Array(direct.prefix(10))
        }
        let directIDs = Set(direct.map(\.id))
        let fuzzy = FuzzySearchEngine.rankMatches(
            query: trimmed,
            in: scoped,
            excluding: directIDs,
            maxResults: 10 - direct.count
        )
        return Array((direct + fuzzy).prefix(10))
    }
}

/// Brand-new, calm, Liquid Glass Menu Bar control sheet for PasteArc.
/// Organized into 3 purposeful zones:
/// 1. Header & Live/Paused status pill
/// 2. Instant bilingual fuzzy Quick Search + recent clips shelf with hover Pin-to-Air / Plain Copy
/// 3. Context-aware 3-tile Action Dock + minimal footer
struct MenuBarPopoverView: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: MenuBarPopoverState
    let onPasteClip: (ClipItem, Bool) -> Void
    var onEnqueueClip: (ClipItem) -> Void = { _ in }
    let onPinClipToAir: (ClipItem) -> Void
    let onOpenMainStage: () -> Void
    let onOpenRevolver: () -> Void
    let onOpenSettings: (SettingsSection) -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isSearchFocused: Bool
    @Namespace private var rowSelectionNamespace

    private var isSolid: Bool {
        coordinator.surfaceAppearance == .solid
    }

    private var scale: CGFloat {
        min(max(coordinator.userFontScale, 0.92), 1.18)
    }

    var filteredClips: [ClipItem] {
        state.filteredClips(from: coordinator)
    }

    var body: some View {
        LiquidStageContainer(cornerRadius: 16, isSolid: isSolid) {
            VStack(spacing: 0) {
                headerStrip
                #if DIRECT_DISTRIBUTION
                if SparkleUpdaterController.shared.hasBannerUpdate,
                   let update = SparkleUpdaterController.shared.availableUpdate {
                    updateAvailableStrip(release: update)
                }
                #endif
                if coordinator.needsAccessibilityAttention {
                    accessibilityNoticeStrip
                }
                Divider().opacity(0.28)
                searchAndFilterBar
                recentClipsShelf
                if coordinator.burnCopyEnabled && coordinator.isBurnCopyArmed {
                    Divider().opacity(0.24)
                    activeBurnCopyStrip
                }
                if coordinator.activeFinderCutCount > 0, let cutLabel = coordinator.activeFinderCutLabel {
                    Divider().opacity(0.24)
                    activeFinderCutStrip(label: cutLabel, count: coordinator.activeFinderCutCount)
                }
                if coordinator.pasteSequenceEnabled && !coordinator.pasteQueue.isEmpty {
                    Divider().opacity(0.24)
                    activeSequenceStrip
                }
                Divider().opacity(0.28)
                actionDock
                Divider().opacity(0.22)
                footerStrip
            }
        }
        .frame(width: 336)
        .environment(\.pasteArcIsSolidSurface, isSolid)
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.44 : 0.16),
            radius: 12,
            x: 0,
            y: 6
        )
        .padding(.top, 8)
        .padding(.horizontal, 12)
        .padding(.bottom, 16)
        .onAppear {
            state.selectedIndex = 0
            coordinator.refreshAccessibilityStatus()
            Task { @MainActor in
                await Task.yield()
                isSearchFocused = true
            }
        }
        .onDisappear {
            state.cancelClearFeedback()
        }
        .onChange(of: state.query) { _, _ in
            state.selectedIndex = 0
        }
        .onChange(of: state.showPinnedOnly) { _, _ in
            state.selectedIndex = 0
        }
    }

    // MARK: - Zone 1: Header & Live Status Pill

    private var headerStrip: some View {
        HStack(spacing: 8) {
            Text("PasteArc")
                .font(.system(size: 13 * scale, weight: .semibold, design: .rounded))
                .foregroundStyle(ColorTokens.primaryText)

            statusPill

            Spacer(minLength: 4)

            if let toggleCombo = coordinator.shortcutConfig.bindings[.togglePanel]?.displayString {
                Button {
                    onOpenMainStage()
                } label: {
                    Text(toggleCombo)
                        .font(.system(size: 10 * scale, weight: .medium, design: .monospaced))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("Open PasteArc Main Stage (\(toggleCombo))")
            }

            Button {
                onOpenSettings(.general)
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                    #if DIRECT_DISTRIBUTION
                    if SparkleUpdaterController.shared.hasBannerUpdate {
                        Circle()
                            .fill(Color(red: 0.918, green: 0.702, blue: 0.220))
                            .frame(width: 6, height: 6)
                            .offset(x: -2, y: 2)
                    }
                    #endif
                }
            }
            .buttonStyle(TactilePressButtonStyle())
            .help("Settings… (⌘,)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    #if DIRECT_DISTRIBUTION
    private func updateAvailableStrip(release: GitHubReleaseInfo) -> some View {
        let gold = Color(red: 0.918, green: 0.702, blue: 0.220)
        return HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(gold)
            Text("PasteArc v\(release.version) is ready")
                .font(.system(size: 10.5 * scale, weight: .semibold))
                .foregroundStyle(ColorTokens.primaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("What's New") {
                onDismiss()
                SparkleUpdaterController.shared.presentUpdateWindow()
            }
            .nativeProminentCapsuleButton()
            .controlSize(.mini)
            Button {
                SparkleUpdaterController.shared.dismissBannerForSession()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help("Dismiss until next launch")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(gold.opacity(colorScheme == .dark ? 0.14 : 0.10))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
    #endif

    private var accessibilityNoticeStrip: some View {
        let isReset = coordinator.isAccessibilityPermissionReset
        return HStack(spacing: 6) {
            Image(systemName: isReset ? "exclamationmark.shield.fill" : "bolt.shield.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ColorTokens.sensitiveWarning)
                .accessibilityHidden(true)
            Text(isReset
                 ? "Accessibility reset — remove (−) & re-add (+)"
                 : "Accessibility needed (\(coordinator.accessibilityAffectedSummary))")
                .font(.system(size: 10.5 * scale, weight: .medium))
                .foregroundStyle(ColorTokens.primaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                coordinator.refreshAccessibilityStatus()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Refresh Accessibility Permission Status")
            .accessibilityHint("Re-checks whether macOS Accessibility permission is enabled.")
            .help("Re-check Accessibility permission")
            Button(isReset ? "Fix…" : "Enable…") {
                onDismiss()
                coordinator.requestAccessibilityForAutoPaste()
            }
            .nativeProminentCapsuleButton()
            .controlSize(.mini)
            .accessibilityLabel(isReset ? "Fix Accessibility Permission" : "Enable Accessibility Permission")
            .accessibilityHint("Opens macOS Accessibility settings. If PasteArc is listed after an update, remove it with minus and add it again.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(ColorTokens.sensitiveWarning.opacity(colorSchemeContrast == .increased ? 0.22 : 0.13))
        .overlay(alignment: .bottom) {
            if colorSchemeContrast == .increased {
                Rectangle()
                    .fill(ColorTokens.sensitiveWarning.opacity(0.65))
                    .frame(height: 1)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var statusPill: some View {
        let isPaused = coordinator.isCapturePaused
        let dotColor: Color = isPaused ? Color(nsColor: .systemOrange) : Color(nsColor: .systemGreen)
        let labelText: String = {
            if !isPaused { return "Live" }
            if let until = coordinator.pauseUntilDate {
                let mins = max(1, Int(ceil(until.timeIntervalSinceNow / 60.0)))
                return "Paused · \(mins)m"
            }
            return "Paused"
        }()

        return Button {
            HapticDetentEngine.scrubTick()
            coordinator.toggleCapturePauseQuick()
        } label: {
            HStack(spacing: 5) {
                LiveBeaconDot(color: dotColor, size: 5.5, isPulsing: !isPaused)
                Text(labelText)
                    .font(.system(size: 10.5 * scale, weight: .medium))
                    .foregroundStyle(isPaused ? Color(nsColor: .systemOrange) : ColorTokens.secondaryText)
                    .contentTransition(.interpolate)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(isPaused
                          ? Color(nsColor: .systemOrange).opacity(0.14)
                          : Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05))
            )
        }
        .buttonStyle(TactilePressButtonStyle())
        .help(isPaused ? "Click to resume clipboard capture" : "Click to pause clipboard capture")
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isPaused)
    }

    // MARK: - Zone 2: Quick Search & Recent Clips Shelf

    private var searchAndFilterBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ColorTokens.secondaryText)

                let isQueryRTL = BilingualFontEngine.prefersRightToLeft(state.query)
                TextField("Search recent clips…", text: $state.query)
                    .textFieldStyle(.plain)
                    .font(BilingualFontEngine.font(for: state.query, size: 12 * scale))
                    .multilineTextAlignment(isQueryRTL ? .trailing : .leading)
                    .environment(\.layoutDirection, isQueryRTL ? .rightToLeft : .leftToRight)
                    .focused($isSearchFocused)

                if !state.query.isEmpty {
                    Button {
                        state.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(ColorTokens.secondaryText)
                    }
                    .buttonStyle(TactilePressButtonStyle())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05))
            )

            Button {
                HapticDetentEngine.scrubTick()
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    state.showPinnedOnly.toggle()
                }
            } label: {
                Image(systemName: state.showPinnedOnly ? "pin.fill" : "pin")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(state.showPinnedOnly ? ColorTokens.accent : ColorTokens.secondaryText)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(state.showPinnedOnly
                                  ? ColorTokens.accent.opacity(0.16)
                                  : Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05))
                    )
            }
            .buttonStyle(TactilePressButtonStyle())
            .help(state.showPinnedOnly ? "Showing Pinned Clips (click for All)" : "Filter Pinned Clips")
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var recentClipsShelf: some View {
        let clips = filteredClips
        return Group {
            if clips.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: state.showPinnedOnly ? "pin.slash" : "doc.on.clipboard")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(ColorTokens.secondaryText.opacity(0.7))
                    Text(emptyMessage)
                        .font(.system(size: 11.5 * scale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 120)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(clips.enumerated()), id: \.element.id) { idx, item in
                                MenuBarClipRow(
                                    item: item,
                                    index: idx,
                                    isSelected: idx == state.selectedIndex,
                                    isHovered: state.hoveredClipID == item.id,
                                    coordinator: coordinator,
                                    scale: scale,
                                    colorScheme: colorScheme,
                                    reduceMotion: reduceMotion,
                                    selectionNamespace: rowSelectionNamespace,
                                    onSelect: { asPlain in
                                        onPasteClip(item, asPlain)
                                    },
                                    onEnqueue: {
                                        onEnqueueClip(item)
                                    },
                                    onPinToAir: {
                                        onPinClipToAir(item)
                                    }
                                )
                                .id(item.id)
                                .onHover { hovering in
                                    if hovering {
                                        guard state.shouldAcceptPointerHover() else { return }
                                        state.hoveredClipID = item.id
                                        state.selectedIndex = idx
                                    } else if state.hoveredClipID == item.id {
                                        state.hoveredClipID = nil
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                    .frame(maxHeight: 276)
                    .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.selectedIndex)
                    .onChange(of: state.selectedIndex) { _, newIdx in
                        guard state.keyboardNavMouseAnchor != nil,
                              clips.indices.contains(newIdx) else { return }
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            proxy.scrollTo(clips[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var emptyMessage: String {
        if !state.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "No matching clips"
        }
        return state.showPinnedOnly ? "No pinned clips yet" : "Copy anything to see it here"
    }

    // MARK: - Zone 3: Context-Aware Action Dock

    private var activeBurnCopyStrip: some View {
        let accent = Color(nsColor: .systemOrange)
        return HStack(spacing: 7) {
            HStack(spacing: 4) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 9.5, weight: .bold))
                Text("\(coordinator.burnCopyRemainingSeconds)s")
                    .font(.system(size: 10 * scale, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(accent)
            .clipShape(Capsule())
            .fixedSize()

            VStack(alignment: .leading, spacing: 0.5) {
                Text(L10n.tr("Burn Copy · 1 paste left"))
                    .font(.system(size: 11 * scale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(1)
                Text(L10n.tr("Clears clipboard after one paste"))
                    .font(.system(size: 9.5 * scale, weight: .medium))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                HapticDetentEngine.stampConfirm()
                coordinator.onBurnCopyNowRequested?()
            } label: {
                Text(L10n.tr("Burn Now"))
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(accent.opacity(colorScheme == .dark ? 0.20 : 0.12))
                    .clipShape(Capsule())
            }
            .buttonStyle(TactilePressButtonStyle())
            .fixedSize()
            .help(L10n.tr("Clear clipboard immediately"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(accent.opacity(colorScheme == .dark ? 0.12 : 0.07))
    }

    private func activeFinderCutStrip(label: String, count: Int) -> some View {
        let accent = Color(nsColor: .systemOrange)
        return HStack(spacing: 7) {
            HStack(spacing: 4) {
                Image(systemName: "scissors")
                    .font(.system(size: 9.5, weight: .bold))
                if count > 1 {
                    Text("\(count)")
                        .font(.system(size: 10 * scale, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(accent)
            .clipShape(Capsule())
            .fixedSize()

            VStack(alignment: .leading, spacing: 0.5) {
                Text(label)
                    .font(.system(size: 11 * scale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(1)
                Text("⌘V in Finder to Move")
                    .font(.system(size: 9.5 * scale, weight: .medium))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                HapticDetentEngine.scrubTick()
                coordinator.onCancelFinderCutRequested?()
            } label: {
                Text("Keep Copy")
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(accent.opacity(colorScheme == .dark ? 0.20 : 0.12))
                    .clipShape(Capsule())
            }
            .buttonStyle(TactilePressButtonStyle())
            .fixedSize()
            .help("Disarm Cut mode and keep files as a normal Copy")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(accent.opacity(colorScheme == .dark ? 0.12 : 0.07))
    }

    private var activeSequenceStrip: some View {
        let nextText = coordinator.pasteQueue.nextStep?.displayPreview ?? "Queued clip"
        let isNextRTL = BilingualFontEngine.prefersRightToLeft(nextText)
        return HStack(spacing: 7) {
            HStack(spacing: 4) {
                Image(systemName: "list.number")
                    .font(.system(size: 9.5, weight: .bold))
                Text("\(coordinator.pasteQueue.count)")
                    .font(.system(size: 10 * scale, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Color(nsColor: .systemIndigo))
            .clipShape(Capsule())
            .fixedSize()

            Text(nextText)
                .font(BilingualFontEngine.font(for: nextText, size: 11 * scale, weight: .medium))
                .foregroundStyle(ColorTokens.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .bilingualTextLayout(isRTL: isNextRTL)

            Button {
                HapticDetentEngine.stampConfirm()
                onDismiss()
                coordinator.dispatchNextQueuedItem()
            } label: {
                Text("Paste Next")
                    .font(.system(size: 10.5 * scale, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Color(nsColor: .systemIndigo))
                    .clipShape(Capsule())
            }
            .buttonStyle(TactilePressButtonStyle())
            .fixedSize()
            .help("Paste next queued step (⌃⇧V)")

            Button {
                HapticDetentEngine.scrubTick()
                coordinator.pasteQueue.clear()
                coordinator.onSequenceStateChanged?()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                    .clipShape(Circle())
            }
            .buttonStyle(TactilePressButtonStyle())
            .fixedSize()
            .help("Clear Paste Sequence")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(Color(nsColor: .systemIndigo).opacity(colorScheme == .dark ? 0.12 : 0.07))
    }

    private var actionDock: some View {
        let airCount = coordinator.activeAirClipCount

        return HStack(spacing: 6) {
            MenuBarActionTile(
                id: "stage",
                icon: "rectangle.grid.1x2",
                title: "Main Stage",
                badge: nil,
                accentTint: nil,
                isHovered: state.hoveredActionID == "stage",
                scale: scale,
                colorScheme: colorScheme,
                onHoverChange: { state.hoveredActionID = $0 ? "stage" : (state.hoveredActionID == "stage" ? nil : state.hoveredActionID) }
            ) {
                onOpenMainStage()
            }

            if coordinator.airClipConfig.isEnabled {
                if airCount > 0 {
                    MenuBarActionTile(
                        id: "air",
                        icon: "macwindow.on.rectangle",
                        useGhostGlyph: coordinator.hasGhostAirClips,
                        title: coordinator.hasGhostAirClips ? "Show Air" : "Pin Air",
                        badge: "\(airCount)",
                        accentTint: ColorTokens.accent,
                        isHovered: state.hoveredActionID == "air",
                        scale: scale,
                        colorScheme: colorScheme,
                        onHoverChange: { state.hoveredActionID = $0 ? "air" : (state.hoveredActionID == "air" ? nil : state.hoveredActionID) }
                    ) {
                        if coordinator.hasGhostAirClips {
                            HapticDetentEngine.scrubTick()
                            coordinator.toggleAllAirClipsGhostMode()
                        } else {
                            onDismiss()
                            coordinator.pinLatestClipToAir()
                        }
                    }
                } else {
                    MenuBarActionTile(
                        id: "air",
                        icon: "macwindow.on.rectangle",
                        title: "Pin to Air",
                        badge: nil,
                        accentTint: nil,
                        isHovered: state.hoveredActionID == "air",
                        scale: scale,
                        colorScheme: colorScheme,
                        onHoverChange: { state.hoveredActionID = $0 ? "air" : (state.hoveredActionID == "air" ? nil : state.hoveredActionID) }
                    ) {
                        onDismiss()
                        coordinator.pinLatestClipToAir()
                    }
                }
            }

            if coordinator.revolverEnabled {
                MenuBarActionTile(
                    id: "third",
                    icon: "dial.medium",
                    title: "Revolver",
                    badge: nil,
                    accentTint: nil,
                    isHovered: state.hoveredActionID == "third",
                    scale: scale,
                    colorScheme: colorScheme,
                    onHoverChange: { state.hoveredActionID = $0 ? "third" : (state.hoveredActionID == "third" ? nil : state.hoveredActionID) }
                ) {
                    onOpenRevolver()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Footer Strip

    private var footerStrip: some View {
        HStack(spacing: 10) {
            NativeMenuButton(entries: {
                var entries: [NativeMenuEntry] = []
                if coordinator.isCapturePaused {
                    entries.append(.item(
                        title: "Resume Capture",
                        systemImage: "play.circle.fill"
                    ) {
                        coordinator.resumeCapture()
                    })
                    entries.append(.separator)
                }
                entries.append(.item(
                    title: "Pause for 15 Minutes",
                    systemImage: "timer"
                ) {
                    coordinator.pauseCapture(for: 15 * 60)
                })
                entries.append(.item(
                    title: "Pause for 1 Hour",
                    systemImage: "clock"
                ) {
                    coordinator.pauseCapture(for: 60 * 60)
                })
                entries.append(.item(
                    title: "Pause Until App Switch",
                    systemImage: "arrow.left.arrow.right.square"
                ) {
                    coordinator.pauseCaptureUntilAppSwitch()
                })
                entries.append(.item(
                    title: "Pause Until Resumed",
                    systemImage: "pause.fill"
                ) {
                    coordinator.pauseCapture(for: nil)
                })
                if coordinator.activeAirClipCount > 0 {
                    entries.append(.separator)
                    entries.append(.item(
                        title: coordinator.hasGhostAirClips ? "Wake Ghost Air Clips" : "Ghost All Air Clips",
                        systemImage: coordinator.hasGhostAirClips ? "eye" : "eye.slash"
                    ) {
                        coordinator.toggleAllAirClipsGhostMode()
                    })
                    entries.append(.item(
                        title: "Close All Air Clips (\(coordinator.activeAirClipCount))",
                        systemImage: "xmark.circle",
                        isDestructive: true
                    ) {
                        coordinator.closeAllAirClips()
                    })
                }
                return entries
            }) {
                HStack(spacing: 3.5) {
                    Image(systemName: coordinator.isCapturePaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                    Text(coordinator.isCapturePaused ? "Resume" : "Pause")
                        .font(.system(size: 11 * scale, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5, weight: .semibold))
                        .opacity(0.7)
                }
                .foregroundStyle(ColorTokens.secondaryText)
                .contentShape(Rectangle())
            }
            .fixedSize()

            if coordinator.pasteSequenceEnabled && !coordinator.pasteQueue.savedPresets.isEmpty {
                NativeMenuButton(entries: {
                    coordinator.pasteQueue.savedPresets.map { preset in
                        .item(
                            title: "\(preset.name) (\(preset.steps.count))",
                            systemImage: preset.symbolName
                        ) {
                            coordinator.pasteQueue.loadPreset(preset)
                            coordinator.onSequenceStateChanged?()
                            coordinator.notifyTransientFeedback("Loaded \"\(preset.name)\" (\(preset.steps.count) steps)")
                            onDismiss()
                        }
                    }
                }) {
                    HStack(spacing: 3.5) {
                        Image(systemName: "person.text.rectangle")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Forms")
                            .font(.system(size: 11 * scale, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .semibold))
                            .opacity(0.7)
                    }
                    .foregroundStyle(ColorTokens.secondaryText)
                    .contentShape(Rectangle())
                }
                .fixedSize()
                .accessibilityLabel("Form-Fill and Saved Sequences")
                .accessibilityHint("Load a saved form-fill or paste sequence directly from the menu bar.")
                .help("Quick-launch a saved Form-Fill or Paste Sequence")
            }

            Button {
                coordinator.clearSystemClipboard()
                HapticDetentEngine.stampConfirm()
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    state.triggerClearFeedback()
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: state.didClearClipboard ? "checkmark.circle.fill" : "trash")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(state.didClearClipboard ? Color(nsColor: .systemGreen) : ColorTokens.secondaryText)
                        .contentTransition(.symbolEffect(.replace))
                    Text(state.didClearClipboard ? "Cleared" : "Clear")
                        .font(.system(size: 11 * scale, weight: state.didClearClipboard ? .semibold : .medium))
                        .foregroundStyle(state.didClearClipboard ? Color(nsColor: .systemGreen) : ColorTokens.secondaryText)
                        .contentTransition(.interpolate)
                }
            }
            .buttonStyle(TactilePressButtonStyle())
            .accessibilityLabel("Clear System Clipboard")
            .help("Clear system clipboard")

            Button {
                HapticDetentEngine.scrubTick()
                coordinator.togglePresentationMode()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: coordinator.isPresentationModeActive ? "eye.slash.fill" : "display")
                        .font(.system(size: 10, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                    Text(coordinator.isPresentationModeActive ? "Presenting" : "Present")
                        .font(.system(size: 10.5 * scale, weight: coordinator.isPresentationModeActive ? .semibold : .medium))
                        .contentTransition(.interpolate)
                }
                .foregroundStyle(coordinator.isPresentationModeActive ? ColorTokens.sensitiveWarning : ColorTokens.secondaryText)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(coordinator.isPresentationModeActive ? ColorTokens.sensitiveWarning.opacity(0.14) : Color.clear)
                .clipShape(Capsule())
            }
            .buttonStyle(TactilePressButtonStyle())
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.isPresentationModeActive)
            .accessibilityLabel(coordinator.isPresentationModeActive ? "Exit Presentation Mode" : "Enable Presentation Mode")
            .help("Presentation Mode: temporarily hide PasteArc from screen sharing & recordings, pause capture, close Air Clips, and clear RAM secrets")

            Spacer()

            Button {
                NSApp.terminate(nil)
            } label: {
                Text("Quit")
                    .font(.system(size: 11 * scale, weight: .medium))
                    .foregroundStyle(ColorTokens.secondaryText)
            }
            .buttonStyle(TactilePressButtonStyle())
            .help("Quit PasteArc (⌘Q)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

// MARK: - Compact Clip Row

private struct MenuBarClipRow: View {
    let item: ClipItem
    let index: Int
    let isSelected: Bool
    let isHovered: Bool
    let coordinator: AppCoordinator
    let scale: CGFloat
    let colorScheme: ColorScheme
    let reduceMotion: Bool
    let selectionNamespace: Namespace.ID
    let onSelect: (Bool) -> Void
    let onEnqueue: () -> Void
    let onPinToAir: () -> Void

    private var isSecret: Bool {
        item.sensitivity == .sensitiveSecret
    }

    private var previewText: String {
        if isSecret {
            return "••••••••••  Protected Secret"
        }
        if let title = item.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        let condensed = item.plainTextPreview
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !condensed.isEmpty {
            return String(condensed.prefix(120))
        }
        return item.kind == .image ? "Image Clip" : "Clipboard Item"
    }

    var body: some View {
        let isRTL = !isSecret && BilingualFontEngine.prefersRightToLeft(previewText)
        let selectionFill = ColorTokens.accent.opacity(colorScheme == .dark ? 0.22 : 0.14)

        HStack(spacing: 8) {
            leadingBadge

            VStack(alignment: isRTL ? .trailing : .leading, spacing: 2) {
                Text(previewText)
                    .font(TypographyTokens.cardBody(scale: scale * 0.92, text: previewText))
                    .foregroundStyle(isSecret ? ColorTokens.sensitiveWarning : ColorTokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .bilingualTextLayout(isRTL: isRTL)

                HStack(spacing: 4) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(ColorTokens.accent)
                    }
                    if let app = item.sourceAppName, !app.isEmpty {
                        Text(app)
                            .lineLimit(1)
                        Text("·")
                    }
                    Text(RelativeTimeFormatter.string(for: item.lastUsedAt))
                }
                .font(.system(size: 10 * scale))
                .foregroundStyle(ColorTokens.secondaryText)
                .frame(maxWidth: .infinity, alignment: isRTL ? .trailing : .leading)
            }

            if isHovered {
                HStack(spacing: 4) {
                    if !isSecret {
                        Button {
                            HapticDetentEngine.scrubTick()
                            coordinator.togglePin(item)
                        } label: {
                            Image(systemName: item.isPinned ? "pin.fill" : "pin")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(item.isPinned ? ColorTokens.accent : ColorTokens.secondaryText)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 22, height: 22)
                                .background(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                                .clipShape(Circle())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .accessibilityLabel(item.isPinned ? "Unpin clip" : "Pin clip")
                        .help(item.isPinned ? "Unpin" : "Pin")
                    }

                    if coordinator.airClipConfig.isEnabled {
                        Button {
                            onPinToAir()
                        } label: {
                            Image(systemName: "macwindow.on.rectangle")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ColorTokens.secondaryText)
                                .frame(width: 22, height: 22)
                                .background(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                                .clipShape(Circle())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("Pin to Air")
                    }

                    if item.kind != .image && item.kind != .file && !isSecret {
                        Button {
                            onSelect(true)
                        } label: {
                            Image(systemName: "doc.plaintext")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(ColorTokens.secondaryText)
                                .frame(width: 22, height: 22)
                                .background(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                                .clipShape(Circle())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("Paste as Plain Text (⇧-Click)")
                    }
                }
                .transition(.opacity)
            } else if index < 6 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 9.5 * scale, weight: .medium, design: .monospaced))
                    .foregroundStyle(ColorTokens.secondaryText.opacity(0.65))
                    .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            if isSelected {
                if reduceMotion {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(selectionFill)
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(selectionFill)
                        .matchedGeometryEffect(id: "MenuBarSelectedRow", in: selectionNamespace)
                }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .nativeContextMenu {
            var entries: [NativeMenuEntry] = [
                .item(title: "Paste", systemImage: "doc.on.clipboard") { onSelect(false) }
            ]
            if item.kind != .image && item.kind != .file && !isSecret {
                entries.append(.item(title: "Paste as Plain Text", systemImage: "doc.plaintext") { onSelect(true) })
            }
            entries.append(.separator)
            if !isSecret {
                entries.append(.item(
                    title: item.isPinned ? "Unpin" : "Pin Permanently",
                    systemImage: item.isPinned ? "pin.slash" : "pin.fill"
                ) { coordinator.togglePin(item) })
            }
            if coordinator.airClipConfig.isEnabled && !isSecret {
                entries.append(.item(title: "Pin to Air", systemImage: "macwindow.on.rectangle", action: onPinToAir))
            }
            if coordinator.pasteSequenceEnabled && !isSecret {
                entries.append(.item(title: "Add to Paste Sequence", systemImage: "arrow.right.to.line.compact", action: onEnqueue))
            }
            entries.append(.separator)
            entries.append(.item(title: "Move to Trash", systemImage: "trash") { coordinator.delete(item) })
            return entries
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            if flags.contains(.option), coordinator.pasteSequenceEnabled {
                onEnqueue()
                return
            }
            onSelect(flags.contains(.shift))
        }
    }

    @ViewBuilder
    private var leadingBadge: some View {
        if isSecret {
            badgeBox(tint: ColorTokens.sensitiveWarning) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ColorTokens.sensitiveWarning)
            }
        } else if item.kind == .color, let colorVal = coordinator.analyzer.detectColor(in: item.plainTextPreview) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(red: colorVal.red, green: colorVal.green, blue: colorVal.blue))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
                )
                .frame(width: 26, height: 26)
        } else if item.kind == .image, let thumb = coordinator.thumbnail(for: item, maxPixelSize: 64) {
            Image(nsImage: thumb)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                )
        } else {
            let (symbol, tint): (String, Color) = {
                switch item.kind {
                case .code: return ("chevron.left.forwardslash.chevron.right", Color(nsColor: .systemIndigo))
                case .url: return ("link", Color(nsColor: .systemTeal))
                case .image: return ("photo", Color(nsColor: .systemPurple))
                case .file: return ("doc.fill", Color(nsColor: .systemOrange))
                case .color: return ("paintpalette.fill", Color(nsColor: .systemPink))
                case .richText: return ("text.alignleft", ColorTokens.accent)
                case .plainText: return ("doc.text", ColorTokens.secondaryText)
                }
            }()
            badgeBox(tint: tint) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
            }
        }
    }

    private func badgeBox<Content: View>(tint: Color, @ViewBuilder content: () -> Content) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.12))
            content()
        }
        .frame(width: 26, height: 26)
    }
}

// MARK: - Action Dock Tile

private struct MenuBarActionTile: View {
    let id: String
    let icon: String
    var useGhostGlyph: Bool = false
    let title: String
    let badge: String?
    let accentTint: Color?
    let isHovered: Bool
    let scale: CGFloat
    let colorScheme: ColorScheme
    let onHoverChange: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        let tint = accentTint ?? ColorTokens.primaryText
        let fillOpacity: Double = isHovered
            ? (colorScheme == .dark ? 0.14 : 0.095)
            : (colorScheme == .dark ? 0.075 : 0.05)

        Button(action: action) {
            HStack(spacing: 5) {
                if useGhostGlyph {
                    AirGhostGlyphView(isFilled: true, size: 11.5)
                        .foregroundStyle(accentTint ?? ColorTokens.secondaryText)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accentTint ?? ColorTokens.secondaryText)
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(title)
                    .font(.system(size: 11 * scale, weight: .medium))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                if let badge {
                    Text(badge)
                        .font(.system(size: 9.5 * scale, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(accentTint ?? ColorTokens.accent))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill((accentTint ?? Color.primary).opacity(accentTint != nil ? (isHovered ? 0.22 : 0.14) : fillOpacity))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder((accentTint ?? Color.primary).opacity(isHovered ? 0.22 : 0.08), lineWidth: 0.7)
            )
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover(perform: onHoverChange)
    }
}
