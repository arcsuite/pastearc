# PasteArc Privacy Policy

**Effective Date:** Version 1.0.0  
**Architecture Guarantee:** 100% Offline, Local-First, Zero Telemetry, Open Source (GNU GPLv3)

## 1. Core Privacy Commitment
PasteArc is engineered from the ground up to keep your clipboard history strictly on your Mac. PasteArc **does not collect, transmit, sell, or share** your clipboard contents, personal data, usage analytics, or device identifiers with ArcSuite or any third party.

## 2. Data Stored Locally on Your Mac
All data processed by PasteArc remains exclusively inside your local macOS user account:
- **Clipboard History Database:** Stored locally in SQLite (WAL mode) within your macOS Application Support directory.
- **Encrypted Backup Keys:** Stored securely in the macOS Keychain via `BackupKeychainStore`.
- **Preferences:** Stored locally via macOS `UserDefaults`.

You have complete control to inspect, clear, export, or permanently delete your local history at any time.

## 3. Automatic Sensitive-Data Protection & RAM-Only Secrets (`PrivacyShield`)
- PasteArc respects macOS concealed and transient pasteboard markers (such as those set by password managers) and supports a customizable Ignored Apps list.
- Detected secrets (API keys, JWTs, OTPs, private keys, and payment card numbers) are held **strictly in volatile RAM** inside the Ephemeral Glass Vault—never written to SQLite, never indexed in Spotlight, and never added to Paste Sequence.
- By default, detected secrets auto-expire from RAM after **45 seconds** (configurable) and are immediately purged when your Mac sleeps or locks.

## 4. 100% On-Device Processing & Network Transparency
- All intelligence features—including **Apple Vision OCR**, **Color DNA** extraction, bilingual RTL/LTR text analysis, **Shake-to-Morph** file/media transforms, and **academic citation parsing**—execute entirely on-device using native macOS frameworks.
- PasteArc links **zero third-party analytics, crash-tracking, or advertising SDKs**.
- **Minimal Network Footprint (GitHub Releases only):** The only outbound network request PasteArc ever makes is an optional daily `ETag`-cached check against the GitHub Releases API (`api.github.com`) for new open-source versions (plus downloading the release DMG and `SHA256SUMS.txt` only if you choose to install an update). Zero clipboard data, personal data, or device identifiers are ever transmitted, and automatic update checks can be turned off anytime in **Settings → General → Software Updates**.

## 5. Optional Local Features (Off by Default)
- **Spotlight Indexing:** Disabled by default. When enabled, only non-sensitive, non-trashed clips are indexed locally via macOS CoreSpotlight; secrets and deleted items are strictly excluded.
- **Screenshot Watcher:** Disabled by default. When enabled, monitors only the local folder you explicitly select on your Mac.

## 6. Offline Diagnostics (`DiagnosticsExporter`)
If you voluntarily export a diagnostic report to troubleshoot an issue, PasteArc generates a local, human-readable bundle on your Mac. The exporter is architecturally enforced (and verified by automated tests) to strip all clipboard content and personally identifiable information (zero PII).

## 7. macOS System Permissions
PasteArc requests only the permissions required for its features:
- **Accessibility:** Used solely to detect text caret coordinates for Revolver and Inline Hook placement, and to dispatch paste keystrokes into the active app when you trigger a paste.
- **Biometrics (Touch ID):** Used locally via Apple's LocalAuthentication framework to unlock protected secrets when enabled.

## Contact
Questions or privacy inquiries: `hello.arcsuite@gmail.com`
