# Security Policy

## Local-First & Zero-Telemetry Architecture

PasteArc is designed from the ground up as a **local-first, zero-telemetry macOS clipboard studio**:

- **Zero Telemetry & Zero Analytics:** PasteArc contains no analytics SDKs, no crash uploaders, no accounts, and no clipboard cloud sync.
- **Minimal Network Transparency (GitHub Releases Only):** The only outbound connection PasteArc ever makes is an optional daily (24-hour) `ETag`-cached check against the GitHub Releases API (`api.github.com`) for new open-source versions, plus downloading the release DMG and `SHA256SUMS.txt` only when you explicitly choose to install an update. Zero personal data, clipboard contents, or device identifiers are transmitted, and automatic update checks can be disabled anytime in **Settings → General → Software Updates**.
- **10-Second Code Verification:** Run `rg "URLSession" Sources/` to confirm that every network call in the codebase lives inside `SparkleUpdaterController.swift`.
- **RAM-Only Secret Vault:** Detected passwords, API keys, OTP codes, payment cards, and concealed clipboard items from password managers are held strictly in volatile memory (RAM) with configurable auto-expiry (default 45s), instant purge on Mac sleep/lock or quit, and are never written to SQLite, Spotlight, Pinboards, Air Clips, or Paste Sequence.
- **On-Device Intelligence:** Vision OCR, Color DNA, multilingual search, and offline macOS translation run locally on Apple Silicon.

## Code Signing & Verification (Ad-Hoc Releases)

PasteArc is distributed as free, open-source software under **GNU GPLv3** without a paid Apple Developer ID certificate. Because releases are ad-hoc signed rather than notarized by Apple, macOS Gatekeeper shows an "unidentified developer" warning on first launch when downloaded manually.

To verify and install safely:

1. **Recommended (Homebrew Tap):**
   ```bash
   brew install --cask arcsuite/tap/pastearc
   ```
   The cask verifies the DMG's SHA-256 checksum and removes the quarantine attribute automatically.
2. **Manual DMG + Checksum Verification:**
   Compare the downloaded DMG against `SHA256SUMS.txt` attached to the GitHub Release:
   ```bash
   shasum -a 256 -c SHA256SUMS.txt
   xattr -dr com.apple.quarantine /Applications/PasteArc.app
   ```
3. **Build from Source:**
   You can inspect the full Swift 6 source code and build `PasteArc.app` locally using `bash Scripts/bundle_app.sh`.

## Reporting a Vulnerability

If you discover a security vulnerability (such as secret-vault leakage, unintended persistence, or pasteboard race conditions), please report it privately:

- **GitHub Security Advisories:** Use the **Security → Advisories → Report a vulnerability** button on the `arcsuite/pastearc` repository.
- **Email:** `hello.arcsuite@gmail.com`

Please avoid opening public issues for undisclosed security vulnerabilities. We aim to acknowledge reports within 48 hours.
