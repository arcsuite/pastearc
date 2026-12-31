# Changelog

All notable changes to **PasteArc** are documented in this file.  
The format follows Keep a Changelog and Semantic Versioning (`MAJOR.MINOR.PATCH`).

## [1.0.0] - Open-Source Release (ArcSuite / GNU GPLv3)

### Open-Source & Distribution
- **GNU GPLv3 Open-Source Release:** Published under the **ArcSuite** organization (`arcsuite/pastearc`) as 100% free, open-source software with zero accounts, zero paywalls, and zero telemetry.
- **On-Demand GitHub Releases Updater:** User-initiated SemVer update checker against GitHub Releases with one-click Homebrew upgrade command copy (`brew upgrade --cask arcsuite/tap/pastearc`).
- **Automated Open-Source Release Pipeline (`Scripts/release_github.sh`):** Packages arm64 DMG, generates `SHA256SUMS.txt`, and prepares clean GitHub Release assets.

### Architecture & Core Engine
- **11-Module Swift 6.0 Architecture:** Strict acyclic dependency boundaries across `CoreModels`, `PrivacyShield`, `StorageEngine`, `ClipboardEngine`, `ContentIntelligence`, `PasteDispatch`, `AppCore`, `DesignSystem`, `PlatformServices`, `PasteArcApp`, and `ReliabilityVerifier`.
- **SQLite + WAL + FTS5 Storage Engine:** Self-healing corruption recovery with quarantine backup, `2.97 ms` median multilingual FTS5 search across 10,000+ clips, and `97.9 MB` peak RAM under full 10,000-clip + 16 MB blob stress load.
- **Zero-Telemetry Privacy Shield:** 100% offline execution, RAM-only auto-expiring secret vault for passwords/API keys/OTPs, Touch ID lock, Presentation Mode, Keychain-backed encrypted backups, and zero-PII `DiagnosticsExporter`.

### User Experience & Visual System
- **4-State Adaptive Visual System:** Seamless switching between **Liquid Glass** and **Solid** surfaces plus global **System / Light / Dark** appearance (`NSApp.appearance`).
- **Full-Screen Space Native:** Main Stage, Menu Bar popover, Revolver, Air Clips, and Full-Screen-safe `NativeMenuButton` context/dropdown menus float cleanly above Native Full-Screen and Split View apps.
- **120Hz Revolver Quick-Picker (`⌃⌥V`):** Caret-anchored popover with automatic screen-center fallback when no text field is active.
- **Pin to Air, Shake Wheel, Paste Sequence, Burn Copy & Finder Cut (`⌘X → ⌘V`):** Complete suite of native productivity workflows including 51 offline text, image, and file transforms plus Apple Silicon Vision OCR.

### Quality Assurance
- **Automated Quality Gate (`Scripts/verify_all.sh`):** Enforces module import boundaries, zero-warning Swift 6 release builds, coupling ceilings, and **22 `PasteArcReliabilityVerifier` suites (`946/946` assertions PASS)**.
