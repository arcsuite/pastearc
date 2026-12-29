import AppKit
import Carbon
import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

@MainActor
@Observable
final class ShortcutRecorderVisualState {
    var isRecording: Bool = false
    var didConfirmFlash: Bool = false
    var heldModifiers: NSEvent.ModifierFlags = []
    private var confirmFlashTask: Task<Void, Never>?

    func triggerConfirmFlash(reduceMotion: Bool) {
        confirmFlashTask?.cancel()
        withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
            didConfirmFlash = true
        }
        confirmFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            withAnimation(reduceMotion ? .none : .easeOut(duration: 0.20)) {
                self.didConfirmFlash = false
            }
            self.confirmFlashTask = nil
        }
    }

    func cancelConfirmFlash() {
        confirmFlashTask?.cancel()
        confirmFlashTask = nil
        didConfirmFlash = false
        heldModifiers = []
    }
}

/// Live key-capture recorder for customizing global shortcuts in Settings.
/// Uses hardware ANSI keyCode mapping so shortcuts always display standard English labels
/// (e.g. "V" instead of "ر") even when the macOS keyboard layout is set to Persian/Arabic.
struct ShortcutRecorderControl: View {
    let currentCombo: KeyCombo
    var onRecordingStateChanged: ((Bool) -> Void)? = nil
    let onRecord: (KeyCombo) -> Void
    @State private var visual = ShortcutRecorderVisualState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeModifierSymbols: [String] {
        var symbols: [String] = []
        if visual.heldModifiers.contains(.control) { symbols.append("⌃") }
        if visual.heldModifiers.contains(.option) { symbols.append("⌥") }
        if visual.heldModifiers.contains(.shift) { symbols.append("⇧") }
        if visual.heldModifiers.contains(.command) { symbols.append("⌘") }
        return symbols
    }

    @ViewBuilder
    private func modifierKeycap(_ symbol: String) -> some View {
        let chipTransition: AnyTransition = reduceMotion ? .opacity : .scale(scale: 0.86).combined(with: .opacity)
        Text(symbol)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(ColorTokens.accent)
            .frame(minWidth: 18, minHeight: 18)
            .padding(.horizontal, 2)
            .background(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(ColorTokens.accent.opacity(0.16))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(ColorTokens.accent.opacity(0.42), lineWidth: 0.75)
            )
            .transition(chipTransition)
    }

    var body: some View {
        KeyCaptureRepresentable(
            currentLabel: currentCombo.displayString,
            onRecordingChanged: { active in
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    visual.isRecording = active
                    if !active {
                        visual.heldModifiers = []
                    }
                }
                onRecordingStateChanged?(active)
            },
            onModifiersChanged: { mods in
                withAnimation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion)) {
                    visual.heldModifiers = mods
                }
            },
            onRecord: { combo in
                visual.heldModifiers = []
                HapticDetentEngine.stampConfirm()
                visual.triggerConfirmFlash(reduceMotion: reduceMotion)
                onRecord(combo)
            }
        )
        .frame(width: 116, height: 26)
        .overlay {
            if visual.isRecording && !activeModifierSymbols.isEmpty {
                HStack(spacing: 3) {
                    ForEach(activeModifierSymbols, id: \.self) { symbol in
                        modifierKeycap(symbol)
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
                .allowsHitTesting(false)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    visual.isRecording
                        ? ColorTokens.accent.opacity(0.90)
                        : (visual.didConfirmFlash ? Color(nsColor: .systemGreen).opacity(0.85) : Color.clear),
                    lineWidth: visual.isRecording ? 1.6 : (visual.didConfirmFlash ? 1.4 : 0)
                )
                .allowsHitTesting(false)
        )
        .shadow(
            color: visual.isRecording
                ? ColorTokens.accent.opacity(0.32)
                : (visual.didConfirmFlash ? Color(nsColor: .systemGreen).opacity(0.28) : .clear),
            radius: 6
        )
        .scaleEffect(visual.isRecording && !reduceMotion ? (activeModifierSymbols.isEmpty ? 1.03 : 0.99) : 1.0)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: visual.isRecording)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: visual.didConfirmFlash)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: activeModifierSymbols)
        .onDisappear {
            visual.cancelConfirmFlash()
        }
        .accessibilityLabel("Shortcut \(currentCombo.displayString)")
        .accessibilityValue(visual.isRecording ? "Recording new shortcut" : currentCombo.displayString)
        .accessibilityHint("Click and press a new key combination, or press Escape to cancel.")
    }
}

private struct KeyCaptureRepresentable: NSViewRepresentable {
    let currentLabel: String
    let onRecordingChanged: (Bool) -> Void
    let onModifiersChanged: (NSEvent.ModifierFlags) -> Void
    let onRecord: (KeyCombo) -> Void

    func makeNSView(context: Context) -> KeyCaptureButton {
        let button = KeyCaptureButton()
        button.onRecordingChanged = onRecordingChanged
        button.onModifiersChanged = onModifiersChanged
        button.onRecord = onRecord
        button.displayLabel = currentLabel
        return button
    }

    func updateNSView(_ nsView: KeyCaptureButton, context: Context) {
        nsView.onRecordingChanged = onRecordingChanged
        nsView.onModifiersChanged = onModifiersChanged
        nsView.onRecord = onRecord
        if !nsView.isRecording {
            nsView.displayLabel = currentLabel
        }
    }
}

private final class KeyCaptureButton: NSButton {
    private static let trackedModifierMask: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    var onRecordingChanged: ((Bool) -> Void)?
    var onModifiersChanged: ((NSEvent.ModifierFlags) -> Void)?
    var onRecord: ((KeyCombo) -> Void)?
    private var lastReportedModifiers: NSEvent.ModifierFlags = []
    var isRecording = false {
        didSet {
            if !isRecording {
                lastReportedModifiers = []
                onModifiersChanged?([])
            }
            updateTitle()
            onRecordingChanged?(isRecording)
        }
    }
    var displayLabel: String = "" {
        didSet { updateTitle() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .rounded
        font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        target = self
        action = #selector(beginRecording)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    @objc private func beginRecording() {
        isRecording = true
        window?.makeFirstResponder(self)
    }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        return super.resignFirstResponder()
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else {
            super.flagsChanged(with: event)
            return
        }
        let relevant = event.modifierFlags.intersection(Self.trackedModifierMask)
        if relevant != lastReportedModifiers {
            let newlyPressed = relevant.subtracting(lastReportedModifiers)
            if !newlyPressed.isEmpty {
                HapticDetentEngine.scrubTick()
            }
            lastReportedModifiers = relevant
            updateTitle()
            onModifiersChanged?(relevant)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording else {
            return super.performKeyEquivalent(with: event)
        }
        // Intercept Command-key equivalents (e.g. ⌘W, ⌘C, ⌘,) before AppKit menu dispatch while recording
        return captureShortcutEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        _ = captureShortcutEvent(event)
    }

    private func captureShortcutEvent(_ event: NSEvent) -> Bool {
        // Escape cancels recording
        if event.keyCode == 53 {
            isRecording = false
            return true
        }

        var carbonMods: UInt32 = 0
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { carbonMods |= KeyCombo.cmdFlag }
        if flags.contains(.shift) { carbonMods |= KeyCombo.shiftFlag }
        if flags.contains(.option) { carbonMods |= KeyCombo.optionFlag }
        if flags.contains(.control) { carbonMods |= KeyCombo.controlFlag }

        // Require at least one primary modifier (⌘, ⌃, or ⌥) unless recording a dedicated Function key (F1–F19)
        // so users can never accidentally hijack plain typing keys (e.g. A, Space, or Shift+A) system-wide.
        let hasPrimaryModifier = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
        let isFunctionKey = Self.isFunctionKeyCode(event.keyCode)
        guard hasPrimaryModifier || isFunctionKey else {
            NSSound.beep()
            return true
        }

        let keyChar = Self.canonicalKeyLabel(for: event.keyCode, fallback: event.charactersIgnoringModifiers)
        let combo = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: carbonMods, keyLabel: keyChar)
        isRecording = false
        onRecord?(combo)
        return true
    }

    private static func isFunctionKeyCode(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
             kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19:
            return true
        default:
            return false
        }
    }

    private func updateTitle() {
        if isRecording {
            title = lastReportedModifiers.isEmpty ? "Press keys…" : ""
        } else {
            title = displayLabel
        }
    }

    /// Layout-independent ANSI keyCode → readable label mapping (immune to Persian/Arabic/non-Latin keyboard layouts).
    private static func canonicalKeyLabel(for keyCode: UInt16, fallback: String?) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↵"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        default:
            let cleaned = fallback?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
            return cleaned.isEmpty ? "Key\(keyCode)" : cleaned
        }
    }
}
