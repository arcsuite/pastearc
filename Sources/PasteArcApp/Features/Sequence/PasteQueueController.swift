import AppKit
import CoreGraphics
import Foundation
import Observation
import AppCore
import CoreModels
import ContentIntelligence
import PrivacyShield
import StorageEngine

public extension SequenceStep {
    var transform: TextTransformation? {
        get { transformRawValue.flatMap(TextTransformation.init(rawValue:)) }
        set { transformRawValue = newValue?.rawValue }
    }
}

/// Flagship state controller for **Paste Sequence**:
/// Supports Record Mode, Pause/Resume, FIFO/LIFO ordering, Consume vs Keep/Loop, Action Steps,
/// per-step labels/overrides/transforms, per-gap & custom delimiters, Smart Split (lines/CSV/TSV),
/// Saved Sequence Presets + JSON Export/Import, Recent Runs, Step-Back Undo, Smart Copy-Burst Detection,
/// App-Aware Delimiters, Pace control, HUD customization, Auto-Clear Idle, and full disk persistence.
@MainActor
@Observable
public final class PasteSequenceController {
    public private(set) var steps: [SequenceStep] = []
    private var isSuppressingSettingsPersistence: Bool = false
    public var delimiter: SequenceDelimiter = .tab { didSet { persistSettings() } }
    public var customDelimiterString: String = " | " { didSet { persistSettings() } }
    public var removeAfterPaste: Bool = true {
        didSet {
            if removeAfterPaste {
                currentIndex = 0
            } else {
                currentIndex = (orderMode == .fifo) ? 0 : max(0, steps.count - 1)
            }
            persistSettings()
        }
    }
    public var orderMode: SequenceOrderMode = .fifo {
        didSet {
            if !removeAfterPaste && !steps.isEmpty {
                currentIndex = (orderMode == .fifo) ? 0 : (steps.count - 1)
            }
            persistSettings()
        }
    }
    public var pace: SequencePace = .balanced { didSet { persistSettings() } }
    public var alwaysPlainText: Bool = false { didSet { persistSettings() } }
    public var appAwareDelimiterEnabled: Bool = true { didSet { persistSettings() } }
    public var autoClearIdleMinutes: Int = 0 { didSet { persistSettings() } }
    public var hudPosition: SequenceHUDPosition = .topCenter { didSet { persistSettings() } }
    public var hudDensity: SequenceHUDDensity = .standard { didSet { persistSettings() } }
    public var autoDimHUD: Bool = true { didSet { persistSettings() } }
    public var playCompletionCue: Bool = true { didSet { persistSettings() } }

    public var isRecording: Bool = false
    public var isPaused: Bool = false
    public var isDrawerExpanded: Bool = false {
        didSet { if oldValue != isDrawerExpanded { onDrawerExpandedChanged?() } }
    }
    public var onDrawerExpandedChanged: (() -> Void)?
    public var onCompletionFinished: (() -> Void)?
    public var isEditingInlineText: Bool = false
    public var justCompleted: Bool = false
    public var stepDetentTrigger: Int = 0

    /// Active step pointer used in Keep/Loop mode.
    public private(set) var currentIndex: Int = 0
    /// Total steps in the current run (used for the Liquid Progress Rim in Consume mode).
    public private(set) var initialRunCount: Int = 0
    /// Undo stack of recently consumed/skipped steps so Step Back works even in Consume mode.
    public private(set) var consumedHistory: [SequenceStep] = []

    /// Persisted Saved Sequence Recipes & Recent Runs.
    public private(set) var savedPresets: [SavedSequencePreset] = []
    public private(set) var recentRuns: [[SequenceStep]] = []
    /// Single-step undo buffers for accidental sequence clears and preset deletions.
    public private(set) var lastClearedSteps: [SequenceStep] = []
    public private(set) var lastDeletedPreset: SavedSequencePreset? = nil

    /// Smart Copy-Burst Detection: suggests starting a Paste Sequence when 3+ clips are copied within 25s.
    public private(set) var burstSuggestedItems: [ClipItem] = []
    private var recentCopyRecords: [(item: ClipItem, at: Date)] = []
    private var lastActivityAt: Date = Date()
    private var completionResetTask: Task<Void, Never>?
    private let secretDetector = SecretPatternDetector()
    private let diskWriteQueue = PersistenceWriteQueue()

    public func containsSensitiveText(_ text: String?) -> Bool {
        isSensitiveText(text)
    }

    private func isSensitiveText(_ text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        return secretDetector.detectSecretReason(in: text) != nil
    }

    private func isSensitiveClip(_ item: ClipItem) -> Bool {
        if item.sensitivity == .sensitiveSecret { return true }
        return isSensitiveText(item.plainTextPreview)
    }

    private func isSensitiveStep(_ step: SequenceStep) -> Bool {
        if let clip = step.clipItem, isSensitiveClip(clip) { return true }
        if isSensitiveText(step.overrideText) { return true }
        return false
    }

    private func sanitizedSteps(_ rawSteps: [SequenceStep]) -> [SequenceStep] {
        rawSteps.filter { !isSensitiveStep($0) }
    }

    private func sanitizedPresets(_ rawPresets: [SavedSequencePreset]) -> [SavedSequencePreset] {
        rawPresets.compactMap { preset in
            let safeSteps = sanitizedSteps(preset.steps)
            guard !safeSteps.isEmpty else { return nil }
            var clean = preset
            clean.steps = safeSteps
            return clean
        }
    }

    public init() {
        loadPersistedState()
    }

    // MARK: - Derived Properties

    /// Backwards-compatible clip list accessor.
    public var items: [ClipItem] {
        steps.compactMap(\.clipItem)
    }

    public var isEmpty: Bool { steps.isEmpty }
    public var count: Int { steps.count }
    public var canStepBack: Bool { !consumedHistory.isEmpty || (!removeAfterPaste && steps.count > 1) }
    public var canUndoClear: Bool { !lastClearedSteps.isEmpty }
    public var canUndoPresetDelete: Bool { lastDeletedPreset != nil }

    public var activeStepIndex: Int {
        guard !steps.isEmpty else { return 0 }
        if removeAfterPaste {
            return orderMode == .fifo ? 0 : (steps.count - 1)
        }
        return min(max(currentIndex, 0), steps.count - 1)
    }

    public var activeStepNumber: Int {
        guard !steps.isEmpty else { return 0 }
        return activeStepIndex + 1
    }

    public var nextStep: SequenceStep? {
        guard !steps.isEmpty else { return nil }
        return steps[activeStepIndex]
    }

    /// 0.0 ... 1.0 completion fraction for the floating HUD Liquid Progress Rim.
    public var progressFraction: Double {
        if justCompleted { return 1.0 }
        guard !steps.isEmpty else { return 0.0 }
        if removeAfterPaste {
            let total = max(initialRunCount, steps.count)
            guard total > 0 else { return 0.0 }
            let completed = max(0, total - steps.count)
            return min(1.0, Double(completed) / Double(total))
        } else {
            return Double(activeStepIndex + 1) / Double(steps.count)
        }
    }

    // MARK: - App-Aware Delimiter & Pace Resolution

    public func effectiveDelimiter(for step: SequenceStep?, frontmostBundleID: String?) -> SequenceDelimiter {
        if let override = step?.gapDelimiterOverride {
            return override
        }
        if appAwareDelimiterEnabled, delimiter == .tab, let bid = frontmostBundleID?.lowercased() {
            if bid.contains("notes") || bid.contains("pages") || bid.contains("word") || bid.contains("textedit") {
                return .enter
            }
            if bid.contains("terminal") || bid.contains("iterm") || bid.contains("warp") {
                return .space
            }
        }
        return delimiter
    }

    public func effectiveStepDelayMs(frontmostBundleID: String?) -> Int {
        let base = pace.stepDelayMs
        guard let bid = frontmostBundleID?.lowercased() else { return base }
        // Automatically add gentle safety margin for heavy Electron/browser/spreadsheet apps
        if bid.contains("chrome") || bid.contains("electron") || bid.contains("excel") || bid.contains("slack") || bid.contains("notion") {
            return max(base, 110)
        }
        return base
    }

    // MARK: - Enqueue, Record Mode, Smart Split & Copy-Burst Detection

    @discardableResult
    public func enqueue(_ item: ClipItem) -> Bool {
        guard !isSensitiveClip(item) else { return false }
        touchActivity()
        steps.append(SequenceStep(clip: item))
        initialRunCount = max(initialRunCount, steps.count)
        justCompleted = false
        persistActiveSteps()
        return true
    }

    @discardableResult
    public func insert(_ item: ClipItem, before targetStepID: UUID) -> Bool {
        guard !isSensitiveClip(item) else { return false }
        touchActivity()
        if let targetIdx = steps.firstIndex(where: { $0.id == targetStepID }) {
            steps.insert(SequenceStep(clip: item), at: targetIdx)
            if !removeAfterPaste && targetIdx <= currentIndex {
                currentIndex = min(currentIndex + 1, steps.count - 1)
            }
        } else {
            steps.append(SequenceStep(clip: item))
        }
        initialRunCount = max(initialRunCount, steps.count)
        justCompleted = false
        persistActiveSteps()
        return true
    }

    @discardableResult
    public func insertAll(_ newItems: [ClipItem], before targetStepID: UUID) -> Int {
        let eligible = newItems.filter { !isSensitiveClip($0) }
        guard !eligible.isEmpty else { return 0 }
        touchActivity()
        let newSteps = eligible.map { SequenceStep(clip: $0) }
        if let targetIdx = steps.firstIndex(where: { $0.id == targetStepID }) {
            steps.insert(contentsOf: newSteps, at: targetIdx)
            if !removeAfterPaste && targetIdx <= currentIndex {
                currentIndex = min(currentIndex + newSteps.count, steps.count - 1)
            }
        } else {
            steps.append(contentsOf: newSteps)
        }
        initialRunCount = max(initialRunCount, steps.count)
        justCompleted = false
        persistActiveSteps()
        return eligible.count
    }

    @discardableResult
    public func enqueueAll(_ newItems: [ClipItem]) -> Int {
        let eligible = newItems.filter { !isSensitiveClip($0) }
        guard !eligible.isEmpty else { return 0 }
        touchActivity()
        var added = 0
        for item in eligible {
            if !steps.contains(where: { $0.clipItem?.id == item.id }) {
                steps.append(SequenceStep(clip: item))
                added += 1
            }
        }
        guard added > 0 else { return 0 }
        initialRunCount = max(initialRunCount, steps.count)
        justCompleted = false
        persistActiveSteps()
        return added
    }

    public func appendActionStep(_ action: SequenceActionStep) {
        touchActivity()
        steps.append(SequenceStep(action: action))
        initialRunCount = max(initialRunCount, steps.count)
        justCompleted = false
        persistActiveSteps()
    }

    @discardableResult
    public func smartSplitAndEnqueue(text: String, sourceAppName: String? = nil) -> Int {
        guard !isSensitiveText(text) else { return 0 }
        let generated = sanitizedSteps(SequenceSmartSplitter.split(text: text, sourceAppName: sourceAppName))
        guard !generated.isEmpty else { return 0 }
        touchActivity()
        steps.append(contentsOf: generated)
        initialRunCount = max(initialRunCount, steps.count)
        justCompleted = false
        persistActiveSteps()
        return generated.count
    }

    /// Called by AppCoordinator whenever a new clip is captured from macOS clipboard.
    public func observeNewlyCapturedClip(_ item: ClipItem) {
        checkIdleAutoClear()
        if isRecording && !isPaused {
            enqueue(item)
            burstSuggestedItems.removeAll()
            return
        }
        // Smart Copy-Burst Detection (3+ clips within 25 seconds while Sequence is empty)
        let now = Date()
        recentCopyRecords.append((item, now))
        recentCopyRecords.removeAll { now.timeIntervalSince($0.at) > 25.0 }
        if steps.isEmpty && recentCopyRecords.count >= 3 {
            burstSuggestedItems = recentCopyRecords.map(\.item)
        }
    }

    public func acceptCopyBurstSuggestion() {
        guard !burstSuggestedItems.isEmpty else { return }
        enqueueAll(burstSuggestedItems)
        burstSuggestedItems.removeAll()
        recentCopyRecords.removeAll()
        isDrawerExpanded = true
    }

    public func dismissCopyBurstSuggestion() {
        burstSuggestedItems.removeAll()
        recentCopyRecords.removeAll()
    }

    // MARK: - Step Execution, Skip, Step Back & Completion

    public func dequeueNextStep() -> SequenceStep? {
        checkIdleAutoClear()
        guard !steps.isEmpty, !isPaused else { return nil }
        touchActivity()
        stepDetentTrigger += 1

        if removeAfterPaste {
            if consumedHistory.isEmpty && steps.count >= 2 {
                recordRecentRun(steps)
            }
            let idx = (orderMode == .fifo) ? 0 : (steps.count - 1)
            let step = steps.remove(at: idx)
            consumedHistory.append(step)
            if consumedHistory.count > 30 { consumedHistory.removeFirst() }
            if steps.isEmpty {
                triggerQuietCompletion()
            }
            persistActiveSteps()
            return step
        } else {
            let idx = activeStepIndex
            let step = steps[idx]
            if orderMode == .fifo {
                currentIndex = (idx + 1) % steps.count
            } else {
                currentIndex = (idx - 1 + steps.count) % steps.count
            }
            persistActiveSteps()
            return step
        }
    }

    /// Consumes a specific step after it has been pasted during `pasteAllInSequence`,
    /// preserving any remaining steps if the user cancels mid-sequence with Escape.
    public func consumeStepAfterPaste(id: UUID, runSnapshot: [SequenceStep]? = nil) {
        if let snapshot = runSnapshot, consumedHistory.isEmpty, snapshot.count >= 2 {
            recordRecentRun(snapshot)
        }
        guard let idx = steps.firstIndex(where: { $0.id == id }) else { return }
        touchActivity()
        let consumed = steps.remove(at: idx)
        consumedHistory.append(consumed)
        if consumedHistory.count > 30 { consumedHistory.removeFirst() }
        clampIndex()
        persistActiveSteps()
    }

    public func skipNext() {
        guard !steps.isEmpty else { return }
        touchActivity()
        if removeAfterPaste {
            let idx = (orderMode == .fifo) ? 0 : (steps.count - 1)
            let skipped = steps.remove(at: idx)
            consumedHistory.append(skipped)
            if steps.isEmpty { triggerQuietCompletion() }
        } else {
            let idx = activeStepIndex
            currentIndex = (orderMode == .fifo)
                ? (idx + 1) % steps.count
                : (idx - 1 + steps.count) % steps.count
        }
        persistActiveSteps()
    }

    public func stepBack() {
        touchActivity()
        if removeAfterPaste {
            guard let prev = consumedHistory.popLast() else { return }
            if orderMode == .fifo {
                steps.insert(prev, at: 0)
            } else {
                steps.append(prev)
            }
            justCompleted = false
        } else if !steps.isEmpty {
            currentIndex = (orderMode == .fifo)
                ? (currentIndex - 1 + steps.count) % steps.count
                : (currentIndex + 1) % steps.count
        }
        persistActiveSteps()
    }

    public func jumpToStep(at index: Int) {
        guard steps.indices.contains(index) else { return }
        touchActivity()
        if removeAfterPaste {
            let chosen = steps.remove(at: index)
            if orderMode == .fifo {
                steps.insert(chosen, at: 0)
            } else {
                steps.append(chosen)
            }
        } else {
            currentIndex = index
        }
        persistActiveSteps()
    }

    public func triggerQuietCompletion() {
        completionResetTask?.cancel()
        justCompleted = true
        isRecording = false
        completionResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            self?.justCompleted = false
            self?.onCompletionFinished?()
        }
    }

    // MARK: - Step Editing, Per-Step Transforms & Reordering

    public func updateStep(
        id: UUID,
        customLabel: String? = nil,
        overrideText: String? = nil,
        transform: TextTransformation?? = nil,
        forcePlainText: Bool? = nil,
        gapDelimiterOverride: SequenceDelimiter?? = nil
    ) {
        guard let idx = steps.firstIndex(where: { $0.id == id }) else { return }
        if let customLabel {
            let t = customLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            steps[idx].customLabel = t.isEmpty ? nil : t
        }
        if let overrideText, !isSensitiveText(overrideText) {
            steps[idx].overrideText = overrideText
        }
        if let transform {
            steps[idx].transform = transform
        }
        if let forcePlainText {
            steps[idx].forcePlainText = forcePlainText
        }
        if let gapDelimiterOverride {
            steps[idx].gapDelimiterOverride = gapDelimiterOverride
        }
        persistActiveSteps()
    }

    public func remove(id: UUID) {
        steps.removeAll { $0.id == id }
        if steps.isEmpty {
            initialRunCount = 0
            isPaused = false
        } else if consumedHistory.isEmpty {
            initialRunCount = steps.count
        }
        clampIndex()
        persistActiveSteps()
    }

    public func removeClip(id: UUID, purgeHistory: Bool = false, purgePresets: Bool = false) {
        steps.removeAll { $0.id == id || $0.clipItem?.id == id }
        consumedHistory.removeAll { $0.id == id || $0.clipItem?.id == id }
        if steps.isEmpty {
            initialRunCount = 0
            isPaused = false
        } else if consumedHistory.isEmpty {
            initialRunCount = steps.count
        }
        clampIndex()
        persistActiveSteps()

        var presetsDirty = false
        if purgeHistory {
            lastClearedSteps.removeAll { $0.id == id || $0.clipItem?.id == id }
            let updatedRuns: [[SequenceStep]] = recentRuns.compactMap { run in
                let filtered = run.filter { $0.id != id && $0.clipItem?.id != id }
                return filtered.isEmpty ? nil : filtered
            }
            if updatedRuns.count != recentRuns.count || zip(updatedRuns, recentRuns).contains(where: { $0.count != $1.count }) {
                recentRuns = updatedRuns
                presetsDirty = true
            }
        }
        if purgePresets {
            let updatedPresets: [SavedSequencePreset] = savedPresets.compactMap { preset in
                let filtered = preset.steps.filter { $0.id != id && $0.clipItem?.id != id }
                guard !filtered.isEmpty else { return nil }
                var copy = preset
                copy.steps = filtered
                return copy
            }
            if updatedPresets.count != savedPresets.count || zip(updatedPresets, savedPresets).contains(where: { $0.steps.count != $1.steps.count }) {
                savedPresets = updatedPresets
                presetsDirty = true
            }
            if var deletedPreset = lastDeletedPreset {
                let filtered = deletedPreset.steps.filter { $0.id != id && $0.clipItem?.id != id }
                if filtered.isEmpty {
                    lastDeletedPreset = nil
                } else {
                    deletedPreset.steps = filtered
                    lastDeletedPreset = deletedPreset
                }
            }
        }
        if presetsDirty {
            persistPresets()
        }
    }

    /// Live-syncs any active Sequence step referencing `updated` after Quick Edit in the main clipboard.
    public func syncUpdatedClip(_ updated: ClipItem) {
        var changed = false
        for idx in steps.indices where steps[idx].clipItem?.id == updated.id {
            steps[idx].kind = .clip(updated)
            changed = true
        }
        if changed {
            persistActiveSteps()
        }
    }

    /// Returns every content-addressed blob reference currently referenced by active steps, presets, or recent runs
    /// so orphan blob sweeps never break saved image Sequence recipes.
    public func referencedBlobReferences() -> Set<String> {
        var refs = Set<String>()
        for step in steps {
            if let ref = step.clipItem?.blobReference { refs.insert(ref) }
        }
        for preset in savedPresets {
            for step in preset.steps {
                if let ref = step.clipItem?.blobReference { refs.insert(ref) }
            }
        }
        for run in recentRuns {
            for step in run {
                if let ref = step.clipItem?.blobReference { refs.insert(ref) }
            }
        }
        return refs
    }

    public func move(fromOffsets: IndexSet, toOffset: Int) {
        steps.move(fromOffsets: fromOffsets, toOffset: toOffset)
        clampIndex()
        persistActiveSteps()
    }

    public func reorder(draggedID: UUID, before targetID: UUID) {
        guard draggedID != targetID,
              let fromIdx = steps.firstIndex(where: { $0.id == draggedID }),
              let toIdx = steps.firstIndex(where: { $0.id == targetID }) else { return }
        let moved = steps.remove(at: fromIdx)
        steps.insert(moved, at: toIdx)
        clampIndex()
        persistActiveSteps()
    }

    public func clear(recordHistory: Bool = true, closeDrawer: Bool = true) {
        completionResetTask?.cancel()
        completionResetTask = nil
        justCompleted = false
        if !steps.isEmpty {
            lastClearedSteps = steps
        }
        if recordHistory && steps.count >= 2 {
            recordRecentRun(steps)
        }
        steps.removeAll()
        consumedHistory.removeAll()
        currentIndex = 0
        initialRunCount = 0
        isRecording = false
        isPaused = false
        if closeDrawer {
            isDrawerExpanded = false
        }
        persistActiveSteps()
    }

    /// Restores the steps from the most recent `clear()` call.
    @discardableResult
    public func undoLastClear() -> Bool {
        let restored = sanitizedSteps(lastClearedSteps)
        guard !restored.isEmpty else { return false }
        lastClearedSteps.removeAll()
        touchActivity()
        steps = restored
        currentIndex = (!removeAfterPaste && orderMode == .lifo) ? max(0, steps.count - 1) : 0
        initialRunCount = steps.count
        consumedHistory.removeAll()
        isPaused = false
        justCompleted = false
        persistActiveSteps()
        return true
    }

    /// Clears all in-memory Sequence state WITHOUT writing new JSON files and awaits any pending
    /// background disk writes so Factory Reset never races with detached persistence tasks.
    public func clearAndDrainForReset() async {
        completionResetTask?.cancel()
        completionResetTask = nil
        justCompleted = false
        steps.removeAll()
        consumedHistory.removeAll()
        savedPresets.removeAll()
        recentRuns.removeAll()
        burstSuggestedItems.removeAll()
        recentCopyRecords.removeAll()
        currentIndex = 0
        initialRunCount = 0
        isRecording = false
        isPaused = false
        isDrawerExpanded = false
        await diskWriteQueue.enqueue {}
    }

    // MARK: - Saved Sequence Presets ("Recipes"), Recent Runs & JSON Export/Import

    public func saveCurrentAsPreset(name: String, symbolName: String = "list.number", isFormFillTemplate: Bool = false) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeSteps = sanitizedSteps(steps)
        guard !trimmed.isEmpty, !safeSteps.isEmpty else { return }
        let preset = SavedSequencePreset(
            name: trimmed,
            symbolName: symbolName,
            steps: safeSteps,
            delimiter: delimiter,
            customDelimiter: customDelimiterString,
            removeAfterPaste: isFormFillTemplate ? false : removeAfterPaste,
            alwaysPlainText: alwaysPlainText,
            orderMode: orderMode,
            isFormFillTemplate: isFormFillTemplate
        )
        savedPresets.removeAll { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        savedPresets.insert(preset, at: 0)
        persistPresets()
    }

    /// Creates and persists a reusable labeled Form-Fill Sequence directly from user-authored fields.
    /// Rejects sensitive/secret values via `PrivacyShield` and defaults to Keep mode + Tab delimiter for multi-field forms.
    @discardableResult
    public func createFormFillPreset(
        name: String,
        symbolName: String = "person.text.rectangle",
        fields: [FormFillFieldDraft],
        delimiter: SequenceDelimiter = .tab,
        alwaysPlainText: Bool = true,
        loadImmediately: Bool = true
    ) -> SavedSequencePreset? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let builtSteps: [SequenceStep] = fields.enumerated().compactMap { idx, draft in
            let val = draft.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty, !isSensitiveText(val) else { return nil }
            let label = draft.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let clip = ClipItem(
                contentHash: "form-fill-\(idx)-\(UUID().uuidString.prefix(8))",
                kind: .plainText,
                title: label.isEmpty ? nil : label,
                plainTextPreview: val,
                sourceAppName: "Form-Fill",
                payloadByteSize: val.utf8.count
            )
            return SequenceStep(
                clip: clip,
                customLabel: label.isEmpty ? nil : label,
                forcePlainText: alwaysPlainText
            )
        }
        guard !builtSteps.isEmpty else { return nil }
        let preset = SavedSequencePreset(
            name: trimmedName,
            symbolName: symbolName,
            steps: builtSteps,
            delimiter: delimiter,
            customDelimiter: " | ",
            removeAfterPaste: false,
            alwaysPlainText: alwaysPlainText,
            orderMode: .fifo,
            isFormFillTemplate: true
        )
        savedPresets.removeAll { $0.name.localizedCaseInsensitiveCompare(trimmedName) == .orderedSame }
        savedPresets.insert(preset, at: 0)
        persistPresets()
        if loadImmediately {
            loadPreset(preset)
        }
        return preset
    }

    public func loadPreset(_ preset: SavedSequencePreset) {
        let safeSteps = sanitizedSteps(preset.steps)
        guard !safeSteps.isEmpty else { return }
        touchActivity()
        isSuppressingSettingsPersistence = true
        steps = safeSteps
        delimiter = preset.delimiter
        customDelimiterString = preset.customDelimiter
        removeAfterPaste = preset.removeAfterPaste
        alwaysPlainText = preset.alwaysPlainText
        orderMode = preset.orderMode
        isSuppressingSettingsPersistence = false
        currentIndex = (!removeAfterPaste && orderMode == .lifo) ? max(0, steps.count - 1) : 0
        initialRunCount = steps.count
        consumedHistory.removeAll()
        isPaused = false
        justCompleted = false
        persistSettings()
        persistActiveSteps()
    }

    public func deletePreset(id: UUID) {
        if let removed = savedPresets.first(where: { $0.id == id }) {
            lastDeletedPreset = removed
        }
        savedPresets.removeAll { $0.id == id }
        persistPresets()
    }

    /// Restores the most recently deleted saved preset.
    @discardableResult
    public func undoLastPresetDelete() -> SavedSequencePreset? {
        guard let preset = lastDeletedPreset else { return nil }
        lastDeletedPreset = nil
        if !savedPresets.contains(where: { $0.id == preset.id }) {
            savedPresets.insert(preset, at: 0)
        }
        persistPresets()
        return preset
    }

    public func restoreRecentRun(at index: Int) {
        guard recentRuns.indices.contains(index) else { return }
        let safeSteps = sanitizedSteps(recentRuns[index])
        guard !safeSteps.isEmpty else { return }
        touchActivity()
        steps = safeSteps
        currentIndex = (!removeAfterPaste && orderMode == .lifo) ? max(0, steps.count - 1) : 0
        initialRunCount = steps.count
        consumedHistory.removeAll()
        isPaused = false
        justCompleted = false
        persistActiveSteps()
    }

    public func exportPresetsJSON() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(SequencePresetArchive(presets: sanitizedPresets(savedPresets)))
    }

    @discardableResult
    public func importPresetsJSON(from data: Data) -> Int {
        guard let archive = try? JSONDecoder().decode(SequencePresetArchive.self, from: data) else { return 0 }
        var added = 0
        for preset in sanitizedPresets(archive.presets) where !savedPresets.contains(where: { $0.id == preset.id }) {
            savedPresets.append(preset)
            added += 1
        }
        if added > 0 { persistPresets() }
        return added
    }

    public func formattedBundleText(format: SequenceBundleFormat) -> String {
        let texts = orderedActiveSteps().compactMap(\.effectiveText)
        return SequenceBundleFormatter.format(texts: texts, format: format)
    }

    public func orderedActiveSteps() -> [SequenceStep] {
        guard !steps.isEmpty else { return [] }
        if removeAfterPaste {
            return orderMode == .fifo ? steps : Array(steps.reversed())
        }
        let idx = activeStepIndex
        if orderMode == .fifo {
            return Array(steps[idx...])
        } else {
            return Array(steps[...idx].reversed())
        }
    }

    // MARK: - Idle Auto-Clear & Disk Persistence

    public func checkIdleAutoClear() {
        guard autoClearIdleMinutes > 0, !steps.isEmpty, !isRecording else { return }
        if Date().timeIntervalSince(lastActivityAt) > TimeInterval(autoClearIdleMinutes * 60) {
            clear(recordHistory: true)
        }
    }

    private func touchActivity() {
        lastActivityAt = Date()
    }

    private func recordRecentRun(_ snapshot: [SequenceStep]) {
        recentRuns.insert(snapshot, at: 0)
        if recentRuns.count > 5 {
            recentRuns = Array(recentRuns.prefix(5))
        }
        persistPresets()
    }

    private func clampIndex() {
        if steps.isEmpty {
            currentIndex = 0
        } else {
            currentIndex = min(max(currentIndex, 0), steps.count - 1)
        }
    }

    private static var persistenceDirectory: URL {
        let dir = StorageLocationResolver.activePaths().rootDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }

    private static var presetsURL: URL { persistenceDirectory.appendingPathComponent("sequence_presets.json") }
    private static var activeStepsURL: URL { persistenceDirectory.appendingPathComponent("sequence_active.json") }

    private struct PresetsDiskBundle: Codable {
        let presets: [SavedSequencePreset]
        let recentRuns: [[SequenceStep]]
    }

    /// Resets Paste Sequence settings to factory defaults while keeping active steps, saved presets, and recent runs intact.
    public func resetPreferencesToDefaults() {
        isSuppressingSettingsPersistence = true
        delimiter = .tab
        customDelimiterString = " | "
        removeAfterPaste = true
        orderMode = .fifo
        pace = .balanced
        alwaysPlainText = false
        appAwareDelimiterEnabled = true
        autoClearIdleMinutes = 0
        hudPosition = .topCenter
        hudDensity = .standard
        autoDimHUD = true
        playCompletionCue = true
        isSuppressingSettingsPersistence = false
        persistSettings()
    }

    private func persistSettings() {
        guard !isSuppressingSettingsPersistence else { return }
        SettingsStore.set(delimiter.rawValue, for: .seqDelimiter)
        SettingsStore.set(customDelimiterString, for: .seqCustomDelimiter)
        SettingsStore.set(removeAfterPaste, for: .seqRemoveAfterPaste)
        SettingsStore.set(orderMode.rawValue, for: .seqOrderMode)
        SettingsStore.set(pace.rawValue, for: .seqPace)
        SettingsStore.set(alwaysPlainText, for: .seqAlwaysPlainText)
        SettingsStore.set(appAwareDelimiterEnabled, for: .seqAppAwareDelimiter)
        SettingsStore.set(autoClearIdleMinutes, for: .seqAutoClearIdleMinutes)
        SettingsStore.set(hudPosition.rawValue, for: .seqHudPosition)
        SettingsStore.set(hudDensity.rawValue, for: .seqHudDensity)
        SettingsStore.set(autoDimHUD, for: .seqAutoDimHUD)
        SettingsStore.set(playCompletionCue, for: .seqPlayCompletionCue)
    }

    private func persistPresets() {
        let cleanPresets = sanitizedPresets(savedPresets)
        let sanitizedRuns = recentRuns.map { sanitizedSteps($0) }.filter { !$0.isEmpty }
        let bundle = PresetsDiskBundle(presets: cleanPresets, recentRuns: sanitizedRuns)
        let destURL = Self.presetsURL
        let queue = diskWriteQueue
        Task.detached(priority: .utility) {
            await queue.enqueue {
                do {
                    let data = try JSONEncoder().encode(bundle)
                    try data.write(to: destURL, options: [.atomic])
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destURL.path)
                } catch {
                    await LocalDiagnosticLogger.shared.log("Sequence", "Failed to persist presets: \(error.localizedDescription)")
                }
            }
        }
    }

    private func persistActiveSteps() {
        let safeSteps = sanitizedSteps(steps)
        let destURL = Self.activeStepsURL
        let queue = diskWriteQueue
        Task.detached(priority: .utility) {
            await queue.enqueue {
                do {
                    let data = try JSONEncoder().encode(safeSteps)
                    try data.write(to: destURL, options: [.atomic])
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destURL.path)
                } catch {
                    await LocalDiagnosticLogger.shared.log("Sequence", "Failed to persist active steps: \(error.localizedDescription)")
                }
            }
        }
    }

    private func loadPersistedState() {
        isSuppressingSettingsPersistence = true
        defer { isSuppressingSettingsPersistence = false }
        if let raw = SettingsStore.string(for: .seqDelimiter), let parsed = SequenceDelimiter(rawValue: raw) {
            delimiter = parsed
        }
        if let custom = SettingsStore.string(for: .seqCustomDelimiter) {
            customDelimiterString = custom
        }
        if SettingsStore.hasValue(for: .seqRemoveAfterPaste) {
            removeAfterPaste = SettingsStore.bool(for: .seqRemoveAfterPaste)
        }
        if let raw = SettingsStore.string(for: .seqOrderMode), let parsed = SequenceOrderMode(rawValue: raw) {
            orderMode = parsed
        }
        if let raw = SettingsStore.string(for: .seqPace), let parsed = SequencePace(rawValue: raw) {
            pace = parsed
        }
        alwaysPlainText = SettingsStore.bool(for: .seqAlwaysPlainText)
        if SettingsStore.hasValue(for: .seqAppAwareDelimiter) {
            appAwareDelimiterEnabled = SettingsStore.bool(for: .seqAppAwareDelimiter)
        }
        autoClearIdleMinutes = SettingsStore.int(for: .seqAutoClearIdleMinutes, default: 0)
        if !SettingsStore.bool(for: .seqHudPositionMigratedTopCenter) {
            SettingsStore.set(true, for: .seqHudPositionMigratedTopCenter)
            if SettingsStore.string(for: .seqHudPosition) == SequenceHUDPosition.topRight.rawValue {
                hudPosition = .topCenter
                SettingsStore.set(SequenceHUDPosition.topCenter.rawValue, for: .seqHudPosition)
            }
        }
        if let raw = SettingsStore.string(for: .seqHudPosition), let parsed = SequenceHUDPosition(rawValue: raw) {
            hudPosition = parsed
        }
        if let raw = SettingsStore.string(for: .seqHudDensity), let parsed = SequenceHUDDensity(rawValue: raw) {
            hudDensity = parsed
        }
        if SettingsStore.hasValue(for: .seqAutoDimHUD) {
            autoDimHUD = SettingsStore.bool(for: .seqAutoDimHUD)
        }
        if SettingsStore.hasValue(for: .seqPlayCompletionCue) {
            playCompletionCue = SettingsStore.bool(for: .seqPlayCompletionCue)
        }
        if let data = try? Data(contentsOf: Self.presetsURL),
           let bundle = try? JSONDecoder().decode(PresetsDiskBundle.self, from: data) {
            let cleanPresets = sanitizedPresets(bundle.presets)
            let cleanRuns = bundle.recentRuns.map { sanitizedSteps($0) }.filter { !$0.isEmpty }
            savedPresets = cleanPresets
            recentRuns = cleanRuns
            if cleanPresets.count != bundle.presets.count || cleanRuns.count != bundle.recentRuns.count {
                persistPresets()
            }
        }
        if let data = try? Data(contentsOf: Self.activeStepsURL),
           let savedSteps = try? JSONDecoder().decode([SequenceStep].self, from: data) {
            let safeSteps = sanitizedSteps(savedSteps)
            steps = safeSteps
            initialRunCount = safeSteps.count
            if safeSteps.count != savedSteps.count {
                persistActiveSteps()
            }
        }
    }
}

public typealias PasteQueueController = PasteSequenceController
