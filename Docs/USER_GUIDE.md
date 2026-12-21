# PasteArc User Guide

**PasteArc** is a native, 100% offline macOS clipboard manager built for Apple Silicon (`macOS 14.0+`). Everything stays on your Mac—zero cloud sync, zero analytics, zero third-party SDKs.

## Getting Started & Required Permissions

On first launch, PasteArc requests two standard macOS permissions so it can paste directly into your active app:

1. **Accessibility (`System Settings → Privacy & Security → Accessibility`)**: Required for direct auto-paste (`FocusPasteCore`) and reading the active text cursor position (`CaretAnchor`) for Revolver.
2. **Input Monitoring (optional for global gesture hooks)**: Used only when global shortcut or Shake Wheel triggers are enabled.

If you rebuild or update PasteArc locally without a Developer ID certificate, toggle PasteArc off and back on in Accessibility settings if direct paste stops responding.

## Core Workflows

### 1. Main History Strip (Horizontal Cards)
- Open the main PasteArc strip using your configured global hotkey or menu bar icon.
- **Navigation**:
  - Use **Left / Right Arrow** keys or horizontal trackpad swipe to browse cards. Vertical trackpad swipes and Up/Down arrows are intentionally ignored in Horizontal Cards mode to prevent accidental drift.
  - Start typing immediately to filter clips with instant FTS5 full-text search across English, Persian, Arabic, CJK, and European scripts.
  - Press **Return** to paste the selected clip, or **Escape** to dismiss.

### 2. Revolver Quick-Picker
- Trigger Revolver while typing in any text field to summon a compact quick-picker anchored directly near your text caret.
- **No Active Text Field**: If no text input is focused anywhere on macOS, Revolver opens cleanly in the **exact center of your active screen** so you can inspect or copy clips from anywhere.
- Press **Escape** or click outside to close immediately.

### 3. Shake Wheel & Radial Morph
- Activate the radial wheel to transform the current clip on the fly—supporting 51 contextual text, image, and file actions (format conversion, OCR/Live Text, case transforms, redaction, compression, sharing, and Quick Look).
- All animations automatically respect **macOS Reduce Motion** (`System Settings → Accessibility → Display → Reduce motion`).

### 4. Paste Sequence
- Queue multiple clips in order to paste them one by one into forms, spreadsheets, or documents.
- Each paste advances the sequence automatically until the queue finishes or you clear it.

### 5. Privacy Shield & Biometric Lock
- Sensitive items (API keys, passwords, tokens, private keys, and concealed pasteboard types from password managers) are automatically filtered or masked by `PrivacyShield`.
- Enable Touch ID / Biometric authentication in Settings to protect locked clips and encrypted backups.

## Troubleshooting & Zero-PII Diagnostics

- **Direct Paste Not Typing Into Target App**: Confirm PasteArc is enabled under `System Settings → Privacy & Security → Accessibility`.
- **Database Recovery**: If macOS experiences an unexpected power loss, PasteArc automatically verifies SQLite integrity on startup, quarantines corrupted files safely, and restores a clean WAL store without losing the app's stability.
- **Exporting Diagnostics**: Use the built-in Diagnostics Export to generate an offline, zero-PII diagnostic bundle containing system versions, performance health, and error counters—never your clipboard contents.
