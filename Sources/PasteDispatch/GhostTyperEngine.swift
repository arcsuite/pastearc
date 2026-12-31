import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

public enum GhostTyperOutcome: Equatable, Sendable {
    case typed(characterCount: Int)
    case cancelled(typedCount: Int)
    case blockedBySecureInput(reason: String)
    case sandboxFallbackCopied(reason: String)
}

/// Ghost Typer contract for locked banking fields, terminals, and remote desktops.
/// Verifies Accessibility trust & macOS Secure Input before posting CGEvents,
/// isolates synthetic keystrokes via `.privateState` with cleared modifier flags,
/// waits for physical modifier keys (`⌃`/`⌘`/`⌥`/`⇧`) to release, normalizes CRLF,
/// supports mid-stream cancellation, and sends authentic Return/Tab hardware keycodes.
@MainActor
public protocol GhostTyping: AnyObject {
    func typeText(_ text: String, delayPerCharacterMs: Int, initialDelayMs: Int) async -> GhostTyperOutcome
}

public extension GhostTyping {
    func typeText(_ text: String, delayPerCharacterMs: Int = 10) async -> GhostTyperOutcome {
        await typeText(text, delayPerCharacterMs: delayPerCharacterMs, initialDelayMs: 0)
    }
}

@MainActor
public final class GhostTyperEngine: GhostTyping {
    private let fallbackPasteboard: any PasteboardWriting

    public init(fallbackPasteboard: any PasteboardWriting = NSPasteboard.general) {
        self.fallbackPasteboard = fallbackPasteboard
    }

    public func typeText(_ text: String, delayPerCharacterMs: Int = 10, initialDelayMs: Int = 0) async -> GhostTyperOutcome {
        #if DIRECT_DISTRIBUTION
        guard AXIsProcessTrusted() else {
            fallbackPasteboard.clearAll()
            fallbackPasteboard.writeString(text, forType: .string)
            return .sandboxFallbackCopied(
                reason: "Copied — Enable Accessibility in System Settings for Ghost Typing"
            )
        }

        if initialDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(initialDelayMs))
            if Task.isCancelled { return .cancelled(typedCount: 0) }
        }

        // Wait briefly for the user to release any physical modifier keys (e.g. Control+Return)
        // so held modifiers never turn the first synthetic keystrokes into unintended shortcuts.
        await waitForPhysicalModifiersRelease(maxWaitMs: 350)
        if Task.isCancelled { return .cancelled(typedCount: 0) }

        if IsSecureEventInputEnabled() {
            fallbackPasteboard.clearAll()
            fallbackPasteboard.writeString(text, forType: .string)
            return .blockedBySecureInput(
                reason: "Copied — Press ⌘V (macOS Secure Input active)"
            )
        }

        // Normalize Windows CRLF (\r\n) and legacy CR (\r) into single LF (\n),
        // and canonicalize to NFC so decomposed NFD accents (French/Vietnamese/Korean APFS strings)
        // are delivered intact as single grapheme clusters rather than split across separate CGEvents.
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .precomposedStringWithCanonicalMapping

        // Use .privateState so synthetic events never inherit physical modifier state from HID.
        let source = CGEventSource(stateID: .privateState)
        let keyHoldMs = 3
        let interCharMs = max(delayPerCharacterMs, 4)
        var typedCount = 0

        for char in normalized {
            if Task.isCancelled {
                return .cancelled(typedCount: typedCount)
            }
            if char == "\n" {
                await postHardwareKey(virtualKey: 36, source: source, holdMs: keyHoldMs) // Return
            } else if char == "\t" {
                await postHardwareKey(virtualKey: 48, source: source, holdMs: keyHoldMs) // Tab
            } else {
                // Deliver each extended grapheme cluster atomically (chunked to CGEvent's 20-UniChar cap)
                let allUnits = Array(String(char).utf16)
                var offset = 0
                while offset < allUnits.count {
                    let end = min(offset + 20, allUnits.count)
                    var chunk = Array(allUnits[offset..<end])
                    // Use neutral virtualKey 0xFFFF (never 0/'a') so apps that inspect virtualKey
                    // alongside Unicode payload don't inject spurious 'a' characters.
                    if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0xFFFF, keyDown: true),
                       let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0xFFFF, keyDown: false) {
                        keyDown.flags = []
                        keyUp.flags = []
                        PasteArcSyntheticEvent.stamp(keyDown)
                        PasteArcSyntheticEvent.stamp(keyUp)
                        keyDown.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                        keyUp.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                        keyDown.post(tap: .cghidEventTap)
                        try? await Task.sleep(for: .milliseconds(keyHoldMs))
                        keyUp.post(tap: .cghidEventTap)
                    }
                    offset = end
                }
            }
            typedCount += 1
            if interCharMs > 0 {
                try? await Task.sleep(for: .milliseconds(interCharMs))
            }
        }
        return .typed(characterCount: typedCount)
        #else
        // Mac App Store App Sandbox (Guideline 2.4.5) forbids CGEvent synthesis into other apps.
        fallbackPasteboard.clearAll()
        fallbackPasteboard.writeString(text, forType: .string)
        return .sandboxFallbackCopied(
            reason: "Copied locally (Apple App Sandbox restricts synthetic typing; full Ghost Typing is active in the Direct build)."
        )
        #endif
    }

    private func waitForPhysicalModifiersRelease(maxWaitMs: Int) async {
        let mask: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        let deadline = Date().addingTimeInterval(Double(maxWaitMs) / 1000.0)
        while Date() < deadline {
            if Task.isCancelled { return }
            if NSEvent.modifierFlags.intersection(mask).isEmpty {
                return
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func postHardwareKey(virtualKey: CGKeyCode, source: CGEventSource?, holdMs: Int) async {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false) else {
            return
        }
        down.flags = []
        up.flags = []
        PasteArcSyntheticEvent.stamp(down)
        PasteArcSyntheticEvent.stamp(up)
        down.post(tap: .cghidEventTap)
        if holdMs > 0 {
            try? await Task.sleep(for: .milliseconds(holdMs))
        }
        up.post(tap: .cghidEventTap)
    }
}
