import AppKit
import Foundation
import AppCore
import ClipboardEngine
import CoreModels
import ContentIntelligence
import PasteDispatch
import StorageEngine
import PlatformServices

/// SRP Module: Multi-Select, Smart Copy/Paste, Snippets, Transformations, Ghost Typer & Paste Sequence Dispatch.


/// Dedicated SRP orchestrator for Paste Sequence step dispatch, batch paste-all execution,
/// sequence bundling, and Pinboard-to-Sequence playback (decoupled from AppCoordinator).
@MainActor
public final class PasteSequenceOrchestrator {
    private unowned let coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var pasteQueue: PasteQueueController { coordinator.pasteQueue }
    private var dispatcher: any PasteDispatching { coordinator.dispatcher }
    private var ghostTyper: any GhostTyping { coordinator.ghostTyper }
    private var analyzer: any ContentAnalyzing { coordinator.analyzer }
    private var store: any ClipStoring { coordinator.store }
    private var autoPasteEnabled: Bool { coordinator.autoPasteEnabled }
    private var soundFeedbackEnabled: Bool { coordinator.soundFeedbackEnabled }
    private var activeForegroundBundleID: String? { coordinator.activeForegroundBundleID }
    private var activeForegroundAppName: String? { coordinator.activeForegroundAppName }
    private var onAutoPasteRequested: (() -> Void)? { coordinator.onAutoPasteRequested }
    private var onSequenceStateChanged: (() -> Void)? { coordinator.onSequenceStateChanged }
    private var pasteAllSequenceTask: Task<Void, Never>? {
        get { coordinator.pasteAllSequenceTask }
        set { coordinator.pasteAllSequenceTask = newValue }
    }

    private func showTransientFeedback(_ message: String, keepUndo: Bool = false) {
        coordinator.showTransientFeedback(message, keepUndo: keepUndo)
    }
    private func triggerGentlemanShimmer(for clipID: UUID) {
        coordinator.triggerGentlemanShimmer(for: clipID)
    }
    private func recordUsage(for item: ClipItem) {
        coordinator.recordUsage(for: item)
    }
    private func copyCustomText(_ text: String, label: String = "Copied") {
        coordinator.copyCustomText(text, label: label)
    }
    private func selectAndCopy(_ item: ClipItem, asPlainText: Bool = false, applyDefaultPlainText: Bool = false) {
        coordinator.selectAndCopy(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
    }
    private func selectAndCopyAsync(_ item: ClipItem, asPlainText: Bool = false, applyDefaultPlainText: Bool = false) async {
        await coordinator.selectAndCopyAsync(item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
    }
    private func resolveContextAutoRulePasteRequest(for item: ClipItem, asPlainText: Bool, applyDefaultPlainText: Bool = false) -> (request: PasteRequest, ruleBadge: String?) {
        coordinator.resolveContextAutoRulePasteRequest(for: item, asPlainText: asPlainText, applyDefaultPlainText: applyDefaultPlainText)
    }
    @discardableResult
    private func enqueueClipsIntoSequence(_ clips: [ClipItem], insertBefore targetStepID: UUID? = nil, openDrawer: Bool = false) -> Int {
        coordinator.enqueueClipsIntoSequence(clips, insertBefore: targetStepID, openDrawer: openDrawer)
    }

    // MARK: - Paste Sequence Dispatch

    private func resolvedSequenceText(for step: SequenceStep) -> String? {
        guard var text = step.effectiveText else { return nil }
        if let transform = step.transform {
            text = analyzer.apply(transform, to: text)
        }
        if TemplateEngine.hasAnyPlaceholder(in: text), TemplateEngine.customPlaceholderSpecs(in: text).isEmpty {
            let currentPB = PasteboardCoordinator.shared.readCurrentString() ?? ""
            text = TemplateEngine.render(template: text, values: [:], clipboardText: currentPB)
        }
        return text
    }

    private func needsTextOverride(for step: SequenceStep) -> Bool {
        guard let clip = step.clipItem else { return false }
        return step.overrideText != nil
            || step.transform != nil
            || (TemplateEngine.hasAnyPlaceholder(in: clip.plainTextPreview) && TemplateEngine.customPlaceholderSpecs(in: clip.plainTextPreview).isEmpty)
    }

    public func dispatchNextQueuedItem() {
        if pasteQueue.isPaused {
            showTransientFeedback("Paste Sequence is Paused")
            return
        }
        let frontBundleID = activeForegroundBundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let autoPasteReady = autoPasteEnabled && AccessibilityPermissionHelper.isAccessibilityGranted
        if let nextAction = pasteQueue.nextStep?.actionStep, !autoPasteReady {
            showTransientFeedback("Action step (\(nextAction.displayName)) requires Auto-Paste")
            return
        }
        let hasMoreAfter = pasteQueue.count > 1 || !pasteQueue.removeAfterPaste
        guard let step = pasteQueue.dequeueNextStep() else { return }

        if let action = step.actionStep {
            Task { @MainActor [weak self] in
                if action.delayMilliseconds > 0 {
                    try? await Task.sleep(for: .milliseconds(action.delayMilliseconds))
                }
                for code in action.keystrokeCodes {
                    _ = await DirectStampDispatcher.triggerKeystrokeAsync(keyCode: code)
                    try? await Task.sleep(for: .milliseconds(35))
                }
                self?.showTransientFeedback("Executed \(action.displayName)")
                self?.onSequenceStateChanged?()
            }
        } else if let clip = step.clipItem {
            let asPlain = (clip.kind != .image && clip.kind != .file && pasteQueue.alwaysPlainText) || (clip.kind != .image && step.forcePlainText)
            if needsTextOverride(for: step), let resolved = resolvedSequenceText(for: step) {
                dispatcher.dispatch(PasteRequest(item: clip, asPlainText: true, overrideText: resolved))
                recordUsage(for: clip)
                triggerGentlemanShimmer(for: clip.id)
                HapticDetentEngine.stampConfirm()
                FeedbackSoundPlayer.playCopyCue(enabled: soundFeedbackEnabled)
            } else {
                selectAndCopy(clip, asPlainText: asPlain)
            }
            onAutoPasteRequested?()

            if hasMoreAfter, autoPasteEnabled, AccessibilityPermissionHelper.isAccessibilityGranted {
                let delim = pasteQueue.effectiveDelimiter(for: step, frontmostBundleID: frontBundleID)
                let customStr = pasteQueue.customDelimiterString
                if !delim.keystrokeCodes.isEmpty {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(160))
                        for code in delim.keystrokeCodes {
                            _ = await DirectStampDispatcher.triggerKeystrokeAsync(keyCode: code)
                        }
                    }
                } else if delim == .custom, !customStr.isEmpty {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(165))
                        _ = await self?.ghostTyper.typeText(customStr, delayPerCharacterMs: 3)
                    }
                }
            }
        }

        if pasteQueue.justCompleted && pasteQueue.playCompletionCue {
            HapticDetentEngine.stampConfirm()
            FeedbackSoundPlayer.playPinCue(enabled: soundFeedbackEnabled)
        }
        onSequenceStateChanged?()
    }

    public func cancelPasteAllSequence() {
        pasteAllSequenceTask?.cancel()
        pasteAllSequenceTask = nil
    }

    public func pasteAllInSequence(restoreTargetFocus: @escaping () -> Void) {
        let orderedSteps = pasteQueue.orderedActiveSteps()
        let shouldConsume = pasteQueue.removeAfterPaste
        let targetApp = TargetAppTracker.shared.resolvedTargetApp()
        let frontBundleID = activeForegroundBundleID ?? targetApp?.bundleIdentifier
        let stepDelayMs = pasteQueue.effectiveStepDelayMs(frontmostBundleID: frontBundleID)
        let customStr = pasteQueue.customDelimiterString
        guard !orderedSteps.isEmpty else { return }

        if autoPasteEnabled && AccessibilityPermissionHelper.isAccessibilityGranted {
            if DirectStampDispatcher.isSecureInputEnabled {
                showTransientFeedback("Secure Input active — Auto-Paste paused by macOS")
                return
            }
            cancelPasteAllSequence()
            restoreTargetFocus()
            let escapeScope = EscapeCancellationScope.install { [weak self] in
                self?.cancelPasteAllSequence()
            }
            pasteAllSequenceTask = Task { @MainActor [weak self] in
                defer {
                    escapeScope.invalidate()
                    self?.pasteAllSequenceTask = nil
                }
                guard let self else { return }
                let timingProfile = await FocusHandoffEngine.prepareTargetForDispatch(
                    targetApp: targetApp,
                    bundleIDOverride: frontBundleID,
                    minimumSettleMs: 45
                )
                var completedSteps = 0
                for (idx, step) in orderedSteps.enumerated() {
                    if Task.isCancelled {
                        self.showTransientFeedback("Sequence paste stopped (\(completedSteps)/\(orderedSteps.count) steps)")
                        self.onSequenceStateChanged?()
                        return
                    }
                    if let action = step.actionStep {
                        if action.delayMilliseconds > 0 {
                            try? await Task.sleep(for: .milliseconds(action.delayMilliseconds))
                            if Task.isCancelled {
                                self.showTransientFeedback("Sequence paste stopped (\(completedSteps)/\(orderedSteps.count) steps)")
                                self.onSequenceStateChanged?()
                                return
                            }
                        }
                        for code in action.keystrokeCodes {
                            if Task.isCancelled { break }
                            _ = await DirectStampDispatcher.triggerKeystrokeAsync(keyCode: code)
                            try? await Task.sleep(for: .milliseconds(40))
                        }
                        if shouldConsume {
                            self.pasteQueue.consumeStepAfterPaste(
                                id: step.id,
                                runSnapshot: completedSteps == 0 ? orderedSteps : nil
                            )
                        }
                        completedSteps += 1
                        continue
                    }

                    if let clip = step.clipItem {
                        let asPlain = (clip.kind != .image && clip.kind != .file && self.pasteQueue.alwaysPlainText) || (clip.kind != .image && step.forcePlainText)
                        if self.needsTextOverride(for: step), let resolved = self.resolvedSequenceText(for: step) {
                            await self.dispatcher.dispatchAsync(PasteRequest(item: clip, asPlainText: true, overrideText: resolved))
                            self.recordUsage(for: clip)
                        } else {
                            await self.selectAndCopyAsync(clip, asPlainText: asPlain)
                        }
                        guard await FocusHandoffEngine.triggerSteppedPaste(
                            for: targetApp,
                            timingProfile: timingProfile,
                            minimumSettleMs: 25
                        ) != nil else {
                            self.showTransientFeedback("Sequence paste stopped (\(completedSteps)/\(orderedSteps.count) steps)")
                            self.onSequenceStateChanged?()
                            return
                        }
                        if shouldConsume {
                            self.pasteQueue.consumeStepAfterPaste(
                                id: step.id,
                                runSnapshot: completedSteps == 0 ? orderedSteps : nil
                            )
                        }
                        completedSteps += 1

                        if idx < orderedSteps.count - 1 {
                            let delim = self.pasteQueue.effectiveDelimiter(for: step, frontmostBundleID: frontBundleID)
                            try? await Task.sleep(for: .milliseconds(stepDelayMs))
                            if Task.isCancelled {
                                self.showTransientFeedback("Sequence paste stopped (\(completedSteps)/\(orderedSteps.count) steps)")
                                self.onSequenceStateChanged?()
                                return
                            }
                            if !delim.keystrokeCodes.isEmpty {
                                for code in delim.keystrokeCodes {
                                    if Task.isCancelled { break }
                                    _ = await DirectStampDispatcher.triggerKeystrokeAsync(keyCode: code)
                                }
                            } else if delim == .custom, !customStr.isEmpty {
                                let sepClip = ClipItem(contentHash: "seq-sep", kind: .plainText, plainTextPreview: customStr)
                                await self.dispatcher.dispatchAsync(PasteRequest(item: sepClip, asPlainText: true, overrideText: customStr))
                                _ = await FocusHandoffEngine.triggerSteppedPaste(
                                    for: targetApp,
                                    timingProfile: timingProfile,
                                    minimumSettleMs: 25
                                )
                            }
                            try? await Task.sleep(for: .milliseconds(max(40, stepDelayMs / 2)))
                        }
                    }
                }
                if Task.isCancelled {
                    self.showTransientFeedback("Sequence paste stopped (\(completedSteps)/\(orderedSteps.count) steps)")
                    self.onSequenceStateChanged?()
                    return
                }
                if self.pasteQueue.playCompletionCue {
                    HapticDetentEngine.stampConfirm()
                    FeedbackSoundPlayer.playPinCue(enabled: self.soundFeedbackEnabled)
                }
                self.pasteQueue.triggerQuietCompletion()
                self.showTransientFeedback("Pasted all \(orderedSteps.count) sequence steps")
                self.onSequenceStateChanged?()
            }
        } else {
            var textEntries: [(step: SequenceStep, text: String)] = []
            var skippedNonTextCount = 0
            for step in orderedSteps {
                if step.actionStep != nil || step.clipItem?.kind == .image || step.clipItem?.kind == .file {
                    skippedNonTextCount += 1
                    continue
                }
                if let text = resolvedSequenceText(for: step), !text.isEmpty {
                    textEntries.append((step, text))
                } else {
                    skippedNonTextCount += 1
                }
            }
            guard !textEntries.isEmpty else {
                showTransientFeedback("Sequence has no plain-text steps — grant Accessibility for Auto-Paste")
                return
            }
            var parts: [String] = []
            for (idx, entry) in textEntries.enumerated() {
                parts.append(entry.text)
                if idx < textEntries.count - 1 {
                    let delim = pasteQueue.effectiveDelimiter(for: entry.step, frontmostBundleID: frontBundleID)
                    parts.append(delim.stringSeparator(customString: customStr))
                }
            }
            let combined = parts.joined()
            if shouldConsume && skippedNonTextCount == 0 {
                pasteQueue.clear(recordHistory: true)
            }
            let targetName = activeForegroundAppName ?? "App"
            let label: String
            if skippedNonTextCount > 0 {
                label = "Copied \(textEntries.count) text steps (\(skippedNonTextCount) media/action skipped) — Press ⌘V"
            } else {
                label = "Copied \(textEntries.count) steps — Press ⌘V in \(targetName)"
            }
            copyCustomText(combined, label: label)
            restoreTargetFocus()
            onSequenceStateChanged?()
        }
    }

    public func pasteSequenceBundle(format: SequenceBundleFormat, restoreTargetFocus: @escaping () -> Void) {
        let formatted = pasteQueue.formattedBundleText(format: format)
        guard !formatted.isEmpty else { return }
        if pasteQueue.removeAfterPaste { pasteQueue.clear(recordHistory: true) }
        copyCustomText(formatted, label: "Sequence (\(format.displayName))")
        restoreTargetFocus()
        onAutoPasteRequested?()
        onSequenceStateChanged?()
    }

    public func runPinboardAsSequence(_ board: Pinboard) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let fetched = (try? await self.store.fetch(matching: ClipQuery(pinboardID: board.id, limit: 200))) ?? []
            guard !fetched.isEmpty else {
                self.showTransientFeedback("Pinboard \"\(board.name)\" is empty")
                return
            }
            let chronological = fetched.sorted { $0.createdAt < $1.createdAt }
            self.pasteQueue.enqueueAll(chronological)
            self.pasteQueue.isDrawerExpanded = true
            self.onSequenceStateChanged?()
            self.showTransientFeedback("Loaded \"\(board.name)\" (\(chronological.count) clips) into Sequence")
        }
    }
}
