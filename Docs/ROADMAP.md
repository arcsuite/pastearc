# PasteArc Roadmap

PasteArc is developed in the open under **ArcSuite** (`arcsuite/pastearc`, GNU GPLv3).

## Shipped — v1.0.0
- Native 11-module Swift 6 architecture (`macOS 14+`, Apple Silicon `arm64`)
- 4-state visual system (**Liquid Glass** / **Solid** + global **System / Light / Dark** appearance)
- Full-Screen Space native Main Stage, Menu Bar popover, Revolver (`⌃⌥V`), Pin to Air, Shake Wheel (51 transforms), Paste Sequence & Form-Fill, Burn Copy, and Finder Cut (`⌘X → ⌘V`)
- RAM-only Ephemeral Secret Vault (`PrivacyShield`), Touch ID lock, Presentation Mode, and AES-256-GCM encrypted backups
- Offline Apple Silicon Vision OCR, Color DNA, syntax highlighting, Markdown preview, and bilingual RTL/LTR FTS5 search
- On-demand GitHub Releases update checker & Homebrew Cask distribution
- 22-suite `PasteArcReliabilityVerifier` (`946+` assertions, `97.9 MB` peak RAM at 10,000 clips)

## Planned — v1.1 (Community & Polish)
- Official Homebrew Tap (`arcsuite/homebrew-tap`) with automated Cask bump workflow on tagged releases
- Expanded Localization (`Localizable.xcstrings`) contributions from the community
- Custom user-scriptable transform hooks (local-only, sandboxed) for Shake Wheel
- Additional Smart Pinboard filters (by file type, domain, and regex)

## Planned — v1.2 (Power-User Workflows)
- Optional encrypted peer-to-peer local network clipboard handoff (strictly opt-in, zero cloud servers)
- Raycast / Alfred / Apple Shortcuts deep-link action packs
- Automated GitHub Actions release artifact & checksum attestation

Have an idea or feature request? Open an Issue or Discussion on `arcsuite/pastearc`.
