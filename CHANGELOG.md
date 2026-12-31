# Changelog

All notable changes to **PasteArc** are documented in this file.  
The format follows Keep a Changelog and Semantic Versioning (`MAJOR.MINOR.PATCH`).

## [1.1.0] - Architecture Hardening, Multilingual Search & Accessibility Pass

### Architecture & Windowing
- **Unified Window & Input Arbitration:** Introduced `WindowRoleRegistry`, `GlobalInputArbiter`, `ModalPresentationHelper`, and `CoordinatorEvents` so Quick Look previews, Share sheets, dialogs, Shake Wheel, Revolver, Air Clips, and Main Stage always maintain crisp z-order without ever falling behind PasteArc panels.
- **Shake Wheel Drag-Badge & Positioning Optimization:** Refined cursor-relative pill positioning, clamping, and morph transitions across multi-display and Full-Screen Spaces.
- **Content Lens State Isolation:** Fixed stale translation sheet state when switching rapidly between clips (`showTranslationSheet` now resets cleanly on item change).

### Global Multilingual Search
- **Automatic Wrong-Keyboard-Layout Recovery:** Expanded `FuzzySearchEngine` beyond Persian ↔ English to cover **Arabic ↔ English**, **Russian (ЙЦУКЕН) ↔ English**, and **Hebrew ↔ English** with script-gated matching (zero cross-script false positives; `44.05 ms` multilingual scan across 1,500 clips).

### Settings, Modals, Sensory Feedback & Onboarding
- **Full Settings Audit:** Audited and hardened every section across General, Appearance, Revolver, Shake Wheel, Pin to Air, Finder Cut, Shortcuts, Privacy, Storage, Backup, and Accessibility.
- **Reset Preferences Only (Keep Clips & Pinboards):** Added a non-destructive reset in **Settings → Storage → Reset & Clean Uninstall** that restores all preferences, shortcuts, rules, and visual settings to factory defaults while preserving clipboard history, Pinned items, Pinboards, media blobs, saved Sequences, and custom storage paths.
- **Modal, Confirmation & HIG Safety Hardening:** Upgraded `ModalPresentationHelper` to re-elevate alerts/file panels after `runModal()` starts, disarm accidental Return-key triggers on destructive buttons, guarantee `Esc` on `Cancel`, sync Light/Dark appearance, respect Screen Sharing Protection, and clean up window registry entries. Added missing confirmations for Shortcuts `Reset Defaults`, Shake Wheel category `Reset`, and Ignored Apps `Reset Defaults`, and migrated Trash `Empty Trash` from a floating `.confirmationDialog` to a native elevated alert.
- **Unified Procedural Sound & Cross-Channel Haptic Arbitration:** Unified `FeedbackSoundPlayer` into `RevolverSoundEngine`'s zero-allocation procedural PCM engine (replacing legacy macOS `Tink`/`Pop` system bleeps with bespoke studio glass-tap and tactile-lock tones), added a 40ms cross-channel Taptic arbitration gate in `HapticDetentEngine` so scrolling ticks never collide with confirm/delete pulses, removed unnecessary sidebar-tab haptics in Settings, fixed Subtle-mode Force Touch haptics across **Finder Cut** and **Burn Copy**, and wired global **Sound Effects** into **Finder Cut**, **Burn Copy**, and **Pin to Air** (keeping persisted Air Clip startup restore silent).
- **First-Run Experience (FRE) Polish:** Aligned Step 5 messaging to **Local-First** (reflecting optional daily `ETag`-cached GitHub update checks), added an optional **Launch PasteArc at login** toggle synced with `SMAppService`, and added a quick note on customizing Dock & Menu Bar icon visibility in Settings.

### Native macOS Accessibility
- **VoiceOver Pass Across 10 Interactive Views:** Added native `.accessibilityLabel`, `.accessibilityHint`, and `.accessibilityAddTraits` across Settings sections (including Sound Effects Volume and Trackpad Haptic Feedback pickers), `UpdateSheetView`, `MarkdownPreviewView`, and `RichCodePreviewView`.

### Quality Assurance
- **Expanded Automated Quality Gate:** Added Sections `18I`, `18J`, and `18K` regression assertions covering multilingual keyboard fallback, `ResetPreferencesOnly`, FRE alignment, Content Lens sheet reset, modal HIG safety, unified procedural audio, Taptic arbitration, and VoiceOver labels — reaching **1,031 / 1,031 assertions PASS** with **0 Swift 6 compiler warnings**.

## [1.0.0] - Open-Source Release (ArcSuite / GNU GPLv3)

### Open-Source & Distribution
- **GNU GPLv3 Open-Source Release:** Published under the **ArcSuite** organization (`arcsuite/pastearc`) as 100% free, open-source software with zero accounts, zero paywalls, and zero telemetry.
- **On-Demand GitHub Releases Updater:** User-initiated SemVer update checker against GitHub Releases with one-click Homebrew upgrade command copy (`brew upgrade --cask arcsuite/tap/pastearc`).
- **Automated Open-Source Release Pipeline (`Scripts/release_github.sh`):** Packages arm64 DMG, generates `SHA256SUMS.txt`, and prepares clean GitHub Release assets.

### Architecture & Core Engine
- **11-Module Swift 6.0 Architecture:** Strict acyclic dependency boundaries across `CoreModels`, `PrivacyShield`, `StorageEngine`, `ClipboardEngine`, `ContentIntelligence`, `PasteDispatch`, `AppCore`, `DesignSystem`, `PlatformServices`, `PasteArcApp`, and `ReliabilityVerifier`.
- **SQLite + WAL + FTS5 Storage Engine:** Self-healing corruption recovery with quarantine backup, `2.97 ms` median multilingual FTS5 search across 10,000+ clips, and `97.9 MB` peak RAM under full 10,000-clip + 16 MB blob stress load.
- **Zero-Telemetry Privacy Shield:** Local-first execution, RAM-only auto-expiring secret vault for passwords/API keys/OTPs, Touch ID lock, Presentation Mode, Keychain-backed encrypted backups, and zero-PII `DiagnosticsExporter`.

### User Experience & Visual System
- **4-State Adaptive Visual System:** Seamless switching between **Liquid Glass** and **Solid** surfaces plus global **System / Light / Dark** appearance (`NSApp.appearance`).
- **Full-Screen Space Native:** Main Stage, Menu Bar popover, Revolver, Air Clips, and Full-Screen-safe `NativeMenuButton` context/dropdown menus float cleanly above Native Full-Screen and Split View apps.
- **120Hz Revolver Quick-Picker (`⌃⌥V`):** Caret-anchored popover with automatic screen-center fallback when no text field is active.
- **Pin to Air, Shake Wheel, Paste Sequence, Burn Copy & Finder Cut (`⌘X → ⌘V`):** Complete suite of native productivity workflows including 53 offline text, image, and file transforms plus Apple Silicon Vision OCR.

### Quality Assurance
- **Automated Quality Gate (`Scripts/verify_all.sh`):** Enforces module import boundaries, zero-warning Swift 6 release builds, coupling ceilings, and **22 `PasteArcReliabilityVerifier` suites (`946/946` assertions PASS)**.
