import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AppCore
import CoreModels
import ContentIntelligence
import DesignSystem
import PasteDispatch

@MainActor
@Observable
final class SequenceDrawerUIState {
    var draggedStepID: UUID?
    var dropTargetStepID: UUID?
    var isDropTargeted: Bool = false
    var dropShimmerTrigger: Int = 0
    var editingStepID: UUID?
    var editLabelDraft: String = ""
    var editTextDraft: String = ""
    var isSavingPreset: Bool = false
    var presetNameDraft: String = ""
    var isFormMapperMode: Bool = false
    var isCreatingFormFill: Bool = false
    var formFillNameDraft: String = ""
    var formFillSymbol: String = "rectangle.and.pencil.and.ellipsis"
    var formFillFields: [FormFillFieldDraft] = [
        FormFillFieldDraft(label: "Field 1", value: ""),
        FormFillFieldDraft(label: "Field 2", value: "")
    ]
    var formFillDelimiter: SequenceDelimiter = .tab
    var formFillPlainText: Bool = true

    func beginFormFill(blueprint: FormFillStarterBlueprint? = nil) {
        isSavingPreset = false
        editingStepID = nil
        if let blueprint {
            formFillNameDraft = blueprint.defaultPresetName
            formFillSymbol = blueprint.symbolName
            formFillFields = blueprint.starterFields
            formFillDelimiter = blueprint.defaultDelimiter
            formFillPlainText = true
        } else {
            formFillNameDraft = ""
            formFillSymbol = "rectangle.and.pencil.and.ellipsis"
            formFillFields = [
                FormFillFieldDraft(label: "Full Name", value: ""),
                FormFillFieldDraft(label: "Email", value: "")
            ]
            formFillDelimiter = .tab
            formFillPlainText = true
        }
        isCreatingFormFill = true
    }
}

/// Detached, vertical Liquid Glass **Paste Sequence** companion rail positioned cleanly on the right side
/// of PasteArc's main clipboard stage:
/// - Zero vertical compression of clipboard history
/// - First-class Drag-and-Drop directly from any clip in the clipboard (append or insert before any step)
/// - Tactile vertical reorder with hover drag-grip, quick edit/remove controls, Paused banner with 1-click Resume,
///   app-aware gap badges, quick-load presets in empty state, and sticky native Liquid Glass action bar.
struct PasteSequenceDrawerView: View {
    @Bindable var coordinator: AppCoordinator
    let isSolid: Bool
    let fontScale: CGFloat
    let nextShortcutHint: String
    let onPasteNext: () -> Void
    let onPasteAll: () -> Void
    let onPasteBundle: (SequenceBundleFormat) -> Void
    let onSyncHUD: () -> Void
    let onClear: () -> Void
    let onClose: () -> Void

    @State var ui = SequenceDrawerUIState()
    @Namespace private var sequenceModeNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var sequence: PasteSequenceController { coordinator.pasteQueue }

    private var stepsOrderSignature: Int {
        var hasher = Hasher()
        hasher.combine(sequence.steps.count)
        for step in sequence.steps {
            hasher.combine(step.id)
        }
        return hasher.finalize()
    }

    var body: some View {
        LiquidStageContainer(cornerRadius: 20, isSolid: isSolid) {
            VStack(spacing: 0) {
                headerSection
                hairlineHorizontal
                toolbarSection
                if sequence.isPaused && !sequence.isEmpty {
                    pausedBanner
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if ui.isSavingPreset {
                    savePresetBar
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if ui.isCreatingFormFill {
                    formFillCreatorBar
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if let editID = ui.editingStepID,
                   let step = sequence.steps.first(where: { $0.id == editID }) {
                    inlineStepEditor(for: step)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                stepListSection
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                hairlineHorizontal
                footerActionBar
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    ui.isDropTargeted
                        ? ColorTokens.accent.opacity(0.85)
                        : (sequence.isRecording
                            ? Color(nsColor: .systemRed).opacity(0.45)
                            : (sequence.isPaused && !sequence.isEmpty ? ColorTokens.sensitiveWarning.opacity(0.42) : Color.clear)),
                    style: ui.isDropTargeted ? StrokeStyle(lineWidth: 1.6, dash: [6, 4]) : StrokeStyle(lineWidth: 1.0)
                )
                .allowsHitTesting(false)
        )
        .overlay(
            GentlemanActionShimmerOverlay(trigger: ui.dropShimmerTrigger, tint: ColorTokens.accent, cornerRadius: 20)
        )
        .onDrop(of: AppCoordinator.internalDropTypes, isTargeted: Binding(
            get: { ui.isDropTargeted },
            set: { targeted in
                if targeted && ui.draggedStepID == nil {
                    if !ui.isDropTargeted {
                        HapticDetentEngine.scrubTick()
                    }
                    ui.isDropTargeted = true
                } else if !targeted {
                    ui.isDropTargeted = false
                    ui.dropTargetStepID = nil
                }
            }
        )) { providers in
            ui.isDropTargeted = false
            ui.dropTargetStepID = nil
            if ui.draggedStepID != nil {
                ui.draggedStepID = nil
                return true
            }
            let dragged = coordinator.consumeInternalDropItems()
            if !dragged.isEmpty {
                let added = withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                    coordinator.enqueueClipsIntoSequence(dragged)
                }
                if added > 0 {
                    ui.dropShimmerTrigger += 1
                    onSyncHUD()
                }
                return true
            }
            return handleExternalDropProviders(providers, insertBefore: nil)
        }
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: ui.isSavingPreset)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: ui.isCreatingFormFill)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: ui.editingStepID)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: sequence.isRecording)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: sequence.isPaused)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: sequence.delimiter)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: ui.isFormMapperMode)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: ui.isDropTargeted)
        .animation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion), value: stepsOrderSignature)
        .onChange(of: ui.isSavingPreset) { _, val in
            sequence.isEditingInlineText = val || ui.isCreatingFormFill || ui.editingStepID != nil
        }
        .onChange(of: ui.isCreatingFormFill) { _, val in
            sequence.isEditingInlineText = val || ui.isSavingPreset || ui.editingStepID != nil
        }
        .onChange(of: ui.editingStepID) { _, val in
            sequence.isEditingInlineText = ui.isSavingPreset || ui.isCreatingFormFill || val != nil
        }
        .onChange(of: sequence.isEditingInlineText) { _, val in
            if !val {
                ui.isSavingPreset = false
                ui.isCreatingFormFill = false
                ui.editingStepID = nil
            }
        }
        .onDisappear {
            sequence.isEditingInlineText = false
            ui.isDropTargeted = false
            ui.dropTargetStepID = nil
            ui.draggedStepID = nil
        }
    }

    private var hairlineHorizontal: some View {
        Rectangle()
            .fill(ColorTokens.hairlineBorder)
            .frame(height: 0.5)
    }

    // MARK: - Top Header

    private var headerSection: some View {
        HStack(spacing: 7) {
            if sequence.isRecording {
                LiveBeaconDot(color: Color(nsColor: .systemRed), size: 6, isPulsing: coordinator.isMainPanelVisible)
            } else if !sequence.isEmpty {
                LiveBeaconDot(
                    color: sequence.isPaused ? ColorTokens.sensitiveWarning : ColorTokens.accent,
                    size: 5.5,
                    isPulsing: !sequence.isPaused && coordinator.isMainPanelVisible
                )
            } else {
                Image(systemName: "list.number")
                    .font(.system(size: 12 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.accent)
            }

            Text(sequence.isRecording ? "Recording" : "Paste Sequence")
                .font(.system(size: 12.5 * fontScale, weight: .semibold))
                .foregroundStyle(sequence.isRecording ? Color(nsColor: .systemRed) : ColorTokens.primaryText)
                .lineLimit(1)

            if !sequence.isEmpty {
                Text(sequence.removeAfterPaste ? "\(sequence.count)" : "\(sequence.activeStepNumber)/\(sequence.count)")
                    .font(.system(size: 10 * fontScale, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(sequence.isPaused ? ColorTokens.sensitiveWarning : ColorTokens.accent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background((sequence.isPaused ? ColorTokens.sensitiveWarning : ColorTokens.accent).opacity(0.16))
                    .clipShape(Capsule())
            }

            Spacer(minLength: 4)

            // Record Mode toggle
            Button {
                sequence.isRecording.toggle()
                if sequence.isRecording { sequence.isPaused = false }
                onSyncHUD()
                coordinator.notifyTransientFeedback(
                    sequence.isRecording ? "Recording Sequence — every ⌘C appends" : "Stopped Recording Sequence"
                )
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(sequence.isRecording ? .white : Color(nsColor: .systemRed))
                        .frame(width: 5.5, height: 5.5)
                    Text(sequence.isRecording ? "Rec" : "Record")
                        .font(.system(size: 10 * fontScale, weight: .semibold))
                }
                .foregroundStyle(sequence.isRecording ? .white : ColorTokens.secondaryText)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(sequence.isRecording ? Color(nsColor: .systemRed) : Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.06))
                .clipShape(Capsule())
                .gentlemanHoverPill(tint: Color(nsColor: .systemRed), isActive: sequence.isRecording)
            }
            .buttonStyle(TactilePressButtonStyle())
            .help(coordinator.showShortcutHints ? "Record Mode (⌃⌥⌘R): every ⌘C appends automatically" : "Record Mode: every copy appends automatically")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .frame(width: 22, height: 22)
                    .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 22)
                    .contentShape(Circle())
            }
            .buttonStyle(TactilePressButtonStyle())
            .help(coordinator.showShortcutHints ? "Close Sequence Rail (⌘⇧S)" : "Close Sequence Rail")
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    // MARK: - Paused Status Banner

    private var pausedBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(ColorTokens.sensitiveWarning)
            Text("Sequence Paused")
                .font(.system(size: 11 * fontScale, weight: .semibold))
                .foregroundStyle(ColorTokens.primaryText)
            Spacer(minLength: 4)
            Button("Resume") {
                sequence.isPaused = false
                onSyncHUD()
            }
            .nativeProminentCapsuleButton()
            .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(ColorTokens.sensitiveWarning.opacity(0.12))
        .overlay(alignment: .bottom) { hairlineHorizontal }
    }

    // MARK: - Streamlined Single-Row Toolbar (Low Cognitive Load)

    private var toolbarSection: some View {
        VStack(spacing: 7) {
            HStack(spacing: 5) {
                // Morphing Consume / Keep segmented control
                HStack(spacing: 1.5) {
                    modeChip(title: "Consume", active: sequence.removeAfterPaste) {
                        sequence.removeAfterPaste = true
                    }
                    modeChip(title: "Keep", active: !sequence.removeAfterPaste) {
                        sequence.removeAfterPaste = false
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055))
                .clipShape(Capsule())
                .fixedSize()

                // Compact Gap menu
                let effectiveDefault = sequence.effectiveDelimiter(for: nil, frontmostBundleID: coordinator.activeForegroundBundleID)
                let isAutoAdapted = (effectiveDefault != sequence.delimiter)
                Menu {
                    ForEach(SequenceDelimiter.allCases) { delim in
                        Button {
                            sequence.delimiter = delim
                            onSyncHUD()
                        } label: {
                            if sequence.delimiter == delim {
                                Label(delim.displayName, systemImage: "checkmark")
                            } else {
                                Text(delim.displayName)
                            }
                        }
                    }
                } label: {
                    let gapValue = isAutoAdapted
                        ? "\(effectiveDefault.shortBadge(customString: sequence.customDelimiterString))"
                        : sequence.delimiter.shortBadge(customString: sequence.customDelimiterString)
                    HStack(spacing: 3) {
                        Text(gapValue)
                            .font(.system(size: 9.5 * fontScale, weight: .semibold, design: .rounded))
                            .foregroundStyle(isAutoAdapted ? ColorTokens.accent : ColorTokens.primaryText)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(ColorTokens.secondaryText)
                    }
                    .padding(.horizontal, 7.5)
                    .frame(height: 22)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055))
                    .clipShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .labelStyle(.titleAndIcon)
                .fixedSize()
                .help(isAutoAdapted
                      ? "Gap auto-adapted for \(coordinator.activeForegroundAppName ?? "active app")"
                      : "Separator between steps")

                if !sequence.isEmpty {
                    Button {
                        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                            ui.isFormMapperMode.toggle()
                        }
                        HapticDetentEngine.scrubTick()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "rectangle.and.pencil.and.ellipsis")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Form")
                                .font(.system(size: 9.2 * fontScale, weight: ui.isFormMapperMode ? .semibold : .medium))
                        }
                        .foregroundStyle(ui.isFormMapperMode ? .white : ColorTokens.secondaryText)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(ui.isFormMapperMode ? ColorTokens.accent : Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .fixedSize()
                    .accessibilityLabel("Interactive Form Field-Mapper (inline Tab / Enter / Space toggles + 1-click Auto-Fill)")
                    .help("Interactive Form Field-Mapper (inline Tab / Enter / Space toggles + 1-click Auto-Fill)")
                }

                Spacer(minLength: 2)

                // + Action Step & Smart Split menu
                Menu {
                    ForEach(SequenceActionStep.allCases) { action in
                        Button {
                            sequence.appendActionStep(action)
                            onSyncHUD()
                        } label: {
                            Label(action.displayName, systemImage: action.symbolName)
                        }
                    }
                    Divider()
                    Button {
                        let clipText = PasteboardCoordinator.shared.readCurrentString() ?? coordinator.selectedItem?.plainTextPreview ?? ""
                        let added = sequence.smartSplitAndEnqueue(text: clipText)
                        onSyncHUD()
                        if added > 0 {
                            coordinator.notifyTransientFeedback("Smart Split added \(added) steps")
                        } else if !clipText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && sequence.containsSensitiveText(clipText) {
                            coordinator.notifyTransientFeedback("Protected secrets cannot be added to Paste Sequence")
                        } else {
                            coordinator.notifyTransientFeedback("Copy multi-line or CSV text first")
                        }
                    } label: {
                        Label("Smart Split Clipboard / Selected", systemImage: "scissors")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ColorTokens.primaryText)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055))
                        .clipShape(Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .labelStyle(.titleAndIcon)
                .fixedSize()
                .accessibilityLabel("Add control step (Tab, Enter, Delay) or Smart Split")
                .help("Add control step (Tab, Enter, Delay) or Smart Split")

                optionsMenu
            }

            if sequence.delimiter == .custom {
                HStack(spacing: 6) {
                    Text("Custom:")
                        .font(.system(size: 10 * fontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.secondaryText)
                    TextField("e.g. | or ->", text: Binding(
                        get: { sequence.customDelimiterString },
                        set: { sequence.customDelimiterString = $0 }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.5 * fontScale, design: .monospaced))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.7))
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.02))
        .overlay(alignment: .bottom) { hairlineHorizontal }
    }

    // MARK: - Vertical Step Track (Drag-and-Drop Companion)

    @ViewBuilder
    private var stepListSection: some View {
        if sequence.isEmpty {
            VStack(spacing: 12) {
                Spacer(minLength: 8)

                ZStack {
                    Circle()
                        .fill(ui.isDropTargeted ? ColorTokens.accent.opacity(0.22) : ColorTokens.accent.opacity(0.12))
                        .frame(width: 44, height: 44)
                    Image(systemName: ui.isDropTargeted ? "plus.circle.fill" : "list.number")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(ColorTokens.accent)
                        .contentTransition(.symbolEffect(.replace))
                }

                VStack(spacing: 4) {
                    Text(ui.isDropTargeted ? "Drop to Add Step" : "Drag clips here")
                        .font(.system(size: 12.5 * fontScale, weight: .semibold))
                        .foregroundStyle(ui.isDropTargeted ? ColorTokens.accent : ColorTokens.primaryText)
                    Text(coordinator.showShortcutHints ? "Or ⌥-Click any clip to queue it in order." : "Or right-click any clip to add to sequence.")
                        .font(.system(size: 10.5 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 16)

                VStack(spacing: 7) {
                    if sequence.canUndoClear {
                        Button {
                            withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                                if sequence.undoLastClear() {
                                    onSyncHUD()
                                    coordinator.notifyTransientFeedback("Restored Cleared Paste Sequence (\(sequence.count) steps)")
                                }
                            }
                        } label: {
                            Label("Undo Clear (\(sequence.lastClearedSteps.count))", systemImage: "arrow.uturn.backward")
                                .font(.system(size: 10.5 * fontScale, weight: .semibold))
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                    }

                    HStack(spacing: 6) {
                        Button {
                            let recent = Array(coordinator.visualDisplayedItems.prefix(3).reversed())
                            withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                                _ = coordinator.enqueueClipsIntoSequence(recent)
                            }
                            onSyncHUD()
                        } label: {
                            Label("Last 3", systemImage: "3.circle.fill")
                                .font(.system(size: 10.5 * fontScale, weight: .medium))
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .disabled(coordinator.visualDisplayedItems.isEmpty)

                        Button {
                            let recent = Array(coordinator.visualDisplayedItems.prefix(5).reversed())
                            withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                                _ = coordinator.enqueueClipsIntoSequence(recent)
                            }
                            onSyncHUD()
                        } label: {
                            Label("Last 5", systemImage: "5.circle.fill")
                                .font(.system(size: 10.5 * fontScale, weight: .medium))
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .disabled(coordinator.visualDisplayedItems.isEmpty)
                    }

                    HStack(spacing: 6) {
                        Button {
                            let text = PasteboardCoordinator.shared.readCurrentString() ?? coordinator.selectedItem?.plainTextPreview ?? ""
                            let added = sequence.smartSplitAndEnqueue(text: text)
                            onSyncHUD()
                            if added > 0 {
                                coordinator.notifyTransientFeedback("Smart Split added \(added) steps")
                            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && sequence.containsSensitiveText(text) {
                                coordinator.notifyTransientFeedback("Protected secrets cannot be added to Paste Sequence")
                            } else {
                                coordinator.notifyTransientFeedback("Copy multi-line or CSV text first")
                            }
                        } label: {
                            Label("Smart Split", systemImage: "scissors")
                                .font(.system(size: 10.5 * fontScale, weight: .medium))
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)

                        if !ui.isCreatingFormFill {
                            Button {
                                ui.beginFormFill()
                            } label: {
                                Label("New Form-Fill…", systemImage: "rectangle.and.pencil.and.ellipsis")
                                    .font(.system(size: 10.5 * fontScale, weight: .medium))
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .accessibilityLabel("Create reusable Form-Fill Sequence")
                            .accessibilityHint("Build a saved multi-field form sequence separated by Tab or Enter.")
                        }
                    }

                    if !sequence.savedPresets.isEmpty {
                        VStack(spacing: 5) {
                            Text("SAVED PRESETS")
                                .font(.system(size: 9 * fontScale, weight: .bold, design: .rounded))
                                .foregroundStyle(ColorTokens.secondaryText.opacity(0.75))
                                .padding(.top, 6)
                            ForEach(sequence.savedPresets.prefix(3)) { preset in
                                Button {
                                    sequence.loadPreset(preset)
                                    onSyncHUD()
                                    coordinator.notifyTransientFeedback("Loaded \"\(preset.name)\" (\(preset.steps.count) steps)")
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: preset.symbolName)
                                            .font(.system(size: 10))
                                            .foregroundStyle(ColorTokens.accent)
                                        Text(preset.name)
                                            .font(.system(size: 10.5 * fontScale, weight: .medium))
                                            .lineLimit(1)
                                        if preset.isFormFillTemplate {
                                            Text("Form")
                                                .font(.system(size: 8.5 * fontScale, weight: .semibold, design: .rounded))
                                                .foregroundStyle(ColorTokens.accent)
                                                .padding(.horizontal, 4.5)
                                                .padding(.vertical, 1)
                                                .background(ColorTokens.accent.opacity(0.14))
                                                .clipShape(Capsule())
                                        }
                                        Text("(\(preset.steps.count))")
                                            .font(.system(size: 9.5 * fontScale))
                                            .foregroundStyle(ColorTokens.secondaryText)
                                    }
                                }
                                .nativeGlassCapsuleButton()
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .padding(.top, 2)

                Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(12)
        } else {
            ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(sequence.steps.enumerated()), id: \.element.id) { idx, step in
                        let isNext = (idx == sequence.activeStepIndex)
                        if ui.dropTargetStepID == step.id {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(ColorTokens.accent)
                                    .frame(width: 6, height: 6)
                                Capsule()
                                    .fill(ColorTokens.accent)
                                    .frame(height: 2.5)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                        SequenceStepRowView(
                            step: step,
                            index: idx,
                            isNext: isNext,
                            isPaused: sequence.isPaused,
                            fontScale: fontScale,
                            coordinator: coordinator,
                            sequence: sequence,
                            onSelectClip: { clipID in
                                coordinator.selectClip(id: clipID, revealInStage: true)
                            },
                            onEditStep: {
                                ui.editingStepID = step.id
                                ui.editLabelDraft = step.customLabel ?? ""
                                ui.editTextDraft = step.effectiveText ?? ""
                            },
                            onMakeNext: {
                                sequence.jumpToStep(at: idx)
                                onSyncHUD()
                            },
                            onRemove: {
                                if ui.editingStepID == step.id {
                                    ui.editingStepID = nil
                                }
                                withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                                    sequence.remove(id: step.id)
                                }
                                onSyncHUD()
                            }
                        )
                        .id(step.id)
                        .onDrag {
                            ui.draggedStepID = step.id
                            return NSItemProvider(object: step.id.uuidString as NSString)
                        }
                        .onDrop(
                            of: AppCoordinator.internalDropTypes,
                            delegate: SequenceStepDropDelegate(
                                targetID: step.id,
                                ui: ui,
                                coordinator: coordinator,
                                sequence: sequence,
                                onSyncHUD: onSyncHUD,
                                onExternalDrop: { providers, targetStepID in
                                    handleExternalDropProviders(providers, insertBefore: targetStepID)
                                }
                            )
                        )

                        if idx < sequence.steps.count - 1 {
                            verticalGapConnector(for: step)
                        }
                    }

                    if ui.isDropTargeted {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Drop to append as step \(sequence.count + 1)")
                                .font(.system(size: 10.5 * fontScale, weight: .medium))
                        }
                        .foregroundStyle(ColorTokens.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(ColorTokens.accent.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(ColorTokens.accent.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        )
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .padding(12)
                .background(ScrollViewPanBridge(axis: .vertical, showScrollbar: coordinator.showScrollbars))
            }
            .onChange(of: sequence.activeStepIndex) { _, newIdx in
                guard sequence.steps.indices.contains(newIdx) else { return }
                let targetID = sequence.steps[newIdx].id
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(targetID, anchor: newIdx == 0 ? .top : .center)
                }
            }
            .onChange(of: sequence.steps.count) { oldCount, newCount in
                guard newCount > oldCount, let lastID = sequence.steps.last?.id else { return }
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
            }
        }
    }

    private func verticalGapConnector(for step: SequenceStep) -> some View {
        let effectiveGap = sequence.effectiveDelimiter(for: step, frontmostBundleID: coordinator.activeForegroundBundleID)
        let isOverridden = step.gapDelimiterOverride != nil
        let isAppAdapted = !isOverridden && effectiveGap != sequence.delimiter
        let badgeText = isAppAdapted
            ? "\(effectiveGap.shortBadge(customString: sequence.customDelimiterString)) · Auto"
            : effectiveGap.shortBadge(customString: sequence.customDelimiterString)

        return HStack(spacing: 5) {
            Rectangle()
                .fill(ColorTokens.hairlineBorder)
                .frame(width: 1, height: 20)
                .padding(.leading, 17)

            if ui.isFormMapperMode {
                HStack(spacing: 3) {
                    ForEach([SequenceDelimiter.tab, .enter, .space, .none], id: \.self) { delim in
                        let isChosen = (effectiveGap == delim)
                        Button {
                            sequence.updateStep(id: step.id, gapDelimiterOverride: .some(delim))
                            HapticDetentEngine.scrubTick()
                        } label: {
                            Text(delim.shortBadge(customString: sequence.customDelimiterString))
                                .font(.system(size: 8.2 * fontScale, weight: isChosen ? .bold : .medium, design: .rounded))
                                .foregroundStyle(isChosen ? .white : ColorTokens.secondaryText)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(isChosen ? ColorTokens.accent : Color.primary.opacity(0.06))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .transition(.opacity)
            } else {
                Menu {
                    Button {
                        sequence.updateStep(id: step.id, gapDelimiterOverride: .some(nil))
                    } label: {
                        if !isOverridden { Label("Default (\(effectiveGap.displayName))", systemImage: "checkmark") }
                        else { Text("Default (\(effectiveGap.displayName))") }
                    }
                    Divider()
                    ForEach(SequenceDelimiter.allCases.filter { $0 != .custom }) { delim in
                        Button {
                            sequence.updateStep(id: step.id, gapDelimiterOverride: .some(delim))
                        } label: {
                            if step.gapDelimiterOverride == delim { Label(delim.displayName, systemImage: "checkmark") }
                            else { Text(delim.displayName) }
                        }
                    }
                } label: {
                    Text(badgeText)
                        .font(.system(size: 8.5 * fontScale, weight: .semibold, design: .rounded))
                        .foregroundStyle((isOverridden || isAppAdapted) ? ColorTokens.accent : ColorTokens.secondaryText.opacity(0.78))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background((isOverridden || isAppAdapted) ? ColorTokens.accent.opacity(0.12) : Color.primary.opacity(0.05))
                        .clipShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .labelStyle(.titleAndIcon)
                .fixedSize()
                .accessibilityLabel("Click to override separator after this step")
                .help("Click to override separator after this step")
                .transition(.opacity)
            }

            Spacer()
        }
        .frame(height: 22)
    }

    // MARK: - Sticky Bottom Action Footer

    private var footerActionBar: some View {
        HStack(spacing: 6) {
            if sequence.canStepBack {
                Button {
                    sequence.stepBack()
                    onSyncHUD()
                } label: {
                    Image(systemName: "backward.frame.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 24, height: 24)
                        .gentlemanHoverIcon(tint: ColorTokens.accent, diameter: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .accessibilityLabel("Step Back / Undo")
                .help("Step Back / Undo")
            }

            if !sequence.isEmpty {
                Button(action: onClear) {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(nsColor: .systemRed).opacity(0.85))
                        .frame(width: 24, height: 24)
                        .gentlemanHoverIcon(tint: Color(nsColor: .systemRed), diameter: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .accessibilityLabel("Clear Sequence")
                .help("Clear Sequence")
            }

            Spacer(minLength: 2)

            if ui.isFormMapperMode && !sequence.isEmpty && !sequence.isPaused {
                Button(action: onPasteAll) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9, weight: .semibold))
                        Text("Auto-Fill Form")
                    }
                }
                .nativeProminentCapsuleButton()
                .controlSize(.small)
                .help("Auto-Fill all \(sequence.count) mapped fields with their inline separators")
            } else {
                Button("Paste All", action: onPasteAll)
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                    .disabled(sequence.isEmpty || sequence.isPaused)

                if sequence.isPaused && !sequence.isEmpty {
                    Button {
                        sequence.isPaused = false
                        onSyncHUD()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 8.5))
                            Text("Resume")
                        }
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)
                    .accessibilityLabel("Resume Paste Sequence")
                    .help("Resume Paste Sequence")
                } else {
                    Button(action: onPasteNext) {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 8.5))
                            Text("Next")
                            if coordinator.showShortcutHints {
                                Text(nextShortcutHint)
                                    .font(.system(size: 9 * fontScale, weight: .semibold, design: .rounded))
                                    .opacity(0.85)
                            }
                        }
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)
                    .disabled(sequence.isEmpty)
                    .help(coordinator.showShortcutHints ? "Paste Next (\(nextShortcutHint))" : "Paste Next")
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
    }

    private func modeChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                action()
            }
        } label: {
            Text(title)
                .font(.system(size: 9.5 * fontScale, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .white : ColorTokens.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background {
                    if active {
                        Capsule()
                            .fill(ColorTokens.accent)
                            .matchedGeometryEffect(id: "SequenceModePill", in: sequenceModeNamespace)
                    }
                }
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func handleExternalDropProviders(_ providers: [NSItemProvider], insertBefore targetStepID: UUID?) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                    let url: URL? = if let u = data as? URL {
                        u
                    } else if let d = data as? Data {
                        URL(dataRepresentation: d, relativeTo: nil)
                    } else if let s = data as? String {
                        URL(string: s)
                    } else {
                        nil
                    }
                    guard let url else { return }
                    let clip = ClipItem(
                        contentHash: UUID().uuidString,
                        kind: .file,
                        title: url.lastPathComponent,
                        plainTextPreview: url.path,
                        fileURLStrings: [url.absoluteString]
                    )
                    Task { @MainActor in
                        let added: Bool = withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                            if let targetStepID {
                                return sequence.insert(clip, before: targetStepID)
                            } else {
                                return sequence.enqueue(clip)
                            }
                        }
                        if added {
                            ui.dropShimmerTrigger += 1
                            HapticDetentEngine.stampConfirm()
                            onSyncHUD()
                            coordinator.notifyTransientFeedback("Added file to Paste Sequence (\(sequence.count))")
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { data, _ in
                    let urlString: String? = if let u = data as? URL {
                        u.absoluteString
                    } else if let d = data as? Data, let u = URL(dataRepresentation: d, relativeTo: nil) {
                        u.absoluteString
                    } else if let s = data as? String {
                        s
                    } else {
                        nil
                    }
                    guard let urlString, !urlString.isEmpty else { return }
                    let clip = ClipItem(
                        contentHash: UUID().uuidString,
                        kind: .url,
                        plainTextPreview: urlString
                    )
                    Task { @MainActor in
                        let added: Bool = withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                            if let targetStepID {
                                return sequence.insert(clip, before: targetStepID)
                            } else {
                                return sequence.enqueue(clip)
                            }
                        }
                        if added {
                            ui.dropShimmerTrigger += 1
                            HapticDetentEngine.stampConfirm()
                            onSyncHUD()
                            coordinator.notifyTransientFeedback("Added link to Paste Sequence (\(sequence.count))")
                        } else {
                            coordinator.notifyTransientFeedback("Protected secrets cannot be added to Paste Sequence")
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                let typeID = provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                    ? UTType.utf8PlainText.identifier
                    : UTType.plainText.identifier
                provider.loadItem(forTypeIdentifier: typeID, options: nil) { data, _ in
                    let text: String? = if let s = data as? String {
                        s
                    } else if let d = data as? Data {
                        String(data: d, encoding: .utf8)
                    } else {
                        nil
                    }
                    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
                    let clip = ClipItem(
                        contentHash: UUID().uuidString,
                        kind: .plainText,
                        plainTextPreview: text
                    )
                    Task { @MainActor in
                        let added: Bool = withAnimation(ProMotionPhysics.morphFluid(reduceMotion: reduceMotion)) {
                            if let targetStepID {
                                return sequence.insert(clip, before: targetStepID)
                            } else {
                                return sequence.enqueue(clip)
                            }
                        }
                        if added {
                            ui.dropShimmerTrigger += 1
                            HapticDetentEngine.stampConfirm()
                            onSyncHUD()
                            coordinator.notifyTransientFeedback("Added text to Paste Sequence (\(sequence.count))")
                        } else {
                            coordinator.notifyTransientFeedback("Protected secrets cannot be added to Paste Sequence")
                        }
                    }
                }
            }
        }
        return handled
    }
}


