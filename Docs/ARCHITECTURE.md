# PasteArc Technical Architecture

**Target Platform:** macOS 14.0+ (Apple Silicon `arm64`) · **Language:** Swift 6.0 (Strict Concurrency) · **License:** GNU GPLv3

## 1. Strict 11-Module Acyclic Dependency Graph (DAG)

```text
                       ┌──────────────────┐
                       │   PasteArcApp    │  (@MainActor UI, Coordinator, NSPanels)
                       └────────┬─────────┘
         ┌──────────────────────┼──────────────────────┐
         ▼                      ▼                      ▼
 ┌────────────────┐     ┌──────────────┐       ┌──────────────┐
 │PlatformServices│────▶│   AppCore    │       │ DesignSystem │ (Zero domain deps)
 └───────┬────────┘     └──────┬───────┘       └──────────────┘
         │    ┌─────────┬──────┴──────┬───────────┐
         ▼    ▼         ▼             ▼           ▼
 ┌────────────┐ ┌──────────┐ ┌─────────────┐ ┌───────────┐ ┌──────────────┐
 │Clipboard   │ │Storage   │ │Content      │ │Paste      │ │PrivacyShield │
 │Engine      │ │Engine    │ │Intelligence │ │Dispatch   │ │(RAM-Only)    │
 └─────┬──────┘ └────┬─────┘ └──────┬──────┘ └─────┬─────┘ └──────┬───────┘
       └─────────────┴──────────────┼──────────────┴──────────────┘
                                    ▼
                             ┌────────────┐
                             │ CoreModels │  (Pure Sendable Value Types)
                             └────────────┘

  [PasteArcReliabilityVerifier] -> Direct verification of core modules (22 suites, 946+ assertions)
```

## 2. Single-Responsibility Module Boundaries

1. **CoreModels:** Pure `Sendable` value types (`ClipItem`, `Pinboard`, `RetentionPolicy`, `AirClipConfiguration`, `FinderCutPolicy`, `ContextPasteRule`, `ColorThemeMode`) with zero AppKit, SwiftUI, or SQLite dependencies.
2. **PrivacyShield:** Concealed/transient pasteboard filters, Ignored Apps rules, and offline secret pattern detection (JWTs, API keys, payment cards, OTPs, IBANs) held strictly in volatile RAM.
3. **StorageEngine:** `ClipStoring` protocol, native SQLite WAL + FTS5 search engine, SHA-256 content-addressed blob storage, `AES-256-GCM` encrypted backups, atomic trash operations, storage quotas, and Orphan GC.
4. **ClipboardEngine:** Adaptive low-power `NSPasteboard.changeCount` polling and multi-item `NSPasteboardItem` extraction.
5. **ContentIntelligence:** Offline intelligence including Color DNA (Hex/RGB/OKLCH + WCAG), URL tracking-parameter cleaning, JSON/SQL formatting, Apple Vision OCR, academic citation parsing, timestamp decoding, bilingual RTL/LTR fuzzy search, and Smart Merge.
6. **PasteDispatch:** `PasteDispatching` and `PasteboardWriting` protocols with deterministic `com.pastearc.internal` / `TransientType` tagging and 5-tier app compatibility timing profiles (`FocusPasteCore`).
7. **AppCore:** Window-independent coordination engines (`SurfaceArbitrator`, `TargetAppTracker`, `FocusHandoffEngine`, `PasteboardCoordinator`, `ClipProjectionCache`, `AirClipManagerCore`, `RevolverStateMachine`, `ShakeWheelStateMachine`, `SelectionAndPasteDecisionCore`, `CollectionFilterAndNavigationCore`, `CoordinatorPolicyCore`, `StageGeometryCore`).
8. **DesignSystem:** Visual tokens, typography scale, WCAG contrast palettes, adaptive **Liquid Glass / Solid** materials, **System / Light / Dark** appearance support, and Full-Screen-safe `NativeContextMenu` / `NativeMenuButton`.
9. **PlatformServices:** UI-independent macOS services (display geometry, file transforms, zero-PII diagnostics, Spotlight, Quick Look, Keychain, BiometricAuth, DeepLink).
10. **PasteArcApp:** SwiftUI/AppKit views and panel controllers (`AppCoordinator`, Main Stage, Revolver, Shake Wheel, Finder Cut, Pin to Air, Paste Sequence, Menu Bar, Settings, on-demand GitHub Releases updater).
11. **PasteArcReliabilityVerifier:** Standalone 22-suite reliability, chaos, cross-feature interaction, and 10,000-clip stress benchmark harness.

## 3. Single Authoritative Gateways & Anti-Regression Ratchets

Enforced automatically by `Scripts/verify_all.sh`:
- **`AppCore`-First Rule & Controller Line Ceilings:** New decision logic, geometry, or state machines must live in `Sources/AppCore` (zero `NSWindow`/`NSPanel` imports) and be verified in `ReliabilityVerifier`. Primary controllers enforce strict line ceilings (`AppCoordinator.swift <= 890`, `FloatingPanelController.swift <= 320`, `RadialMorphPanelController.swift <= 500`, `InlineGhostPanelController.swift <= 425`).
- **Surface Ownership (`SurfaceArbitrator.shared`):** All floating panels and Full-Screen-safe popovers coordinate focus and dismissal through one arbitrator.
- **Focus & Event Taps (`TargetAppTracker.shared` + `FocusHandoffEngine`):** Prevents scattered workspace observers (`<= 4`) or rogue `CGEvent.tapCreate` hooks (`<= 2`).
- **Clipboard Write Gateway (`PasteboardCoordinator.shared` / `SandboxPasteDispatcher`):** Direct `NSPasteboard.general` writes in `PasteArcApp` are forbidden so internal/transient markers are never dropped.

## 4. Concurrency & Network Invariants

- Swift 6 Strict Concurrency + `ExistentialAny` enabled across all targets.
- All disk I/O, SHA-256 hashing, SQLite queries, and Vision OCR run inside `actor`s off the main thread.
- Zero background network activity: the only network request in the entire codebase is the explicit, user-initiated GitHub Releases update check.
