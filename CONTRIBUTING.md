# Contributing to PasteArc

Thank you for your interest in **PasteArc**! PasteArc is a free, open-source native Swift 6 macOS clipboard studio built by **ArcSuite** under the **GNU General Public License v3.0 (GPLv3)**.

## How to Contribute

PasteArc is maintained as a **solo-authored codebase** to preserve a cohesive architectural vision and clean copyright ownership. Because of this:

- **Bug reports, crash details, and feature suggestions are very welcome** via GitHub Issues.
- **External code pull requests are not merged** into this repository. You are always free to fork the repository and build your own modifications under the terms of the GPLv3 license.

## Building & Verifying Locally

If you want to inspect, audit, or build PasteArc from source:

- **macOS 14.0+ (Apple Silicon `arm64`)**
- **Xcode 16+ / Swift 6.0** (or Apple Command Line Tools with Swift 6)

```bash
git clone git@github.com:arcsuite/pastearc.git
cd pastearc
bash Scripts/bundle_app.sh
bash Scripts/verify_all.sh
```

`Scripts/verify_all.sh` runs the full quality gate, including strict 11-module dependency checks, zero-warning release compilation, and all `PasteArcReliabilityVerifier` suites.

## License

PasteArc is distributed under the **GNU General Public License v3.0 (GPLv3)** — see [LICENSE](LICENSE) for details.
