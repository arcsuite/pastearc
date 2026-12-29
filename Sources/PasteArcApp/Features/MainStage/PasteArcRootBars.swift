import AppKit
import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem
import PasteDispatch
import StorageEngine

/// SRP Chrome Bars Module for `PasteArcRootView`:
/// - Unified Top Filter Strip (PinboardBar + App filter chip + 3-view switcher + Source App / Type menus)
/// - Minimal Footer Bar (Grouping menu + Live status beacon + Shortcut hints / clip count)
/// - Empty State View with 1-click Filter Reset.
extension PasteArcRootView {

    var unifiedFilterStrip: some View {
        HStack(spacing: 8) {
            PinboardBarView(coordinator: coordinator)
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

            NativeGlassMorphContainer(spacing: 10, isSolid: isSolid) {
                HStack(spacing: 8) {
                    // Modular 3-View Switcher
                    HStack(spacing: 2) {
                        ForEach(ClipboardViewMode.allCases) { mode in
                            let isSelected = coordinator.viewMode == mode
                            Button {
                                withAnimation(ProMotionPhysics.stageBloom(reduceMotion: reduceMotion)) {
                                    coordinator.viewMode = mode
                                }
                            } label: {
                                Image(systemName: mode.symbolName)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? ColorTokens.primaryText : ColorTokens.secondaryText.opacity(0.76))
                                    .frame(width: 26, height: 22)
                                    .contentShape(Capsule())
                                    .background {
                                        if isSelected {
                                            Capsule()
                                                .fill(Color.primary.opacity(0.13))
                                                .matchedGeometryEffect(id: "ActiveViewModePill", in: viewSwitcherNamespace)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(mode.displayName)
                            .accessibilityLabel("View mode: \(mode.displayName)")
                        }
                    }
                    .padding(2)
                    .frame(height: 26)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(Capsule())
                    .nativeGlassEffectID("viewSwitcherGroup", in: viewSwitcherNamespace, transition: .materialize)

                    // Unified Source App Filter (merges menu + active app chip cleanly with 1-click clear)
                    if !coordinator.availableSourceApps.isEmpty || coordinator.sourceAppFilter != nil {
                        HStack(spacing: 0) {
                            Menu {
                                Button {
                                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                        coordinator.sourceAppFilter = nil
                                    }
                                } label: {
                                    if coordinator.sourceAppFilter == nil {
                                        Label("All Apps", systemImage: "checkmark")
                                    } else {
                                        Text("All Apps")
                                    }
                                }
                                Divider()
                                ForEach(coordinator.availableSourceApps, id: \.self) { appName in
                                    Button {
                                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                            coordinator.sourceAppFilter = appName
                                        }
                                    } label: {
                                        if coordinator.sourceAppFilter == appName {
                                            Label(appName, systemImage: "checkmark")
                                        } else {
                                            Text(appName)
                                        }
                                    }
                                }
                            } label: {
                                if let appFilter = coordinator.sourceAppFilter {
                                    HStack(spacing: 4.5) {
                                        if let appIcon = AppIconCache.shared.icon(bundleID: nil, appName: appFilter) {
                                            Image(nsImage: appIcon)
                                                .resizable()
                                                .aspectRatio(contentMode: .fit)
                                                .frame(width: 12, height: 12)
                                        } else {
                                            Image(systemName: "app.badge")
                                                .font(.system(size: 10.5))
                                        }
                                        Text(appFilter)
                                            .font(.system(size: 11 * coordinator.userFontScale, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(ColorTokens.accent)
                                    .padding(.leading, 8)
                                    .padding(.trailing, 4)
                                    .frame(height: 26)
                                    .frame(maxWidth: 116)
                                } else {
                                    Image(systemName: "app.dashed")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(ColorTokens.secondaryText)
                                        .frame(width: 26, height: 26)
                                        .contentShape(Circle())
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()

                            if coordinator.sourceAppFilter != nil {
                                Button {
                                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                        coordinator.sourceAppFilter = nil
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(ColorTokens.accent.opacity(0.85))
                                        .frame(width: 20, height: 26)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Clear source app filter")
                                .help("Clear source app filter")
                            }
                        }
                        .background(coordinator.sourceAppFilter == nil ? Color.clear : ColorTokens.accent.opacity(0.13))
                        .clipShape(Capsule())
                        .nativeGlassEffectID("sourceAppMenu", in: viewSwitcherNamespace, transition: .matchedGeometry)
                        .help("Filter by Source App")
                        .accessibilityLabel("Filter by source app")
                    }

                    // Unified Content Type Filter with 1-click clear button when active
                    HStack(spacing: 0) {
                        Menu {
                            Button {
                                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                    coordinator.selectedKind = nil
                                }
                            } label: {
                                if coordinator.selectedKind == nil {
                                    Label("All Types", systemImage: "checkmark")
                                } else {
                                    Text("All Types")
                                }
                            }
                            Divider()
                            ForEach(ClipContentKind.allCases) { kind in
                                Button {
                                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                        coordinator.selectedKind = kind
                                    }
                                } label: {
                                    if coordinator.selectedKind == kind {
                                        Label(kind.displayName, systemImage: "checkmark")
                                    } else {
                                        Label(kind.displayName, systemImage: kind.symbolName)
                                    }
                                }
                            }
                        } label: {
                            if let activeKind = coordinator.selectedKind {
                                HStack(spacing: 4) {
                                    Image(systemName: activeKind.symbolName)
                                        .font(.system(size: 11 * coordinator.userFontScale))
                                        .contentTransition(.symbolEffect(.replace))
                                    Text(activeKind.displayName)
                                        .font(.system(size: 11 * coordinator.userFontScale, weight: .semibold))
                                        .contentTransition(.interpolate)
                                        .lineLimit(1)
                                }
                                .foregroundStyle(ColorTokens.accent)
                                .padding(.leading, 8)
                                .padding(.trailing, 4)
                                .frame(height: 26)
                                .contentShape(Capsule())
                            } else {
                                Image(systemName: "square.grid.2x2")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(ColorTokens.secondaryText)
                                    .frame(width: 26, height: 26)
                                    .contentShape(Circle())
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()

                        if coordinator.selectedKind != nil {
                            Button {
                                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                                    coordinator.selectedKind = nil
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(ColorTokens.accent.opacity(0.85))
                                    .frame(width: 20, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear content type filter")
                            .help("Clear content type filter")
                        }
                    }
                    .background(coordinator.selectedKind == nil ? Color.clear : ColorTokens.accent.opacity(0.13))
                    .clipShape(Capsule())
                    .nativeGlassEffectID("contentTypeMenu", in: viewSwitcherNamespace, transition: .materialize)
                    .help("Filter by Content Type")
                    .accessibilityLabel("Filter by content type")
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 42)
        .background(WindowDragBackgroundView(onDoubleClick: {
            coordinator.onResetWindowPosition?()
            HapticDetentEngine.stampConfirm()
            coordinator.notifyTransientFeedback("Window Centered")
        }))
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.sourceAppFilter)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.selectedKind)
    }

    private var supportsGroupingInCurrentView: Bool {
        coordinator.inspectedItem == nil
            && !coordinator.showNewSnippetSheet
            && !coordinator.showFeatureGuide
            && coordinator.templateItemToFill == nil
    }

    var minimalFooterBar: some View {
        let statusSymbol: String = coordinator.isCapturePaused
            ? "pause.circle.fill"
            : (coordinator.isWindowPinned ? "pin.fill" : (isDirectAutoPasteActive ? "bolt.fill" : "lock.shield"))
        let statusText: String = {
            if coordinator.isCapturePaused { return L10n.tr("Capture Paused") }
            if coordinator.isWindowPinned {
                return isDirectAutoPasteActive ? L10n.tr("Pinned Open  ·  Direct") : L10n.tr("Pinned Open")
            }
            return isDirectAutoPasteActive ? L10n.tr("Direct Auto-Paste Ready") : L10n.tr("PasteArc  ·  100% Offline")
        }()
        let statusColor: Color = coordinator.isCapturePaused
            ? ColorTokens.sensitiveWarning
            : (coordinator.isWindowPinned ? ColorTokens.accent : ColorTokens.secondaryText)
        return HStack(spacing: 10) {
            if supportsGroupingInCurrentView {
                Menu {
                    ForEach(ClipGroupingMode.allCases) { mode in
                        Button {
                            coordinator.groupingMode = mode
                        } label: {
                            if coordinator.groupingMode == mode {
                                Label(mode.rawValue, systemImage: "checkmark")
                            } else {
                                Text(mode.rawValue)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.3.group")
                            .font(.system(size: 10, weight: .medium))
                        Text(coordinator.groupingMode == .timeline ? "Group" : coordinator.groupingMode.rawValue)
                            .font(.system(size: 10.5 * coordinator.userFontScale, weight: coordinator.groupingMode == .timeline ? .medium : .semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 7.5, weight: .semibold))
                            .opacity(0.65)
                    }
                    .foregroundStyle(coordinator.groupingMode == .timeline ? ColorTokens.secondaryText : ColorTokens.accent)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(coordinator.groupingMode == .timeline ? Color.primary.opacity(0.055) : ColorTokens.accent.opacity(0.12))
                    .clipShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Group clips by timeline, usage, day, app, or type")
                .help("Group clips by timeline, usage, day, app, or type")

                Rectangle()
                    .fill(ColorTokens.hairlineBorder)
                    .frame(width: 0.75, height: 12)
            }

            HStack(spacing: 5.5) {
                if coordinator.isCapturePaused {
                    LiveBeaconDot(color: ColorTokens.sensitiveWarning, size: 5.5, isPulsing: false)
                } else if isDirectAutoPasteActive || coordinator.isWindowPinned {
                    LiveBeaconDot(
                        color: coordinator.isWindowPinned ? ColorTokens.accent : Color(nsColor: .systemGreen),
                        size: 5.5,
                        isPulsing: coordinator.isMainPanelVisible
                    )
                } else {
                    Image(systemName: statusSymbol)
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(statusText)
                    .contentTransition(.interpolate)
                    .lineLimit(1)
            }
            .font(.system(size: 10.5 * coordinator.userFontScale, weight: (coordinator.isWindowPinned || isDirectAutoPasteActive) ? .medium : .regular))
            .foregroundStyle(statusColor)
            .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: statusText)

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                let revolverShortcut = coordinator.shortcutConfig.bindings[.inlineGhostPaste]?.displayString ?? "⌃⌥V"
                if coordinator.showShortcutHints {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            footerKeyHint("⌘1–9", "Paste")
                            footerKeyHint("Space", "Look")
                            if coordinator.revolverEnabled {
                                footerKeyHint(revolverShortcut, "Revolver")
                            }
                            footerKeyHint("Esc", "Hide")
                        }
                        HStack(spacing: 10) {
                            footerKeyHint("⌘1–9", "Paste")
                            footerKeyHint("Space", "Look")
                            footerKeyHint("Esc", "Hide")
                        }
                        HStack(spacing: 10) {
                            footerKeyHint("⌘1–9", "Paste")
                            footerKeyHint("Esc", "Hide")
                        }
                        footerKeyHint("Esc", "Hide")
                    }
                    .transition(.opacity)
                } else if !coordinator.displayedItems.isEmpty {
                    Text("\(coordinator.displayedItems.count) clips")
                        .font(.system(size: 10.5 * coordinator.userFontScale, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(ColorTokens.secondaryText)
                }

                Button {
                    withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                        coordinator.showShortcutHints.toggle()
                    }
                } label: {
                    Image(systemName: "command")
                        .font(.system(size: 9.5, weight: coordinator.showShortcutHints ? .bold : .medium))
                        .foregroundStyle(coordinator.showShortcutHints ? ColorTokens.accent : ColorTokens.secondaryText.opacity(0.75))
                        .frame(width: 22, height: 20)
                        .background(coordinator.showShortcutHints ? ColorTokens.accent.opacity(0.14) : Color.primary.opacity(0.055))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel(coordinator.showShortcutHints ? "Hide Shortcut Hints" : "Show Shortcut Hints")
                .help(coordinator.showShortcutHints ? "Hide Keyboard Shortcut Hints" : (coordinator.revolverEnabled ? "Show Keyboard Shortcut Hints (⌘1–9, ⌃1–9, Space, \(revolverShortcut))" : "Show Keyboard Shortcut Hints (⌘1–9, ⌃1–9, Space)"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(WindowDragBackgroundView(onDoubleClick: {
            coordinator.onResetWindowPosition?()
            HapticDetentEngine.stampConfirm()
            coordinator.notifyTransientFeedback("Window Centered")
        }))
    }

    private func footerKeyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            KeycapBadge(key, fontScale: coordinator.userFontScale)
            Text(label)
                .font(.system(size: 10.5 * coordinator.userFontScale))
                .foregroundStyle(ColorTokens.secondaryText)
        }
        .fixedSize()
    }

    private var hasNonSmartSearchOrFilter: Bool {
        !coordinator.searchText.isEmpty
            || coordinator.selectedKind != nil
            || coordinator.hasOCROnly
            || coordinator.timeMachineMinutesBack > 0
            || coordinator.sourceAppFilter != nil
    }

    private var hasActiveSearchOrFilter: Bool {
        hasNonSmartSearchOrFilter || coordinator.selectedSmartPinboard != nil
    }

    private var activeEmptyPinboard: Pinboard? {
        guard let id = coordinator.selectedPinboardID else { return nil }
        return coordinator.pinboards.first(where: { $0.id == id })
    }

    private func resetAllFilters() {
        coordinator.updateFilter { state in
            state.searchText = ""
            state.selectedKind = nil
            state.selectedSmartPinboard = nil
            state.hasOCROnly = false
            state.timeMachineMinutesBack = 0
            state.sourceAppFilter = nil
        }
    }

    var emptyStateView: some View {
        let smartOnlyEmpty: SmartPinboard? = (!coordinator.showRecentlyDeleted && !hasNonSmartSearchOrFilter) ? coordinator.selectedSmartPinboard : nil
        let isEmptyPinboard = !coordinator.showRecentlyDeleted && !hasActiveSearchOrFilter && activeEmptyPinboard != nil
        let isEmptyPinned = !coordinator.showRecentlyDeleted && !hasActiveSearchOrFilter && coordinator.showPinnedOnly
        let symbolName: String = {
            if coordinator.showRecentlyDeleted { return "trash" }
            if let smart = smartOnlyEmpty { return smart.symbolName }
            if hasActiveSearchOrFilter { return "line.3.horizontal.decrease.circle" }
            if let board = activeEmptyPinboard { return board.symbolName }
            if isEmptyPinned { return "pin.slash" }
            return "sparkles.rectangle.stack"
        }()
        let titleText: String = {
            if coordinator.showRecentlyDeleted { return L10n.tr("Recently Deleted is empty") }
            if let smart = smartOnlyEmpty { return "No clips in \(smart.displayName)" }
            if hasActiveSearchOrFilter { return L10n.tr("No clips match your filters") }
            if let board = activeEmptyPinboard { return "\"\(board.name)\" is empty" }
            if isEmptyPinned { return L10n.tr("No pinned clips yet") }
            return L10n.tr("Ready when you copy")
        }()
        let subtitleText: String = {
            if coordinator.showRecentlyDeleted { return L10n.tr("Deleted clips remain recoverable here for 30 days.") }
            if let smart = smartOnlyEmpty { return smart.accessibilityHintText }
            if hasActiveSearchOrFilter { return L10n.tr("Try clearing your search query, content type, source app, or Timeline filter.") }
            if isEmptyPinboard { return L10n.tr("Drag any clip onto this Pinboard tab or right-click a clip to save it here.") }
            if isEmptyPinned { return L10n.tr("Pin your favorite snippets or links so they stay permanently at the top.") }
            return L10n.tr("Copy any text, code, color, or screenshot — it appears here instantly, 100% offline.")
        }()

        return VStack(spacing: 10) {
            Image(systemName: symbolName)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(ColorTokens.secondaryText)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            Text(titleText)
                .font(.system(size: 15 * coordinator.userFontScale, weight: .semibold))
                .contentTransition(.interpolate)
                .foregroundStyle(ColorTokens.primaryText)
            Text(subtitleText)
                .font(.system(size: 12.5 * coordinator.userFontScale))
                .foregroundStyle(ColorTokens.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)

            if smartOnlyEmpty != nil {
                Button {
                    coordinator.selectSmartPinboard(nil)
                } label: {
                    Label("Show All Clips", systemImage: "rectangle.stack")
                        .font(.system(size: 12 * coordinator.userFontScale, weight: .semibold))
                }
                .nativeProminentCapsuleButton()
                .controlSize(.regular)
                .padding(.top, 4)
            } else if hasActiveSearchOrFilter {
                Button {
                    resetAllFilters()
                } label: {
                    Label("Reset All Filters", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 12 * coordinator.userFontScale, weight: .semibold))
                }
                .nativeProminentCapsuleButton()
                .controlSize(.regular)
                .padding(.top, 4)
            } else if isEmptyPinboard || isEmptyPinned {
                HStack(spacing: 8) {
                    Button {
                        coordinator.showNewSnippetSheet = true
                    } label: {
                        Label("New Snippet", systemImage: "square.and.pencil")
                            .font(.system(size: 12 * coordinator.userFontScale, weight: .semibold))
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.regular)

                    Button {
                        coordinator.selectCollection(pinnedOnly: false, recentlyDeleted: false, pinboardID: nil)
                    } label: {
                        Label("Browse All Clips", systemImage: "rectangle.stack")
                            .font(.system(size: 12 * coordinator.userFontScale, weight: .semibold))
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.regular)
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
}
