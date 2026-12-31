import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreModels
import DesignSystem
import PasteDispatch
import StorageEngine

/// Options menu, JSON import/export, save-preset bar, and inline step editor
/// for `PasteSequenceDrawerView`, extracted for single-responsibility clarity.
extension PasteSequenceDrawerView {

    var optionsMenu: some View {
        Menu {
            if !sequence.isEmpty {
                Button {
                    sequence.isPaused.toggle()
                    onSyncHUD()
                } label: {
                    Label(sequence.isPaused ? "Resume Sequence" : "Pause Sequence", systemImage: sequence.isPaused ? "play.fill" : "pause.fill")
                }
            }

            Menu("Order: \(sequence.orderMode.shortLabel)") {
                Button {
                    sequence.orderMode = .fifo
                    onSyncHUD()
                } label: {
                    if sequence.orderMode == .fifo { Label("First-In First-Out (1→N)", systemImage: "checkmark") }
                    else { Text("First-In First-Out (1→N)") }
                }
                Button {
                    sequence.orderMode = .lifo
                    onSyncHUD()
                } label: {
                    if sequence.orderMode == .lifo { Label("Last-In First-Out (N→1)", systemImage: "checkmark") }
                    else { Text("Last-In First-Out (N→1)") }
                }
            }

            Divider()

            Menu("Presets & Recent Runs") {
                Button {
                    ui.beginFormFill()
                } label: {
                    Label("New Form-Fill Sequence…", systemImage: "rectangle.and.pencil.and.ellipsis")
                }
                if !sequence.isEmpty {
                    Button {
                        ui.presetNameDraft = ""
                        ui.isSavingPreset = true
                    } label: {
                        Label("Save Current Sequence…", systemImage: "square.and.arrow.down")
                    }
                }
                Divider()
                if !sequence.savedPresets.isEmpty {
                    ForEach(sequence.savedPresets) { preset in
                        Menu {
                            Button {
                                sequence.loadPreset(preset)
                                onSyncHUD()
                                coordinator.notifyTransientFeedback("Loaded \"\(preset.name)\" (\(preset.steps.count) steps)")
                            } label: { Label("Load & Run", systemImage: "play.fill") }
                            Button(role: .destructive) {
                                let ok = coordinator.confirmDestructiveAlert(
                                    title: "Delete Preset \"\(preset.name)\"?",
                                    message: "This preset has \(preset.steps.count) \(preset.steps.count == 1 ? "step" : "steps"). You can restore it immediately via Undo Delete Preset.",
                                    confirmTitle: "Delete Preset"
                                )
                                guard ok else { return }
                                sequence.deletePreset(id: preset.id)
                                coordinator.notifyTransientFeedback("Deleted Preset \"\(preset.name)\"")
                            } label: { Label("Delete Preset…", systemImage: "trash") }
                        } label: { Label("\(preset.name) (\(preset.steps.count))", systemImage: preset.symbolName) }
                    }
                    Divider()
                }
                if sequence.canUndoPresetDelete, let deleted = sequence.lastDeletedPreset {
                    Button {
                        if let restored = sequence.undoLastPresetDelete() {
                            coordinator.notifyTransientFeedback("Restored Preset \"\(restored.name)\"")
                        }
                    } label: {
                        Label("Undo Delete \"\(deleted.name)\"", systemImage: "arrow.uturn.backward")
                    }
                    Divider()
                }
                if !sequence.recentRuns.isEmpty {
                    ForEach(Array(sequence.recentRuns.enumerated()), id: \.offset) { idx, run in
                        Button {
                            sequence.restoreRecentRun(at: idx)
                            onSyncHUD()
                            coordinator.notifyTransientFeedback("Restored recent run (\(run.count) steps)")
                        } label: {
                            let label = run.first?.displayPreview.prefix(22) ?? "Sequence"
                            Label("\(label)… (\(run.count) steps)", systemImage: "clock.arrow.circlepath")
                        }
                    }
                    Divider()
                }
                Button { exportPresetsJSON() } label: { Label("Export Presets (JSON)…", systemImage: "arrow.up.doc") }
                    .disabled(sequence.savedPresets.isEmpty)
                Button { importPresetsJSON() } label: { Label("Import Presets (JSON)…", systemImage: "arrow.down.doc") }
            }

            if !sequence.isEmpty {
                Menu {
                    ForEach(SequenceBundleFormat.allCases) { fmt in
                        Button { onPasteBundle(fmt) } label: { Text(fmt.displayName) }
                    }
                } label: {
                    Label("Paste Entire Sequence as…", systemImage: "doc.on.clipboard")
                }
            }

            Divider()

            Toggle("Always Plain Text", isOn: Binding(
                get: { sequence.alwaysPlainText },
                set: { sequence.alwaysPlainText = $0 }
            ))
            Toggle("App-Aware Delimiter", isOn: Binding(
                get: { sequence.appAwareDelimiterEnabled },
                set: { sequence.appAwareDelimiterEnabled = $0 }
            ))
            Toggle("Auto-Dim Floating HUD", isOn: Binding(
                get: { sequence.autoDimHUD },
                set: { sequence.autoDimHUD = $0; onSyncHUD() }
            ))
            Toggle("Completion Sound Cue", isOn: Binding(
                get: { sequence.playCompletionCue },
                set: { sequence.playCompletionCue = $0 }
            ))

            Divider()

            Menu {
                ForEach(SequencePace.allCases) { p in
                    Button { sequence.pace = p } label: {
                        if sequence.pace == p { Label(p.displayName, systemImage: "checkmark") }
                        else { Text(p.displayName) }
                    }
                }
            } label: {
                Label("Paste All Pace", systemImage: "gauge.with.dots.needle.50percent")
            }
            Menu {
                ForEach(SequenceHUDPosition.allCases) { pos in
                    Button { sequence.hudPosition = pos; onSyncHUD() } label: {
                        if sequence.hudPosition == pos { Label(pos.displayName, systemImage: "checkmark") }
                        else { Text(pos.displayName) }
                    }
                }
            } label: {
                Label("Floating HUD Position", systemImage: "rectangle.inset.filled")
            }
            Menu {
                ForEach(SequenceHUDDensity.allCases) { den in
                    Button { sequence.hudDensity = den; onSyncHUD() } label: {
                        if sequence.hudDensity == den { Label(den.displayName, systemImage: "checkmark") }
                        else { Text(den.displayName) }
                    }
                }
            } label: {
                Label("Floating HUD Density", systemImage: "slider.horizontal.3")
            }
            Menu {
                ForEach([(0, "Off"), (15, "15 Minutes"), (30, "30 Minutes"), (60, "1 Hour")], id: \.0) { mins, title in
                    Button { sequence.autoClearIdleMinutes = mins } label: {
                        if sequence.autoClearIdleMinutes == mins { Label(title, systemImage: "checkmark") }
                        else { Text(title) }
                    }
                }
            } label: {
                Label("Auto-Clear After Idle", systemImage: "timer")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 12.5))
                .foregroundStyle(sequence.isPaused ? ColorTokens.sensitiveWarning : ColorTokens.secondaryText)
                .frame(width: 22, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .labelStyle(.titleAndIcon)
        .fixedSize()
        .accessibilityLabel("Paste Sequence Options")
        .accessibilityHint("Opens sequence order, presets, delimiter, pace, and floating HUD settings.")
        .help("Sequence Options & Formatted Bundle Paste")
    }

    var savePresetBar: some View {
        let saveAction = {
            let trimmed = ui.presetNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            sequence.saveCurrentAsPreset(name: trimmed)
            ui.isSavingPreset = false
            coordinator.notifyTransientFeedback("Saved Sequence Preset \"\(trimmed)\"")
        }
        return VStack(alignment: .leading, spacing: 7) {
            TextField("Preset name…", text: Binding(
                get: { ui.presetNameDraft },
                set: { ui.presetNameDraft = $0 }
            ))
            .textFieldStyle(.plain)
            .font(BilingualFontEngine.font(for: ui.presetNameDraft, size: 11.5 * fontScale))
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.75))
            .onSubmit { saveAction() }
            HStack(spacing: 6) {
                Spacer()
                Button("Cancel") { ui.isSavingPreset = false }
                    .nativeGlassCapsuleButton()
                    .controlSize(.mini)
                Button("Save") { saveAction() }
                    .nativeProminentCapsuleButton()
                    .controlSize(.mini)
                    .disabled(ui.presetNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.7))
    }

    var formFillCreatorBar: some View {
        let hasValidFields = ui.formFillFields.contains { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let canSave = !ui.formFillNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && hasValidFields
        let saveAction = {
            guard let created = sequence.createFormFillPreset(
                name: ui.formFillNameDraft,
                symbolName: ui.formFillSymbol,
                fields: ui.formFillFields,
                delimiter: ui.formFillDelimiter,
                alwaysPlainText: ui.formFillPlainText,
                loadImmediately: true
            ) else {
                coordinator.notifyTransientFeedback("Add a template name and at least one non-secret field")
                return
            }
            ui.isCreatingFormFill = false
            ui.isFormMapperMode = true
            onSyncHUD()
            coordinator.notifyTransientFeedback("Saved & loaded \"\(created.name)\" (\(created.steps.count) fields)")
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("Form-Fill Sequence", systemImage: "rectangle.and.pencil.and.ellipsis")
                    .font(.system(size: 11 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                Spacer(minLength: 4)
                ForEach(FormFillStarterBlueprint.allCases) { bp in
                    Button {
                        ui.beginFormFill(blueprint: bp)
                    } label: {
                        Text(bp == .contactRegistration ? "Contact" : "Status")
                            .font(.system(size: 9 * fontScale, weight: .medium))
                            .foregroundStyle(ColorTokens.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(ColorTokens.accent.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Load \(bp.displayName) starter blueprint")
                }
            }

            TextField("Template name (e.g. Work Registration)…", text: Binding(
                get: { ui.formFillNameDraft },
                set: { ui.formFillNameDraft = $0 }
            ))
            .textFieldStyle(.plain)
            .font(BilingualFontEngine.font(for: ui.formFillNameDraft, size: 11.5 * fontScale, weight: .medium))
            .environment(\.layoutDirection, BilingualFontEngine.prefersRightToLeft(ui.formFillNameDraft) ? .rightToLeft : .leftToRight)
            .padding(.horizontal, 9)
            .frame(height: 27)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(colorSchemeContrast == .increased ? Color.primary.opacity(0.42) : ColorTokens.hairlineBorder, lineWidth: colorSchemeContrast == .increased ? 1.1 : 0.75))
            .onSubmit { if canSave { saveAction() } }
            .accessibilityLabel("Form-Fill template name")

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 5) {
                    ForEach(Array(ui.formFillFields.enumerated()), id: \.element.id) { idx, field in
                        HStack(spacing: 5) {
                            TextField("Label", text: Binding(
                                get: { ui.formFillFields.indices.contains(idx) ? ui.formFillFields[idx].label : "" },
                                set: { if ui.formFillFields.indices.contains(idx) { ui.formFillFields[idx].label = $0 } }
                            ))
                            .textFieldStyle(.plain)
                            .font(BilingualFontEngine.font(for: field.label, size: 10 * fontScale, weight: .medium))
                            .environment(\.layoutDirection, BilingualFontEngine.prefersRightToLeft(field.label) ? .rightToLeft : .leftToRight)
                            .frame(width: 72)
                            .padding(.horizontal, 6)
                            .frame(height: 24)
                            .background(Color.primary.opacity(0.055))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .accessibilityLabel("Field \(idx + 1) label")

                            TextField("Value…", text: Binding(
                                get: { ui.formFillFields.indices.contains(idx) ? ui.formFillFields[idx].value : "" },
                                set: { if ui.formFillFields.indices.contains(idx) { ui.formFillFields[idx].value = $0 } }
                            ))
                            .textFieldStyle(.plain)
                            .font(BilingualFontEngine.font(for: field.value, size: 10.5 * fontScale))
                            .environment(\.layoutDirection, BilingualFontEngine.prefersRightToLeft(field.value) ? .rightToLeft : .leftToRight)
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .background(Color.primary.opacity(0.065))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .onSubmit { if canSave { saveAction() } }
                            .accessibilityLabel("Field \(idx + 1) value")

                            if ui.formFillFields.count > 1 {
                                Button {
                                    if ui.formFillFields.indices.contains(idx) {
                                        ui.formFillFields.remove(at: idx)
                                    }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(ColorTokens.secondaryText.opacity(0.75))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove field \(idx + 1)")
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 118)

            HStack(spacing: 6) {
                Button {
                    let nextNum = ui.formFillFields.count + 1
                    ui.formFillFields.append(FormFillFieldDraft(label: "Field \(nextNum)", value: ""))
                } label: {
                    Label("Add Field", systemImage: "plus")
                        .font(.system(size: 9.5 * fontScale, weight: .medium))
                }
                .nativeGlassCapsuleButton()
                .controlSize(.mini)

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    ForEach([SequenceDelimiter.tab, .enter, .space], id: \.self) { delim in
                        let active = (ui.formFillDelimiter == delim)
                        Button {
                            ui.formFillDelimiter = delim
                        } label: {
                            Text(delim.shortBadge())
                                .font(.system(size: 8.5 * fontScale, weight: active ? .bold : .medium, design: .rounded))
                                .foregroundStyle(active ? .white : ColorTokens.secondaryText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(active ? ColorTokens.accent : Color.primary.opacity(0.06))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Separator \(delim.displayName)")
                    }
                }
            }

            HStack(spacing: 6) {
                Toggle("Plain Text", isOn: Binding(
                    get: { ui.formFillPlainText },
                    set: { ui.formFillPlainText = $0 }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 9.5 * fontScale))
                .foregroundStyle(ColorTokens.secondaryText)

                Spacer()

                Button("Cancel") { ui.isCreatingFormFill = false }
                    .nativeGlassCapsuleButton()
                    .controlSize(.mini)
                Button("Save & Load") { saveAction() }
                    .nativeProminentCapsuleButton()
                    .controlSize(.mini)
                    .disabled(!canSave)
            }
        }
        .padding(9)
        .background(ColorTokens.accent.opacity(colorSchemeContrast == .increased ? 0.11 : 0.055))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(ColorTokens.accent.opacity(colorSchemeContrast == .increased ? 0.55 : 0.22), lineWidth: colorSchemeContrast == .increased ? 1.2 : 0.75))
        .accessibilityElement(children: .contain)
    }

    func inlineStepEditor(for step: SequenceStep) -> some View {
        let saveAction = {
            sequence.updateStep(
                id: step.id,
                customLabel: ui.editLabelDraft,
                overrideText: step.clipItem != nil ? ui.editTextDraft : nil
            )
            ui.editingStepID = nil
            onSyncHUD()
        }
        return VStack(alignment: .leading, spacing: 7) {
            TextField("Step Label (optional)", text: Binding(
                get: { ui.editLabelDraft },
                set: { ui.editLabelDraft = $0 }
            ))
            .textFieldStyle(.plain)
            .font(BilingualFontEngine.font(for: ui.editLabelDraft, size: 11.5 * fontScale))
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.75))
            .onSubmit { saveAction() }

            if step.clipItem != nil {
                TextField("Step Text Override", text: Binding(
                    get: { ui.editTextDraft },
                    set: { ui.editTextDraft = $0 }
                ))
                .textFieldStyle(.plain)
                .font(BilingualFontEngine.font(for: ui.editTextDraft, size: 11.5 * fontScale))
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.75))
                .onSubmit { saveAction() }
            }

            HStack(spacing: 6) {
                Spacer()
                Button("Cancel") { ui.editingStepID = nil }
                    .nativeGlassCapsuleButton()
                    .controlSize(.mini)
                Button("Save") { saveAction() }
                    .nativeProminentCapsuleButton()
                    .controlSize(.mini)
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.7))
    }

    func exportPresetsJSON() {
        guard let data = sequence.exportPresetsJSON() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "PasteArc-Sequences.json"
        if ModalPresentationHelper.runSavePanel(panel) == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: [.atomic])
                coordinator.notifyTransientFeedback("Exported \(sequence.savedPresets.count) Sequence Presets")
            } catch {
                Task { await LocalDiagnosticLogger.shared.log("Sequence", "Failed to export presets JSON: \(error.localizedDescription)") }
                coordinator.notifyTransientFeedback("Failed to export Sequence Presets: \(error.localizedDescription)")
            }
        }
    }

    func importPresetsJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        if ModalPresentationHelper.runOpenPanel(panel) == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            let count = sequence.importPresetsJSON(from: data)
            coordinator.notifyTransientFeedback(count > 0 ? "Imported \(count) Sequence Presets" : "No new presets found in file")
        }
    }
}
