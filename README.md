# PasteArc

**The native Swift 6 clipboard manager for macOS — Liquid Glass, 120Hz ProMotion, 0% idle CPU, 100% offline, zero subscriptions.**

Built by **ArcSuite** (`arcsuite/pastearc`) and licensed under **GNU GPLv3**.

## Why PasteArc

- **100% Native Swift 6 & AppKit/SwiftUI** — No Electron, no webviews, no background bloat.
- **4-State Polished Visual System** — Switch seamlessly between **Liquid Glass** and **Solid** surfaces, plus **System / Light / Dark** themes across every window, popover, HUD, and Full-Screen-safe context menu.
- **Verified Performance** — `98.9 MB` peak RAM at 10,000 clips + 16 MB binary blobs, `2.97 ms` median SQLite FTS5 search, `0.03 µs/frame` 120Hz radial hit-testing, and `943+` automated reliability & chaos assertions.
- **Privacy First** — Zero telemetry, zero accounts, RAM-only auto-expiring secret vault for passwords/API keys/OTPs, Touch ID lock option, and one-click Presentation Mode.
- **Full-Screen Space Native** — Main Stage, Menu Bar popover, Revolver, Air Clips, and all context/dropdown menus float cleanly above Native Full-Screen & Split View apps without Space switching.

## Core Capabilities

- **Main Stage:** Horizontal Cards, Compact List, and Split List + Live Preview views, bilingual RTL/LTR fuzzy search, Pinboards & Smart Pinboards, Time Machine scrubber, and Multi-Select Smart Merge.
- **Revolver (`⌃⌥V`):** Caret-anchored instant paste wheel right beside your active text field, plus optional subtle Inline Text-Box Hook.
- **Pin to Air:** Float any clip (text, code, image, color swatch) as an always-on-top translucent card with Ghost Mode and `⌥` peek.
- **Paste Sequence & Form-Fill:** Queue multiple clips and step through them in order with reusable saved Form-Fill presets.
- **Shake Wheel:** Drag any clip and shake to morph formats, extract links/emails, transform text, or pin to Air.
- **Burn Copy & Finder Cut (`⌘X → ⌘V`):** One-time self-destructing clipboard copy and native Finder file Cut & Move with Liquid Glass HUDs.
- **On-Device Vision OCR & Content Lens:** Offline Apple Silicon text extraction from images/screenshots, Color DNA analysis, and citation detection.

## Installation

### Option 1: Homebrew (Recommended)

Installs the latest release, verifies its SHA-256 checksum, and removes the macOS quarantine attribute automatically:

```bash
brew install --cask arcsuite/tap/pastearc
```

To update later:

```bash
brew upgrade --cask arcsuite/tap/pastearc
```

### Option 2: Direct DMG Download

1. Download `PasteArc-v<version>-arm64.dmg` and `SHA256SUMS.txt` from the **Releases** page of `arcsuite/pastearc`.
2. Drag **PasteArc.app** into `/Applications`.
3. Because PasteArc is free open-source software without a paid Apple Developer ID certificate, run this once in Terminal to allow macOS Gatekeeper to open it:

```bash
xattr -dr com.apple.quarantine /Applications/PasteArc.app
```

*(Or open System Settings → Privacy & Security → **Open Anyway**.)*

### Option 3: Build from Source

Requires macOS 14+ (Apple Silicon) and Xcode 16+ / Swift 6:

```bash
git clone git@github.com:arcsuite/pastearc.git
cd pastearc
bash Scripts/bundle_app.sh
```

Run the full 22-suite reliability & 10,000-clip stress verifier:

```bash
swift build --disable-sandbox --build-path /tmp/pastearc-release-build -c release --product PasteArcReliabilityVerifier
/tmp/pastearc-release-build/release/PasteArcReliabilityVerifier --stress
```

## Updating

- Open **Settings → General → Software Updates** (or the `•••` menu → **Check for Updates…**) to check GitHub Releases on demand.
- Or run `brew upgrade --cask arcsuite/tap/pastearc`.

## More Native Mac Apps from ArcSuite

PasteArc is part of **ArcSuite** — a family of fast, offline-first, native macOS utilities crafted for Apple Silicon. Explore the full suite on the `arcsuite` GitHub organization.

## License

PasteArc is free and open-source software licensed under the **GNU General Public License v3.0 (GPLv3)**. See [LICENSE](LICENSE) for full terms.

Contact: `hello.arcsuite@gmail.com`
