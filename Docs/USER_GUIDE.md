# PasteArc User Guide

**PasteArc** is a free, open-source (GNU GPLv3), 100% offline macOS clipboard studio built for Apple Silicon (`macOS 14.0+`). Everything stays on your Mac—zero cloud sync, zero accounts, zero telemetry.

## Getting Started & Permissions

On first launch, PasteArc requests standard macOS permissions only for the features you use:

1. **Accessibility (`System Settings → Privacy & Security → Accessibility`):** Required for direct auto-paste (`FocusPasteCore`) and reading the active text cursor position (`CaretAnchor`) for Revolver.
2. **Input Monitoring (optional):** Used only when global shortcut or Shake Wheel gesture triggers are enabled.

If you rebuild or update PasteArc locally without an Apple Developer ID certificate, toggle PasteArc off and back on in Accessibility settings if direct paste stops responding.

## Core Workflows

### 1. Main Stage & Views
- Open Main Stage using your configured global hotkey or the Menu Bar icon.
- Switch between **Horizontal Cards**, **Compact List**, and **Split List + Live Preview**.
- Customize your look anytime in **Settings → Appearance**: choose **Liquid Glass** or **Solid** surfaces and **System / Light / Dark** themes.
- Start typing immediately for instant SQLite FTS5 full-text search across English, Persian, Arabic, CJK, and European scripts.
- Press **Return** to paste the selected clip, or **Escape** to dismiss.

### 2. Revolver Quick-Picker (`⌃⌥V`)
- Trigger Revolver while typing in any text field to summon a compact quick-picker anchored right beside your text caret.
- If no text input is focused, Revolver opens cleanly in the **center of your active screen**.

### 3. Pin to Air (Floating Clips)
- Pin any text, code snippet, image, or color swatch as an always-on-top translucent card.
- Enable **Ghost Mode** to make floating cards click-through and hold **`⌥` (Option)** to peek or interact.

### 4. Shake Wheel & Radial Morph
- Drag a clip and shake to open the 120Hz radial wheel with 51 native text, image, and file transforms (format conversion, Vision OCR, redaction, compression, sharing, and Quick Look).
- All animations automatically respect **macOS Reduce Motion**.

### 5. Paste Sequence, Form-Fill, Burn Copy & Finder Cut
- **Paste Sequence & Form-Fill:** Queue clips and step through them in order, or launch saved Form-Fill presets from the Menu Bar footer.
- **Burn Copy:** Copy a sensitive item that self-destructs after a single paste.
- **Finder Cut (`⌘X → ⌘V`):** Native file Cut & Move in Finder with Liquid Glass HUD feedback.

### 6. Privacy Shield & Biometric Lock
- Passwords, API keys, OTPs, and concealed pasteboard types are automatically quarantined in the **RAM-only Ephemeral Vault** and auto-expire without touching disk.
- Enable **Touch ID** lock or one-click **Presentation Mode** in Settings.

## Updating PasteArc

- Open **Settings → General → Software Updates** (or `•••` → **Check for Updates…**) to check GitHub Releases on demand.
- If installed via Homebrew: `brew upgrade --cask arcsuite/tap/pastearc`.

## Troubleshooting & Zero-PII Diagnostics

- **Direct Paste Not Working:** Confirm PasteArc is enabled under `System Settings → Privacy & Security → Accessibility`.
- **Automatic Database Recovery:** If macOS loses power unexpectedly, PasteArc verifies SQLite integrity on launch, quarantines any corrupted file safely, and restores a clean WAL store.
- **Diagnostics Export:** Export a local, zero-PII diagnostic bundle containing system versions and health metrics—never your clipboard contents.
