# PasteArc Privacy Policy

**Effective Date:** Version 1.0.0  
**Architecture Guarantee:** 100% Offline, Local-First, Zero Telemetry

## 1. Core Privacy Commitment
PasteArc is engineered from the ground up to keep your clipboard history strictly on your Mac. PasteArc **does not collect, transmit, sell, or share** your clipboard contents, personal data, usage analytics, or device identifiers with the developer or any third party.

## 2. Data Stored Locally on Your Mac
All data processed by PasteArc remains exclusively inside your local macOS user account:
- **Clipboard History Database**: Stored locally in SQLite (WAL mode) within your macOS Application Support directory.
- **Credentials & Backup Keys**: Stored securely in the macOS Keychain via `BackupKeychainStore`.
- **Preferences**: Stored locally via macOS `UserDefaults`.

You have complete control to inspect, clear, export, or permanently delete your local history at any time.

## 3. Automatic Sensitive-Data Protection & RAM-Only Secrets (`PrivacyShield`)
- PasteArc actively respects macOS concealed and transient pasteboard markers (such as those set by password managers) and maintains an customizable Ignored Apps list.
- Detected secrets (such as API keys, JWTs, OTPs, and payment card numbers) are held **strictly in volatile RAM** inside the Ephemeral Glass Vault—never written to SQLite, never indexed in Spotlight, and never added to Paste Sequence.
- By default, detected secrets auto-expire from RAM after **45 seconds** (configurable) and are immediately purged when your Mac sleeps or locks.

## 4. 100% On-Device Processing & Zero Network SDKs
- All intelligence features—including **Apple Vision OCR**, **Color DNA** extraction, bilingual RTL/LTR text analysis, **Shake-to-Morph** file/media transforms, and **academic citation parsing**—execute entirely on-device using native macOS frameworks.
- PasteArc links **zero third-party analytics, crash-tracking, or advertising SDKs**.
- The core application makes no background network requests and never uploads clipboard text, images, or files.

## 5. Optional Local Features (Off by Default)
- **Spotlight Indexing**: Disabled by default. When enabled, only non-sensitive, non-trashed clips are indexed locally via macOS CoreSpotlight; secrets and deleted items are strictly excluded.
- **Screenshot Watcher**: Disabled by default. When enabled, monitors only the local folder you explicitly select on your Mac.
- **Offline License Activation**: Verified locally on-device with zero phone-home tracking.

## 6. Offline Diagnostics (`DiagnosticsExporter`)
If you voluntarily choose to export a diagnostic report to troubleshoot an issue, PasteArc generates a local, human-readable JSON/text bundle on your Mac. The exporter is architecturally enforced (and verified by automated tests) to strip all clipboard content and personally identifiable information (zero PII). Sharing that file with support is entirely manual and opt-in.

## 7. macOS System Permissions
PasteArc requests only the permissions required for its features:
- **Accessibility**: Used solely to detect text caret coordinates for Revolver and Inline Hook placement, and to dispatch paste keystrokes into the active app when you trigger a paste.
- **Biometrics (Touch ID)**: Used locally via Apple's LocalAuthentication framework to unlock protected secrets when enabled.
