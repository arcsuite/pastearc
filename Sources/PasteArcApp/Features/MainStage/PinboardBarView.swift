import SwiftUI
import UniformTypeIdentifiers
import CoreModels
import DesignSystem
import PasteDispatch

@MainActor
@Observable
final class PinboardCreatorState {
    var isPresentingPopover: Bool = false
    var newBoardName: String = ""
    var selectedSymbol: String = "bookmark.fill"
    var selectedAccent: String = "arcBlue"

    var editingBoardID: UUID?
    var editName: String = ""
    var editSymbol: String = "bookmark.fill"
    var editAccent: String = "arcBlue"

    // Drag-and-Drop onto Pinboards, All, Pinned & Trash + Live Tab Reordering
    var draggedPinboardID: UUID?
    var targetedPinboardID: UUID?
    var isTargetingAllTab: Bool = false
    var isTargetingPinnedTab: Bool = false
    var isTargetingTrashTab: Bool = false
    var lastDroppedPinboardID: UUID?
    var dropShimmerTrigger: Int = 0
}

/// Rich, polished Pinboard & Collection strip featuring:
/// - 120Hz gliding capsule selection + soft right-edge fade mask for overflow
/// - Race-free drag-and-drop onto any Pinboard tab (moves between Pinboards, hold ⌥ Option to copy),
///   Pinned tab (pins), All tab (removes from Pinboard or restores from Trash), and Trash tab (soft-deletes with Undo)
/// - Custom Name + Icon + Color Accent creation popover + JSON Pinboard import
/// - Per-tab Edit, Reorder (Move Left / Right), Export JSON, and Delete.
struct PinboardBarView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var creatorState = PinboardCreatorState()
    @Namespace private var tabNamespace
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let availableSymbols: [String] = [
        "bookmark.fill", "bolt.fill", "chevron.left.forwardslash.chevron.right",
        "link", "envelope.fill", "paintbrush.fill", "star.fill", "folder.fill"
    ]

    private static let availableAccents: [(token: String, name: String, color: Color)] = [
        ("arcBlue", "Blue", Color(nsColor: .systemBlue)),
        ("arcPurple", "Purple", Color(nsColor: .systemPurple)),
        ("arcPink", "Pink", Color(nsColor: .systemPink)),
        ("arcOrange", "Orange", Color(nsColor: .systemOrange)),
        ("arcGreen", "Green", Color(nsColor: .systemGreen)),
        ("arcTeal", "Teal", Color(nsColor: .systemTeal))
    ]

    private static func symbolAccessibilityName(for symbol: String) -> String {
        switch symbol {
        case "bookmark.fill": return "Bookmark"
        case "bolt.fill": return "Bolt"
        case "chevron.left.forwardslash.chevron.right": return "Code"
        case "link": return "Link"
        case "envelope.fill": return "Envelope"
        case "paintbrush.fill": return "Paintbrush"
        case "star.fill": return "Star"
        case "folder.fill": return "Folder"
        default: return symbol
        }
    }

    private var activeTabScrollID: String {
        if coordinator.showRecentlyDeleted { return "pinboard-tab-trash" }
        if coordinator.selectedSmartPinboard != nil { return "pinboard-tab-smart" }
        if coordinator.showPinnedOnly { return "pinboard-tab-pinned" }
        if let id = coordinator.selectedPinboardID { return "pinboard-tab-\(id.uuidString)" }
        return "pinboard-tab-all"
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 3) {
                tabPill(
                    title: "All",
                    symbol: nil,
                    accentColor: ColorTokens.accent,
                    count: nil,
                    shortcutHint: coordinator.showShortcutHints ? "⌃1" : nil,
                    isSelected: !coordinator.showPinnedOnly && !coordinator.showRecentlyDeleted && coordinator.selectedPinboardID == nil && coordinator.selectedSmartPinboard == nil,
                    isDropTargeted: creatorState.isTargetingAllTab
                ) {
                    coordinator.selectCollection(pinnedOnly: false, recentlyDeleted: false, pinboardID: nil)
                }
                .help("All Clips (⌃1)")
                .id("pinboard-tab-all")
                .onDrop(of: AppCoordinator.internalDropTypes, isTargeted: Binding(
                    get: { creatorState.isTargetingAllTab },
                    set: { targeted in
                        let validTarget = targeted && coordinator.peekDraggedClipForInternalDrop() != nil
                        if validTarget != creatorState.isTargetingAllTab {
                            creatorState.isTargetingAllTab = validTarget
                            if validTarget { HapticDetentEngine.scrubTick() }
                        }
                    }
                )) { _ in
                    creatorState.isTargetingAllTab = false
                    let dragged = coordinator.consumeInternalDropItems()
                    guard !dragged.isEmpty else { return false }
                    coordinator.dropItemsOntoAllTab(dragged)
                    return true
                }

                tabPill(
                    title: "Pinned",
                    symbol: "pin.fill",
                    accentColor: ColorTokens.accent,
                    count: nil,
                    shortcutHint: coordinator.showShortcutHints ? "⌃2" : nil,
                    isSelected: coordinator.showPinnedOnly && !coordinator.showRecentlyDeleted,
                    isDropTargeted: creatorState.isTargetingPinnedTab
                ) {
                    let next = !(coordinator.showPinnedOnly && !coordinator.showRecentlyDeleted)
                    coordinator.selectCollection(pinnedOnly: next, recentlyDeleted: false, pinboardID: nil)
                }
                .help("Pinned Clips (⌃2)")
                .id("pinboard-tab-pinned")
                .onDrop(of: AppCoordinator.internalDropTypes, isTargeted: Binding(
                    get: { creatorState.isTargetingPinnedTab },
                    set: { targeted in
                        let validTarget = targeted && coordinator.peekDraggedClipForInternalDrop() != nil
                        if validTarget != creatorState.isTargetingPinnedTab {
                            creatorState.isTargetingPinnedTab = validTarget
                            if validTarget { HapticDetentEngine.scrubTick() }
                        }
                    }
                )) { _ in
                    creatorState.isTargetingPinnedTab = false
                    let dragged = coordinator.consumeInternalDropItems()
                    guard !dragged.isEmpty else { return false }
                    coordinator.pinDraggedItems(dragged)
                    return true
                }

                if coordinator.showSmartPinboards {
                    smartPinboardPill
                        .id("pinboard-tab-smart")
                }

                ForEach(Array(coordinator.pinboards.enumerated()), id: \.element.id) { idx, board in
                    let boardColor = Self.color(for: board.accentToken)
                    let count = coordinator.clipCount(for: board.id)
                    let isTargeted = creatorState.targetedPinboardID == board.id
                    tabPillContent(
                        title: board.name,
                        symbol: board.symbolName,
                        accentColor: boardColor,
                        count: count > 0 ? count : nil,
                        shortcutHint: (coordinator.showShortcutHints && idx < 7) ? "⌃\(idx + 3)" : nil,
                        isSelected: coordinator.selectedPinboardID == board.id && !coordinator.showRecentlyDeleted,
                        isDropTargeted: isTargeted,
                        dropShimmerTrigger: creatorState.lastDroppedPinboardID == board.id ? creatorState.dropShimmerTrigger : 0
                    )
                    .help(idx < 7 ? "\(board.name) (⌃\(idx + 3))" : board.name)
                    .onTapGesture {
                        let nextID: UUID? = (coordinator.selectedPinboardID == board.id && !coordinator.showRecentlyDeleted) ? nil : board.id
                        coordinator.selectCollection(pinnedOnly: false, recentlyDeleted: false, pinboardID: nextID)
                    }
                    .id("pinboard-tab-\(board.id.uuidString)")
                    .opacity(creatorState.draggedPinboardID == board.id ? 0.55 : 1.0)
                    .onDrag {
                        coordinator.activeDraggedItem = nil
                        creatorState.draggedPinboardID = board.id
                        return NSItemProvider(object: board.id.uuidString as NSString)
                    }
                    .onDrop(
                        of: AppCoordinator.internalDropTypes,
                        delegate: PinboardTabDropDelegate(
                            targetBoard: board,
                            creatorState: creatorState,
                            coordinator: coordinator
                        )
                    )
                    .contextMenu {
                        if coordinator.pasteSequenceEnabled {
                            Button {
                                coordinator.runPinboardAsSequence(board)
                            } label: {
                                Label("Run as Paste Sequence", systemImage: "arrow.right.to.line.compact")
                            }
                            Divider()
                        }
                        Button {
                            creatorState.editName = board.name
                            creatorState.editSymbol = board.symbolName
                            creatorState.editAccent = board.accentToken
                            creatorState.editingBoardID = board.id
                        } label: {
                            Label("Edit Pinboard (Name, Icon & Color)…", systemImage: "pencil")
                        }
                        if idx > 0 {
                            Button {
                                coordinator.movePinboard(board, direction: -1)
                            } label: {
                                Label("Move Left", systemImage: "arrow.left")
                            }
                        }
                        if idx < coordinator.pinboards.count - 1 {
                            Button {
                                coordinator.movePinboard(board, direction: 1)
                            } label: {
                                Label("Move Right", systemImage: "arrow.right")
                            }
                        }
                        Divider()
                        Button {
                            coordinator.exportPinboardJSON(board)
                        } label: {
                            Label("Export Pinboard (JSON)…", systemImage: "square.and.arrow.up")
                        }
                        Divider()
                        Button(role: .destructive) {
                            coordinator.confirmAndDeletePinboard(board)
                        } label: {
                            Label("Delete Pinboard…", systemImage: "trash")
                        }
                    }
                    .popover(isPresented: Binding(
                        get: { creatorState.editingBoardID == board.id },
                        set: { if !$0 && creatorState.editingBoardID == board.id { creatorState.editingBoardID = nil } }
                    )) {
                        editPinboardPopover(for: board)
                    }
                }

                Button {
                    creatorState.isPresentingPopover.toggle()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11 * coordinator.userFontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 24, height: 26)
                        .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 24)
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("Create New Pinboard (or Import JSON)")
                .accessibilityLabel("Create new Pinboard")
                .popover(isPresented: Binding(
                    get: { creatorState.isPresentingPopover },
                    set: { creatorState.isPresentingPopover = $0 }
                )) {
                    createPinboardPopover
                }

                let totalTrashCount = max(coordinator.storageSummary.trashClips, coordinator.trashItems.count)
                tabPill(
                    title: "Trash",
                    symbol: "trash",
                    accentColor: Color(nsColor: .systemRed),
                    count: totalTrashCount == 0 ? nil : totalTrashCount,
                    isSelected: coordinator.showRecentlyDeleted,
                    isDropTargeted: creatorState.isTargetingTrashTab
                ) {
                    let next = !coordinator.showRecentlyDeleted
                    coordinator.selectCollection(pinnedOnly: false, recentlyDeleted: next, pinboardID: nil)
                }
                .id("pinboard-tab-trash")
                .onDrop(of: AppCoordinator.internalDropTypes, isTargeted: Binding(
                    get: { creatorState.isTargetingTrashTab },
                    set: { targeted in
                        let validTarget = targeted && coordinator.peekDraggedClipForInternalDrop() != nil && !coordinator.showRecentlyDeleted
                        if validTarget != creatorState.isTargetingTrashTab {
                            creatorState.isTargetingTrashTab = validTarget
                            if validTarget { HapticDetentEngine.scrubTick() }
                        }
                    }
                )) { _ in
                    creatorState.isTargetingTrashTab = false
                    let dragged = coordinator.consumeInternalDropItems()
                    guard !coordinator.showRecentlyDeleted, !dragged.isEmpty else { return false }
                    coordinator.deleteItems(dragged)
                    return true
                }
            }
            .padding(.leading, 2)
            .padding(.trailing, 14)
            .background(HorizontalScrollWheelBridge())
        }
        .onChange(of: activeTabScrollID) { _, targetID in
            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                proxy.scrollTo(targetID, anchor: targetID == "pinboard-tab-all" ? .leading : .center)
            }
        }
        }
        .background(PinboardNonDraggableBackground())
        .scrollClipDisabled()
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .black, location: 0.92),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .padding(EdgeInsets(top: -90, leading: -8, bottom: -90, trailing: 0))
        )
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.showPinnedOnly)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.showRecentlyDeleted)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.selectedPinboardID)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: coordinator.selectedSmartPinboard)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: coordinator.pinboards.map(\.id))
        .onChange(of: coordinator.activeDraggedItem?.id) { _, newID in
            if newID != nil {
                creatorState.draggedPinboardID = nil
            } else {
                creatorState.targetedPinboardID = nil
                creatorState.isTargetingAllTab = false
                creatorState.isTargetingPinnedTab = false
                creatorState.isTargetingTrashTab = false
            }
        }
        .accessibilityLabel("Collections and Pinboards")
    }

    private func editPinboardPopover(for board: Pinboard) -> some View {
        let previewColor = Self.color(for: creatorState.editAccent)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(previewColor.opacity(0.18))
                    Image(systemName: creatorState.editSymbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(previewColor)
                }
                .frame(width: 28, height: 28)

                Text("Edit Pinboard")
                    .font(.system(size: 13 * coordinator.userFontScale, weight: .semibold))
            }

            TextField("Pinboard name", text: Binding(
                get: { creatorState.editName },
                set: { creatorState.editName = $0 }
            ))
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(colorSchemeContrast == .increased ? Color.primary.opacity(0.42) : ColorTokens.hairlineBorder, lineWidth: colorSchemeContrast == .increased ? 1.2 : 0.75))
            .onSubmit {
                guard !creatorState.editName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                coordinator.updatePinboard(board, name: creatorState.editName, accentToken: creatorState.editAccent, symbolName: creatorState.editSymbol)
                creatorState.editingBoardID = nil
            }

            HStack(spacing: 6) {
                ForEach(Self.availableSymbols, id: \.self) { symbol in
                    let isChosen = creatorState.editSymbol == symbol
                    Button {
                        creatorState.editSymbol = symbol
                    } label: {
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: isChosen ? .semibold : .regular))
                            .foregroundStyle(isChosen ? previewColor : ColorTokens.secondaryText)
                            .frame(width: 26, height: 26)
                            .background(isChosen ? previewColor.opacity(0.16) : Color.primary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Icon: \(Self.symbolAccessibilityName(for: symbol))")
                    .accessibilityAddTraits(isChosen ? [.isSelected] : [])
                }
            }

            HStack(spacing: 8) {
                ForEach(Self.availableAccents, id: \.token) { entry in
                    let isChosen = creatorState.editAccent == entry.token
                    Button {
                        creatorState.editAccent = entry.token
                    } label: {
                        Circle()
                            .fill(entry.color)
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: isChosen ? 2 : 0))
                            .scaleEffect(isChosen ? 1.15 : 1.0)
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Accent color: \(entry.name)")
                    .accessibilityAddTraits(isChosen ? [.isSelected] : [])
                }
                Spacer()
                Button("Save") {
                    coordinator.updatePinboard(
                        board,
                        name: creatorState.editName,
                        accentToken: creatorState.editAccent,
                        symbolName: creatorState.editSymbol
                    )
                    creatorState.editingBoardID = nil
                }
                .nativeProminentCapsuleButton()
                .controlSize(.small)
                .disabled(creatorState.editName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 276)
    }

    private var createPinboardPopover: some View {
        let previewColor = Self.color(for: creatorState.selectedAccent)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(previewColor.opacity(0.18))
                    Image(systemName: creatorState.selectedSymbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(previewColor)
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 1) {
                    Text("New Pinboard")
                        .font(.system(size: 13 * coordinator.userFontScale, weight: .semibold))
                    Text("Organize permanent reusable clips")
                        .font(.system(size: 10.5 * coordinator.userFontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                }
            }

            TextField("e.g. Prompts, SQL, Replies, Links…", text: Binding(
                get: { creatorState.newBoardName },
                set: { creatorState.newBoardName = $0 }
            ))
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(colorSchemeContrast == .increased ? Color.primary.opacity(0.42) : ColorTokens.hairlineBorder, lineWidth: colorSchemeContrast == .increased ? 1.2 : 0.75))
            .onSubmit {
                guard !creatorState.newBoardName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                coordinator.createPinboard(name: creatorState.newBoardName, accentToken: creatorState.selectedAccent, symbolName: creatorState.selectedSymbol)
                creatorState.newBoardName = ""
                creatorState.isPresentingPopover = false
            }

            HStack(spacing: 6) {
                ForEach(Self.availableSymbols, id: \.self) { symbol in
                    let isChosen = creatorState.selectedSymbol == symbol
                    Button {
                        creatorState.selectedSymbol = symbol
                    } label: {
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: isChosen ? .semibold : .regular))
                            .foregroundStyle(isChosen ? previewColor : ColorTokens.secondaryText)
                            .frame(width: 26, height: 26)
                            .background(isChosen ? previewColor.opacity(0.16) : Color.primary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Icon: \(Self.symbolAccessibilityName(for: symbol))")
                    .accessibilityAddTraits(isChosen ? [.isSelected] : [])
                }
            }

            HStack(spacing: 8) {
                ForEach(Self.availableAccents, id: \.token) { entry in
                    let isChosen = creatorState.selectedAccent == entry.token
                    Button {
                        creatorState.selectedAccent = entry.token
                    } label: {
                        Circle()
                            .fill(entry.color)
                            .frame(width: 18, height: 18)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: isChosen ? 2 : 0)
                            )
                            .scaleEffect(isChosen ? 1.15 : 1.0)
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .accessibilityLabel("Accent color: \(entry.name)")
                    .accessibilityAddTraits(isChosen ? [.isSelected] : [])
                }
                Spacer()
                Button("Create") {
                    coordinator.createPinboard(
                        name: creatorState.newBoardName,
                        accentToken: creatorState.selectedAccent,
                        symbolName: creatorState.selectedSymbol
                    )
                    creatorState.newBoardName = ""
                    creatorState.isPresentingPopover = false
                }
                .nativeProminentCapsuleButton()
                .controlSize(.small)
                .disabled(creatorState.newBoardName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Divider()

            Button {
                creatorState.isPresentingPopover = false
                coordinator.importPinboardJSON()
            } label: {
                Label("Import Pinboard from JSON…", systemImage: "square.and.arrow.down")
                    .font(.system(size: 11.5 * coordinator.userFontScale))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(ColorTokens.accent)
        }
        .padding(14)
        .frame(width: 276)
    }


    @ViewBuilder
    private var smartPinboardPill: some View {
        let activeSmart = coordinator.selectedSmartPinboard
        let accentColor = activeSmart.map { Self.color(for: $0.accentToken) } ?? ColorTokens.accent
        let highContrast = colorSchemeContrast == .increased

        HStack(spacing: 0) {
            Menu {
                if activeSmart != nil {
                    Button {
                        coordinator.selectSmartPinboard(nil)
                    } label: {
                        Label("All Clips", systemImage: "rectangle.stack")
                    }
                    Divider()
                }
                ForEach(SmartPinboard.allCases) { smart in
                    let count = coordinator.smartPinboardCount(for: smart)
                    Button {
                        let next: SmartPinboard? = (activeSmart == smart) ? nil : smart
                        coordinator.selectSmartPinboard(next)
                    } label: {
                        let title = count > 0 ? "\(smart.displayName) (\(count))" : smart.displayName
                        if activeSmart == smart {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Label(title, systemImage: smart.symbolName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: activeSmart?.symbolName ?? "sparkles")
                        .font(.system(size: 10.5 * coordinator.userFontScale, weight: activeSmart != nil ? .semibold : .regular))
                        .foregroundStyle(activeSmart != nil ? accentColor : ColorTokens.secondaryText)
                        .accessibilityHidden(true)
                    Text(activeSmart?.shortName ?? "Smart")
                        .font(.system(size: 12 * coordinator.userFontScale, weight: activeSmart != nil ? .semibold : .medium))
                        .lineLimit(1)
                    if let smart = activeSmart {
                        let count = coordinator.smartPinboardCount(for: smart)
                        if count > 0 {
                            Text("\(count)")
                                .font(.system(size: 9.5 * coordinator.userFontScale, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(accentColor)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Color.primary.opacity(0.08))
                                .clipShape(Capsule())
                        }
                    }
                }
                .foregroundStyle(activeSmart != nil ? ColorTokens.primaryText : ColorTokens.secondaryText)
                .padding(.leading, 10)
                .padding(.trailing, activeSmart != nil ? 4 : 10)
                .frame(height: 28)
                .contentShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(activeSmart.map { "Smart Pinboard: \($0.displayName)" } ?? "Smart Pinboards")
            .accessibilityHint(activeSmart?.accessibilityHintText ?? "Filter clips into automatic smart collections: Today's Links, Code, Images & OCR, or Citations.")
            .accessibilityAddTraits(activeSmart != nil ? [.isSelected] : [])

            if activeSmart != nil {
                Button {
                    coordinator.selectSmartPinboard(nil)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(accentColor.opacity(0.85))
                        .frame(width: 20, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Smart Pinboard")
                .help("Clear Smart Pinboard")
            }
        }
        .background {
            if activeSmart != nil {
                Capsule()
                    .fill(accentColor.opacity(highContrast ? 0.22 : 0.14))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(highContrast ? 0.55 : 0.32),
                                        accentColor.opacity(highContrast ? 0.85 : 0.42)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: highContrast ? 1.4 : 0.75
                            )
                    )
                    .matchedGeometryEffect(id: "ActivePinboardTabPill", in: tabNamespace)
            }
        }
        .gentlemanHoverPill(tint: accentColor, isActive: activeSmart != nil)
        .help(activeSmart?.accessibilityHintText ?? "Automatic Smart Pinboards (Today's Links, Code, Images & OCR, Citations)")
    }

    private func tabPill(
        title: String,
        symbol: String?,
        accentColor: Color,
        count: Int?,
        shortcutHint: String? = nil,
        isSelected: Bool,
        isDropTargeted: Bool = false,
        dropShimmerTrigger: Int = 0,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            tabPillContent(
                title: title,
                symbol: symbol,
                accentColor: accentColor,
                count: count,
                shortcutHint: shortcutHint,
                isSelected: isSelected,
                isDropTargeted: isDropTargeted,
                dropShimmerTrigger: dropShimmerTrigger
            )
        }
        .buttonStyle(TactilePressButtonStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func tabPillContent(
        title: String,
        symbol: String?,
        accentColor: Color,
        count: Int?,
        shortcutHint: String? = nil,
        isSelected: Bool,
        isDropTargeted: Bool = false,
        dropShimmerTrigger: Int = 0
    ) -> some View {
        HStack(spacing: 4.5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10.5 * coordinator.userFontScale, weight: (isSelected || isDropTargeted) ? .semibold : .regular))
                        .foregroundStyle((isSelected || isDropTargeted) ? accentColor : ColorTokens.secondaryText)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: 12 * coordinator.userFontScale, weight: (isSelected || isDropTargeted) ? .semibold : .medium))
                    .lineLimit(1)
                if let count {
                    Text("\(count)")
                        .font(.system(size: 9.5 * coordinator.userFontScale, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle((isSelected || isDropTargeted) ? accentColor : ColorTokens.secondaryText)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(isDropTargeted ? accentColor.opacity(0.18) : Color.primary.opacity(0.08))
                        .clipShape(Capsule())
                }
                if let shortcutHint {
                    Text(shortcutHint)
                        .font(.system(size: 8.5 * coordinator.userFontScale, weight: .medium, design: .monospaced))
                        .foregroundStyle(ColorTokens.secondaryText.opacity(0.65))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle((isSelected || isDropTargeted) ? ColorTokens.primaryText : ColorTokens.secondaryText)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background {
                let highContrast = colorSchemeContrast == .increased
                ZStack {
                    if isSelected && !isDropTargeted {
                        Capsule()
                            .fill(accentColor.opacity(highContrast ? 0.22 : 0.14))
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [
                                                Color.white.opacity(highContrast ? 0.55 : 0.32),
                                                accentColor.opacity(highContrast ? 0.85 : 0.42)
                                            ],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: highContrast ? 1.4 : 0.75
                                    )
                            )
                            .matchedGeometryEffect(id: "ActivePinboardTabPill", in: tabNamespace)
                    } else if isDropTargeted {
                        Capsule()
                            .fill(accentColor.opacity(0.22))
                            .overlay(
                                Capsule()
                                    .strokeBorder(accentColor.opacity(highContrast ? 1.0 : 0.85), lineWidth: highContrast ? 1.8 : 1.4)
                            )
                    }
                }
            }
            .overlay(
                GentlemanActionShimmerOverlay(trigger: dropShimmerTrigger, tint: accentColor, cornerRadius: 14)
            )
            .gentlemanHoverPill(tint: accentColor, isActive: isSelected)
            .scaleEffect(isDropTargeted ? 1.06 : 1.0)
            .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isDropTargeted)
        .contentShape(Capsule())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private static func color(for token: String) -> Color {
        availableAccents.first(where: { $0.token == token })?.color ?? ColorTokens.accent
    }
}

/// Supports BOTH reordering user-created Pinboards via Drag-and-Drop (leaving All, Pinned & Trash fixed)
/// AND dropping a dragged ClipItem onto any Pinboard tab (moves between Pinboards by default; hold ⌥ Option to copy).
private struct PinboardTabDropDelegate: DropDelegate {
    let targetBoard: Pinboard
    let creatorState: PinboardCreatorState
    let coordinator: AppCoordinator

    func dropEntered(info: DropInfo) {
        if coordinator.peekDraggedClipForInternalDrop() != nil {
            creatorState.draggedPinboardID = nil
            creatorState.targetedPinboardID = targetBoard.id
            HapticDetentEngine.scrubTick()
        } else if let draggedID = creatorState.draggedPinboardID, draggedID != targetBoard.id {
            HapticDetentEngine.scrubTick()
            withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
                coordinator.reorderPinboard(draggedID: draggedID, before: targetBoard.id)
            }
        }
    }

    func dropExited(info: DropInfo) {
        if creatorState.targetedPinboardID == targetBoard.id {
            creatorState.targetedPinboardID = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        creatorState.targetedPinboardID = nil
        let dragged = coordinator.consumeInternalDropItems()
        if !dragged.isEmpty {
            creatorState.draggedPinboardID = nil
            let duplicateIfAssigned = NSEvent.modifierFlags.contains(.option)
            coordinator.dropItemsOntoPinboard(dragged, board: targetBoard, duplicateIfAlreadyAssigned: duplicateIfAssigned)
            creatorState.lastDroppedPinboardID = targetBoard.id
            creatorState.dropShimmerTrigger += 1
            return true
        }
        if creatorState.draggedPinboardID != nil {
            creatorState.draggedPinboardID = nil
            HapticDetentEngine.stampConfirm()
            return true
        }
        return false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let dragged = coordinator.peekDraggedClipsForInternalDrop()
        if !dragged.isEmpty {
            let isCopy = dragged.allSatisfy({ $0.pinboardID == nil }) || NSEvent.modifierFlags.contains(.option)
            return DropProposal(operation: isCopy ? .copy : .move)
        }
        return DropProposal(operation: creatorState.draggedPinboardID != nil ? .move : .copy)
    }
}

/// Prevents AppKit's `isMovableByWindowBackground` from hijacking horizontal Pinboard tab drags.
private struct PinboardNonDraggableBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NonDraggableNSView { NonDraggableNSView() }
    func updateNSView(_ nsView: NonDraggableNSView, context: Context) {}

    final class NonDraggableNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
    }
}
