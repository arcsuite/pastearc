# Third-Party Software & Dependency Notices

**PasteArc** is licensed under the **GNU General Public License v3.0 (GPLv3)** and links primarily against first-party Apple macOS system frameworks (`SwiftUI`, `AppKit`, `Foundation`, `CoreGraphics`, `CoreImage`, `Vision`, `VisionKit`, `LocalAuthentication`, `Security`, `CoreSpotlight`, `QuickLookUI`, `AVFoundation`, `EventKit`, and system `libsqlite3`).

It also bundles the following permissive, GPLv3-compatible open-source packages:

## Bundled Permissive Open-Source Packages

### 1. HighlightSwift (v0.0.3)
- **Purpose:** Native `NSAttributedString` syntax highlighting for code clips in Split Preview and Content Lens.
- **License:** MIT License (Copyright © 2026 Eden).
- **Bundled Upstream Assets:** Includes `highlight.js` language grammars and themes distributed under the BSD 3-Clause License (Copyright © 2006 Ivan Sagalaev and highlight.js contributors).

### 2. MarkdownUI (`swift-markdown-ui`, v2.4.1)
- **Purpose:** Native SwiftUI Markdown rendering for structured text clips in Split Preview and Content Lens.
- **License:** MIT License (Copyright © 2020 Guillermo Gonzalez).
- **Transitive Permissive Dependencies:**
  - `swift-cmark` (v0.9.0) — BSD 2-Clause / MIT-compatible License.

### 3. Sparkle (`Sparkle.xcframework`, v2.11.0)
- **Purpose:** Optional signed update framework retained for future notarized/Sparkle-enabled builds (`PasteArc` defaults to on-demand GitHub Releases checks in open-source builds).
- **License:** MIT License (Copyright © 2006–2026 Andy Matuschak and Sparkle Project contributors).

## License Compatibility Summary
All bundled third-party dependencies use permissive licenses (MIT / BSD 2-Clause / BSD 3-Clause) that are fully compatible with **GNU GPLv3**.
