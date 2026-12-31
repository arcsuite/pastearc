import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// Modular, native macOS Settings window built on PasteArc's Liquid Glass & Solid DesignSystem.
/// Zero idle timers, 120Hz ProMotion transitions, low cognitive load, and responsive sizing.
struct SettingsWindowView: View {
    @Bindable var coordinator: AppCoordinator
    var onShortcutsUpdated: () -> [ShortcutAction] = { [] }
    var onTestRadialWheel: (RadialWheelCategory) -> Void = { _ in }
    var onOpenShakeWheelStudio: (RadialWheelCategory) -> Void = { _ in }
    var onReplayFeatureGuide: () -> Void = {}

    @State private var state = SettingsViewState()
    @State private var searchQuery: String = ""
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var sidebarNamespace

    private var isSolid: Bool {
        coordinator.surfaceAppearance == .solid || reduceTransparency
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarColumn
                .frame(width: 224)

            Rectangle()
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08))
                .frame(width: 0.75)
                .ignoresSafeArea()

            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(windowBackdrop)
        .environment(\.pasteArcIsSolidSurface, isSolid)
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 760, minHeight: 520)
        .overlay(alignment: .bottom) {
            if let status = state.statusMessage {
                FloatingGlassToast(
                    message: status,
                    fontScale: coordinator.userFontScale,
                    actionTitle: state.statusUndoAction != nil ? "Undo" : nil,
                    actionSymbol: state.statusUndoAction != nil ? "arrow.uturn.backward" : nil,
                    actionShortcut: state.statusUndoAction != nil ? "⌘Z" : nil,
                    onAction: state.statusUndoAction
                )
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background {
            // Enable ⌘Z Undo directly inside the Settings window (matches Clear History / Prune Missing Files copy)
            Button("") {
                if let undoAction = state.statusUndoAction {
                    undoAction()
                } else if coordinator.canUndoAction {
                    coordinator.undoLastAction()
                    Task {
                        state.actualDiskBytes = await coordinator.computeActualStorageDirectoryBytes()
                    }
                    state.showStatus("Undid last deletion.")
                }
            }
            .keyboardShortcut("z", modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .onChange(of: coordinator.selectedSettingsSection) { _, _ in
            state.clearInlineConfirmations()
        }
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: isSolid)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.statusMessage)
        .onChange(of: searchQuery) { _, newQuery in
            let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if !coordinator.selectedSettingsSection.matches(query: trimmed) {
                if let firstMatch = SettingsSectionGroup.allCases
                    .flatMap(\.sections)
                    .first(where: { $0.matches(query: trimmed) }) {
                    coordinator.selectedSettingsSection = firstMatch
                }
            }
        }
        .onAppear {
            coordinator.refreshAccessibilityStatus()
            coordinator.refreshLaunchAtLoginStatus()
            state.refreshSystemState()
            if state.actualDiskBytes == nil {
                Task {
                    state.actualDiskBytes = await coordinator.computeActualStorageDirectoryBytes()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            coordinator.refreshAccessibilityStatus()
            coordinator.refreshLaunchAtLoginStatus()
            state.refreshSystemState()
        }
    }

    // MARK: - Adaptive Window Backdrop (Responds Live to Liquid Glass ↔ Solid)

    @ViewBuilder
    private var windowBackdrop: some View {
        if isSolid {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
        } else {
            ZStack {
                SurfaceMaterialView(material: colorScheme == .dark ? .hudWindow : .underWindowBackground)
                (colorScheme == .dark ? Color.black.opacity(0.28) : Color.white.opacity(0.36))
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color.white.opacity(0.05), Color.clear, Color.black.opacity(0.16)]
                        : [Color.white.opacity(0.26), Color.clear, Color.black.opacity(0.025)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .ignoresSafeArea()
        }
    }

    // MARK: - Sidebar

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Space for macOS traffic lights + subtle brand caption
            HStack(spacing: 8) {
                Spacer()
                Text("Settings")
                    .font(.system(size: 11.5 * coordinator.userFontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.secondaryText)
            }
            .padding(.top, 14)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(ColorTokens.secondaryText)
                TextField("Search settings…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5 * coordinator.userFontScale))
                    .accessibilityLabel("Search Settings")
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ColorTokens.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear settings search")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 27)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.7))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            let filteredGroups: [(group: SettingsSectionGroup, sections: [SettingsSection])] = SettingsSectionGroup.allCases.compactMap { group in
                let matched = group.sections.filter { $0.matches(query: searchQuery) }
                return matched.isEmpty ? nil : (group, matched)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if filteredGroups.isEmpty {
                        Text("No matching settings")
                            .font(.system(size: 11.5 * coordinator.userFontScale))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.top, 8)
                    } else {
                        ForEach(filteredGroups, id: \.group.id) { entry in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.group.rawValue.uppercased())
                                    .font(.system(size: 10 * coordinator.userFontScale, weight: .semibold))
                                    .tracking(0.5)
                                    .foregroundStyle(ColorTokens.secondaryText)
                                    .padding(.horizontal, 10)
                                    .padding(.bottom, 2)

                                ForEach(entry.sections) { section in
                                    sidebarRow(for: section)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 12)
                .background(ScrollViewPanBridge(axis: .vertical, showScrollbar: coordinator.showScrollbars))
            }

            // Quiet footer showing active surface style with one-click quick toggle
            sidebarFooter
        }
        .background(
            isSolid
                ? (colorScheme == .dark ? Color.white.opacity(0.025) : Color.black.opacity(0.025))
                : (colorScheme == .dark ? Color.black.opacity(0.16) : Color.white.opacity(0.22))
        )
    }

    private func sidebarRow(for section: SettingsSection) -> some View {
        let isSelected = coordinator.selectedSettingsSection == section
        return Button {
            guard coordinator.selectedSettingsSection != section else { return }
            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                coordinator.selectedSettingsSection = section
            }
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            isSelected
                                ? section.badgeColor
                                : section.badgeColor.opacity(colorScheme == .dark ? 0.24 : 0.16)
                        )
                        .frame(width: 22, height: 22)

                    Image(systemName: section.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : section.badgeColor)
                }

                Text(section.shortTitle)
                    .font(.system(size: 12.5 * coordinator.userFontScale, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? ColorTokens.primaryText : ColorTokens.primaryText.opacity(0.84))
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 33)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            isSolid
                                ? ColorTokens.accent.opacity(colorScheme == .dark ? 0.22 : 0.14)
                                : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.74))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(
                                    isSolid
                                        ? ColorTokens.accent.opacity(0.32)
                                        : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08)),
                                    lineWidth: 0.75
                                )
                        )
                        .matchedGeometryEffect(id: "SettingsSidebarActivePill", in: sidebarNamespace)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(section.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var sidebarFooter: some View {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return VStack(spacing: 8) {
            Rectangle()
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07))
                .frame(height: 0.75)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("PasteArc")
                        .font(.system(size: 11.5 * coordinator.userFontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Text("v\(appVersion) · Offline")
                        .font(.system(size: 10 * coordinator.userFontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                }

                Spacer(minLength: 0)

                // Quick Surface Switch pill right in the footer
                Button {
                    withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                        coordinator.surfaceAppearance = coordinator.surfaceAppearance == .liquidGlass ? .solid : .liquidGlass
                    }
                    HapticDetentEngine.scrubTick()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: coordinator.surfaceAppearance.symbolName)
                            .font(.system(size: 10, weight: .semibold))
                        Text(coordinator.surfaceAppearance == .liquidGlass ? "Glass" : "Solid")
                            .font(.system(size: 10.5 * coordinator.userFontScale, weight: .semibold))
                    }
                    .foregroundStyle(ColorTokens.accent)
                    .padding(.horizontal, 9)
                    .frame(minWidth: 64, minHeight: 22)
                    .fixedSize()
                    .background(ColorTokens.accent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(ColorTokens.accent.opacity(0.32), lineWidth: 0.7))
                }
                .buttonStyle(TactilePressButtonStyle())
                .accessibilityLabel("Toggle Liquid Glass / Solid surface")
                .help("Toggle Liquid Glass / Solid surface")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
    }

    // MARK: - Detail Canvas

    private var detailColumn: some View {
        let section = coordinator.selectedSettingsSection
        return VStack(spacing: 0) {
            // Clean section header aligned identically to the centered 660pt detail column at every window width
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(section.badgeColor.opacity(colorScheme == .dark ? 0.22 : 0.14))
                        .frame(width: 34, height: 34)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(section.badgeColor.opacity(0.32), lineWidth: 0.75)
                        )
                    Image(systemName: section.symbolName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(section.badgeColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(section.rawValue)
                        .font(.system(size: 18 * coordinator.userFontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Text(section.subtitle)
                        .font(.system(size: 11.5 * coordinator.userFontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.top, 22)
            .padding(.horizontal, 26)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .center)

            Rectangle()
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07))
                .frame(height: 0.75)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    detailContent(for: section)
                }
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.horizontal, 26)
                .padding(.top, 20)
                .padding(.bottom, 54)
                .frame(maxWidth: .infinity, alignment: .center)
                .background(ScrollViewPanBridge(axis: .vertical, showScrollbar: coordinator.showScrollbars))
            }
            .id(section)
        }
        .animation(nil, value: section)
    }

    @ViewBuilder
    private func detailContent(for section: SettingsSection) -> some View {
        switch section {
        case .general:
            SettingsGeneralSection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid,
                onReplayFeatureGuide: onReplayFeatureGuide
            )
        case .layout:
            SettingsAppearanceSection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid
            )
        case .revolver:
            SettingsRevolverSection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid
            )
        case .shakeWheel:
            SettingsShakeWheelSection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid,
                onTestRadialWheel: onTestRadialWheel,
                onOpenShakeWheelStudio: onOpenShakeWheelStudio
            )
        case .airClips:
            SettingsAirClipsSection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid
            )
        case .finderCut:
            SettingsFinderCutSection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid
            )
        case .shortcuts:
            SettingsShortcutsSection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid,
                onShortcutsUpdated: onShortcutsUpdated
            )
        case .privacy:
            SettingsPrivacySection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid
            )
        case .storage:
            SettingsStorageSection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid
            )
        case .backup:
            SettingsBackupSection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid
            )
        case .accessibility:
            SettingsAccessibilitySection(
                coordinator: coordinator,
                state: state,
                isSolid: isSolid
            )
        }
    }
}
