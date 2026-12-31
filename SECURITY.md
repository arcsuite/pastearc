# Security Policy

## Local-First & Zero-Telemetry Architecture

PasteArc is designed from the ground up as a **100% offline, local-first macOS clipboard manager**:

- **Zero Telemetry & Zero Analytics:** PasteArc contains no analytics SDKs, no crash uploaders, no accounts, and no background network polling.
- **On-Demand Update Check Only:** The only network request PasteArc can make is an explicit, user-initiated check against GitHub Releases when you click **Check for Updates…** in Settings or the Workspace menu.
- **RAM-Only Secret Vault:** Detected passwords, API keys, OTP codes, and concealed clipboard items from password managers are held strictly in volatile memory (RAM) with automatic expiry and are never written to SQLite or disk.
- **On-Device Vision OCR:** Image text extraction runs exclusively on Apple Silicon via Apple's local Vision framework.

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
