# Contributing to PasteArc

Thank you for your interest in contributing to **PasteArc**! PasteArc is an open-source, native Swift 6 macOS clipboard manager built by **ArcSuite** under the **GNU General Public License v3.0 (GPLv3)**.

## Prerequisites

- **macOS 14.0+ (Apple Silicon `arm64`)**
- **Xcode 16+ / Swift 6.0** (or Apple Command Line Tools with Swift 6)

## Local Development Workflow

1. Fork and clone the repository:
   ```bash
   git clone git@github.com:arcsuite/pastearc.git
   cd pastearc
   ```
2. Build and bundle `PasteArc.app`:
   ```bash
   bash Scripts/bundle_app.sh
   ```
3. Run the full quality gate before opening a pull request:
   ```bash
   bash Scripts/verify_all.sh
   ```
   This verifies:
   - Strict 11-module acyclic dependency boundaries (DAG)
   - Zero production `try!`, `print(`, or `TODO`/`FIXME` hygiene issues
   - Coupling ceilings on `PasteArcApp` window controllers (new domain logic belongs in `Sources/AppCore`)
   - Release-mode Swift 6 compilation with zero warnings
   - All 22 `PasteArcReliabilityVerifier` suites (`946+` assertions) and unit tests

## Architectural Rules

Please keep pull requests aligned with [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md):

- **Core Logic in `AppCore` / Domain Modules:** Keep state machines, filtering, and geometry pure and testable outside AppKit/SwiftUI views.
- **Zero Telemetry & Offline-First:** Never add analytics SDKs, crash uploaders, or unrequested background network requests.
- **Privacy Shield Invariants:** Secrets (passwords, API keys, OTPs, concealed pasteboard types) must remain strictly RAM-only and never touch SQLite, Spotlight, or disk.
- **Full-Screen Space Safety:** Any new floating panel or context menu must use `SurfaceArbitrator` and float cleanly above Native Full-Screen spaces.

## License

By submitting a pull request, you agree that your contributions will be licensed under the **GNU General Public License v3.0 (GPLv3)** as specified in [LICENSE](LICENSE).
