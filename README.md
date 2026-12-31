<div align="center">

<img src="Website/assets/app-icon.png" alt="PasteArc App Icon" width="128" height="128" />

# PasteArc

**The Native Swift 6 Clipboard Studio for macOS**  
*Liquid Glass · 120Hz ProMotion · 0% Idle CPU · Local-First · Free & Open Source*

`v1.1.0` · `macOS 14+ (Apple Silicon)` · `Swift 6.0 Strict` · `GNU GPLv3` · `Zero Telemetry` · `1,031 / 1,031 Automated Assertions`

[Features](#core-features) · [Showcase](#visual-showcase) · [Performance](#verified-performance) · [Privacy](#privacy-by-architecture) · [Installation](#installation) · [Shortcuts](#keyboard-shortcuts) · [Architecture](Docs/ARCHITECTURE.md)

<br />

<img src="Website/assets/og-card.png" alt="PasteArc Clipboard Studio Overview" width="840" />

</div>

---

## Why PasteArc?

Most clipboard managers force a trade-off: pay a recurring subscription for a closed-source app that phones home, or live with a sluggish Electron wrapper that burns RAM and breaks over Full-Screen Spaces.

**PasteArc** is engineered from the ground up in **100% native Swift 6, AppKit, and SwiftUI** as a precision macOS instrument. No Electron. No cloud accounts. No telemetry. No subscriptions.

| Capability | PasteArc | Typical Paid / Electron Managers |
| :--- | :---: | :---: |
| **Native Swift 6 & AppKit/SwiftUI** | Yes (`0%` idle CPU) | Often Electron / WebView |
| **Full-Screen Space Native** | Floats above Full-Screen & Split View | Frequently switches Spaces |
| **RAM-Only Secret Vault** | Auto-expiring volatile RAM (never disk) | Often logged or basic ignore list |
| **Global Wrong-Keyboard Search** | EN ↔ FA / AR / RU / HE auto-recovery | ASCII-only or basic substring |
| **On-Device Vision OCR & Content Lens** | 100% local on Apple Silicon | Cloud API or unavailable |
| **Visual System & Accessibility** | Liquid Glass + Solid · Native VoiceOver | Single static theme |
| **Price & License** | **Free & Open Source (GNU GPLv3)** | Paid subscription / Closed source |

---

## Visual Showcase

<div align="center">

| **Revolver Quick-Picker (`⌃⌥V`)** | **Pin to Air (Floating Clips)** | **Shake Wheel (53 Radial Transforms)** |
| :---: | :---: | :---: |
| <img src="Website/assets/showcase/revolver.png" alt="PasteArc Revolver Quick-Picker" width="280" /> | <img src="Website/assets/showcase/pin-to-air.png" alt="PasteArc Pin to Air" width="280" /> | <img src="Website/assets/showcase/shake-wheel.png" alt="PasteArc Shake Wheel" width="280" /> |
| *Caret-anchored instant paste wheel right beside your active text cursor* | *Float any clip as an always-on-top card with Ghost Mode & `⌥` peek* | *Drag & shake to morph formats, extract links, run OCR, or pin* |

</div>

---

## Core Features

### Multi-Surface Native Workspace
- **Main Stage & Views:** Switch effortlessly between **Horizontal Cards**, **Compact List**, and **Split List + Live Preview** with **Pinboards**, **Smart Pinboards**, **Groups**, **Timeline** scrubber, **New Snippet** library, and Multi-Select **Smart Merge**.
- **Global Multilingual Fuzzy Search:** Instant FTS5 + typo-tolerant search across Latin, Persian, Arabic, Cyrillic, Hebrew, Greek, Devanagari, and CJK — including automatic **wrong-keyboard-layout recovery** (English ↔ Persian, Arabic, Russian ЙЦУКЕН, and Hebrew).
- **4-State Adaptive Visual System:** Seamlessly toggle between **Liquid Glass** and **Solid** surfaces paired with global **System / Light / Dark** appearance across every window, popover, HUD, and Full-Screen-safe native context menu.
- **Full-Screen Space Native:** Main Stage, Menu Bar popover, Revolver, Air Clips, Quick Look previews, and context menus float cleanly above macOS Native Full-Screen and Split View apps without Space jumps.

### Precision Speed Tools
- **Revolver (`⌃⌥V`) & Inline Hook:** Summon a 120Hz quick-picker anchored directly beside your active text caret (with automatic screen-center fallback) plus an optional subtle Inline Text-Box Hook.
- **Pin to Air & Ghost Air:** Detach any text, code snippet, image, or color swatch into a translucent always-on-top floating reference card with click-through Ghost Mode and `⌥` hover peek.
- **Shake Wheel & Radial Morph:** Drag a clip and shake to trigger **53 native, offline transformations** — format conversion, JSON/SQL pretty-printing, URL tracker stripping, PII redaction, compression, Quick Look, and more.
- **Paste Sequence & Form-Fill:** Queue multiple clips and paste them sequentially into forms or spreadsheets, with reusable Form-Fill presets right from the Menu Bar.
- **Ghost Type:** Type clipboard text directly into password fields, terminals, or web forms that block standard `⌘V` paste.
- **Burn Copy & Finder Cut (`⌘X → ⌘V`):** One-time self-destructing clipboard copy and native macOS Finder file Cut & Move with Liquid Glass HUD feedback.

### On-Device Intelligence & Quick Actions
- **Content Lens:** Live syntax highlighting (`HighlightSwift`), native Markdown preview (`MarkdownUI`), **Color DNA** analysis (Hex / RGB / OKLCH + WCAG contrast), timestamp decoding, and academic citation detection.
- **Apple Silicon Vision OCR & Contextual Micro-Tools:** Extract text from screenshots locally, **Quick Edit** any clip in place, **Translate Offline** (macOS 15+), **Speak Clip** (Read Aloud with automatic language detection), **Quick Look**, and native **Share Sheet**.
- **Pause & Play, Presenting Mode & Native Accessibility:** Pause capture with one click, hide previews during screen sharing, and navigate smoothly with native macOS **VoiceOver** labels and keyboard focus.

---

## Verified Performance

Every release is gated by `PasteArcReliabilityVerifier` — a 22-suite automated reliability, chaos, and 10,000-clip stress benchmark suite:

| Metric | Verified Result |
| :--- | :--- |
| **Peak RAM under Stress (10,000 clips + 16 MB binary blobs)** | **`97.9 MB`** |
| **SQLite FTS5 Multilingual Search (Median Latency)** | **`2.97 ms`** |
| **Multilingual Typo + Wrong-Layout Fuzzy Scan (1,500 clips)** | **`44.05 ms`** |
| **120Hz Radial Hit-Testing Budget** | **`0.03 µs / frame`** |
| **Automated Reliability & Chaos Assertions** | **`1,031 / 1,031 PASS`** |
| **Compiler Warnings (Swift 6 Strict Concurrency)** | **`0`** |

---

## Privacy by Architecture

PasteArc is built so you never have to "trust" a privacy promise — you can verify it directly in the Swift 6 source code:

- **Zero Telemetry & Zero Accounts:** No analytics SDKs, no crash uploaders, no cloud sync, no user tracking.
- **RAM-Only Ephemeral Secret Vault (`PrivacyShield`):** Automatically detects passwords, API keys, JWTs, OTPs, payment cards, IBANs, and password-manager concealed types (`org.nspasteboard.ConcealedType`). Secrets live strictly in volatile RAM with configurable auto-expiry (default 45s), instant purge on Mac sleep/lock or quit, and are never written to SQLite, Spotlight, Pinboards, Air Clips, or Paste Sequence.
- **Ignored Apps, Safe Mode & Universal Clipboard Control:** Exclude sensitive apps, enable Safe Mode for Adobe Creative Cloud & Excel, and optionally ignore Universal Clipboard transfers from iPhone/iPad.
- **Encrypted Backups & Non-Destructive Reset:** Export/import AES-GCM passphrase-encrypted backups (with optional Keychain passphrase storage) and use **Reset Preferences Only** anytime without losing a single clip or Pinboard.
- **Touch ID Lock & Presentation Mode:** Protect sensitive vaults with biometric authentication and hide clipboard previews during screen sharing with one click.
- **Network Transparency (GitHub Releases only):** The only outbound connection PasteArc ever makes is an optional daily `ETag`-cached check against the GitHub Releases API (`api.github.com`) for new releases (plus DMG + `SHA256SUMS.txt` download only when you choose to install an update). Zero personal data or identifiers are sent, and automatic checks can be disabled anytime in **Settings → General → Software Updates**.
- **Accessibility Transparency (Zero Keylogging):** Accessibility permission is used solely to read the active text-field caret position for Revolver/Inline Hook and dispatch `⌘V` when you trigger a paste — PasteArc never installs a global keylogger (`CGEventTap` is not used).
- **10-Second Verification:** Run `rg "URLSession" Sources/` to verify that every network call in the entire codebase lives inside `SparkleUpdaterController.swift`.

See [Docs/PRIVACY_POLICY.md](Docs/PRIVACY_POLICY.md) and [SECURITY.md](SECURITY.md) for full details.

---

## Installation

### Option 1: Homebrew (Recommended)

Installs the latest signed release, verifies its SHA-256 checksum, and removes the macOS quarantine attribute automatically:

```bash
brew install --cask arcsuite/tap/pastearc
```

To update later:

```bash
brew upgrade --cask arcsuite/tap/pastearc
```

### Option 2: Direct DMG Download

1. Download `PasteArc-v<version>-arm64.dmg` and `SHA256SUMS.txt` from the **Releases** tab of `arcsuite/pastearc`.
2. Verify the checksum (optional, recommended):
   ```bash
   shasum -a 256 -c SHA256SUMS.txt
   ```
3. Drag **PasteArc.app** into `/Applications`.
4. Because PasteArc is free open-source software distributed without a paid Apple Developer ID certificate, clear the quarantine flag once in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/PasteArc.app
   ```
   *(Or open **System Settings → Privacy & Security → Open Anyway**.)*

### Option 3: Build from Source

Requires **macOS 14.0+ (Apple Silicon)** and **Xcode 16+ / Swift 6**:

```bash
git clone https://github.com/arcsuite/pastearc.git
cd pastearc
bash Scripts/bundle_app.sh
```

Run the full quality gate & 22-suite reliability verifier:

```bash
bash Scripts/verify_all.sh
```

---

## Keyboard Shortcuts

| Action | Default Shortcut |
| :--- | :--- |
| **Toggle Main Stage** | Configurable in **Settings → Shortcuts** |
| **Revolver Quick-Picker** | `⌃⌥V` |
| **Paste Selected Clip** | `Return` |
| **Browse Horizontal Cards** | `←` / `→` or Horizontal Trackpad Swipe |
| **Instant Filter / Search** | Start typing anywhere in Main Stage |
| **Dismiss Active Surface** | `Esc` |
| **Finder File Cut & Move** | `⌘X` → `⌘V` *(when enabled)* |
| **Peek Ghost Air Clip** | Hold `⌥` over floating card |

---

## Updating

- Open **Settings → General → Software Updates** (or the `•••` menu → **Check for Updates…**) to check GitHub Releases on demand.
- Or run `brew upgrade --cask arcsuite/tap/pastearc`.

---

## Documentation

- [User Guide](Docs/USER_GUIDE.md) — Permissions, workflows, and troubleshooting
- [Technical Architecture](Docs/ARCHITECTURE.md) — 11-module Swift 6 acyclic DAG & anti-regression guardrails
- [Privacy Policy](Docs/PRIVACY_POLICY.md) — Local-first data & RAM-only secret vault guarantees
- [Security Policy](SECURITY.md) — Verification, ad-hoc signing, and vulnerability reporting
- [Contributing Guide](CONTRIBUTING.md) — Local dev workflow and PR quality gate
- [Release Runbook](Docs/RELEASE_RUNBOOK.md) — Building and publishing GitHub Releases & Homebrew Casks
- [Changelog](CHANGELOG.md) — Release history

---

## Part of ArcSuite

**PasteArc** is crafted by **ArcSuite** (`arcsuite`) — a family of fast, local-first, native macOS utilities built for Apple Silicon.

- **License:** [GNU General Public License v3.0 (GPLv3)](LICENSE)
- **Contact:** `hello.arcsuite@gmail.com`
