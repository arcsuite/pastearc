# Changelog

All notable changes to **PasteArc** are documented in this file.
The format follows [Keep a Changelog](keepachangelog.com) and Semantic Versioning (`MAJOR.MINOR.PATCH`).

## [1.0.0] - Unreleased (Release Candidate)

### Architecture & Core Engine
- **11-Module Swift 6.0 Architecture**: Strict layer boundaries across `CoreModels`, `PrivacyShield`, `StorageEngine`, `ClipboardEngine`, `ContentIntelligence`, `PasteDispatch`, `AppCore`, `DesignSystem`, `PlatformServices`, `PasteArcApp`, and `ReliabilityVerifier` with zero external dependencies.
- **SRP Orchestrators**: Dedicated `RadialMorphOrchestrator` (core, file transforms, image transforms) and `PasteSequenceOrchestrator` decoupled from `AppCoordinator`.
- **SQLite + WAL + FTS5 Storage Engine**: Self-healing corruption recovery with quarantine backup, sub-6ms FTS5 multilingual search across 10,000+ clips, and ~68 MB peak RSS under full stress load.
- **Zero-Telemetry Privacy Shield**: 100% offline execution, sensitive secret detection across world scripts, Keychain-backed encrypted backup storage, Biometric authentication, and zero-PII `DiagnosticsExporter`.

### User Experience & Interaction
- **120Hz Revolver Quick-Picker**: Caret-anchored popover with automatic screen-center fallback when no text input is active, 4-phase reliability state machine, and deterministic keyboard/scroll routing.
- **Shake Wheel & Radial Morph**: Dual-axis 120Hz radial gesture wheel with contextual L1/L2 action taxonomy and 51 native text, image, and file transforms.
- **Horizontal Cards View**: Native trackpad horizontal-only scroll policy (ignoring vertical trackpad gestures and Up/Down arrows while preserving mouse wheel ergonomics).
- **FocusPasteCore 5-Tier Dispatch**: Reliable paste routing across native AppKit, SwiftUI, Electron, terminal, and browser apps.
- **Paste Sequence**: Ordered multi-clip sequential pasting without intrusive inline Revolver overlays.

### Quality Assurance & Release Engineering
- **Automated Quality Gate (`Scripts/verify_all.sh`)**: Enforces module import boundaries, zero-warning Swift 6 release builds, 12 Reliability/Chaos/Stress Verifier suites (303 assertions), and XCTest execution.
- **10,000-Clip Stress Benchmark (Suite 11)**: Verifies FTS5 latency, `ClipProjectionCache` typing responsiveness, 1,000 concurrent queue operations, 10,000 120Hz frames, 500 Revolver race guards, and 200 XPC barriers.
- **Direct Distribution Release Pipeline (`Scripts/release_notarize.sh`)**: Automated Hardened Runtime signing, dSYM symbol archival, ZIP + DMG packaging, SHA-256 checksums, and Apple Notary Service submission/stapling.
