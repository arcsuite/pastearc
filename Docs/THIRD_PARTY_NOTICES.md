# Third-Party Software & Dependency Notices

**PasteArc** links primarily against first-party Apple macOS system frameworks (`SwiftUI`, `AppKit`, `Foundation`, `CoreGraphics`, `CoreImage`, `Vision`, `VisionKit`, `LocalAuthentication`, `Security`, `CoreSpotlight`, `QuickLookUI`, `AVFoundation`, `EventKit`, and system `libsqlite3`) and includes the following permissive open-source packages (zero copyleft / GPL dependencies):

## Embedded MIT & Permissive Open-Source Packages

### 1. Sparkle (v2.11.0)
- **Purpose:** Signed Direct Distribution software update framework (`Sparkle.framework`).
- **Source:** https://github.com/sparkle-project/Sparkle
- **License:** MIT License (Copyright © 2006–2026 Andy Matuschak and Sparkle Project contributors).

### 2. HighlightSwift (v0.0.3)
- **Purpose:** Native `NSAttributedString` syntax highlighting for code clips in Split Preview and Content Lens.
- **Source:** https://github.com/LZhenHong/HighlightSwift
- **License:** MIT License (Copyright © 2026 Eden).
- **Bundled Upstream Assets:** Includes `highlight.js` language grammars and themes distributed under the BSD 3-Clause License (Copyright © 2006 Ivan Sagalaev and highlight.js contributors).

### 3. MarkdownUI (`swift-markdown-ui`, v2.4.1)
- **Purpose:** Native SwiftUI Markdown rendering for structured text clips in Split Preview and Content Lens.
- **Source:** https://github.com/gonzalezreal/swift-markdown-ui
- **License:** MIT License (Copyright © 2020 Guillermo Gonzalez).
- **Transitive Permissive Dependencies:**
  - `swift-cmark` (v0.9.0) — BSD 2-Clause / MIT-compatible License (https://github.com/swiftlang/swift-cmark).

## Supply-Chain & License Audit Status
- Copyleft (GPL/AGPL/LGPL) obligations: **None**
- All external packages are permissive (MIT / BSD) and fully compatible with commercial Direct Distribution.
