# PasteArc Release Runbook (Direct Distribution)

This runbook defines the repeatable, Apple-grade release procedure for shipping a public `arm64` Direct Distribution build of **PasteArc** (`macOS 14.0+`).

## 1. Pre-Flight Checklist
- [ ] Confirm version (`CFBundleShortVersionString`) and build number (`CFBundleVersion`) in `Config/Info.plist`.
- [ ] Update `CHANGELOG.md` with release date and verified highlights.
- [ ] Verify clean working tree and zero untracked temporary artifacts.
- [ ] Confirm Apple Developer ID certificate is installed in the login Keychain:
  ```bash
  security find-identity -v -p codesigning
  ```
- [ ] Confirm Notary credentials profile is stored once:
  ```bash
  xcrun notarytool store-credentials "PasteArcNotary" \
    --apple-id "<APPLE_ID>" \
    --team-id "<TEAM_ID>" \
    --password "<APP_SPECIFIC_PASSWORD>"
  ```

## 2. Automated Quality Gate & Packaging
Run the full release pipeline from the repository root:

```bash
NOTARY_PROFILE="PasteArcNotary" bash Scripts/release_notarize.sh
```

The pipeline automatically executes:
1. **Quality Gate (`Scripts/verify_all.sh`)**: Layer boundary linter, code hygiene checks (`try!`, production `print(`, `TODO/FIXME`), Swift 6 release build, 12-suite Reliability/Chaos/Stress Verifier (303 assertions), and XCTest (when full Xcode is active).
2. **Bundle & Signing (`Scripts/bundle_app.sh`)**: Compiles `arm64` release binary, renders `AppIcon.icns` / `Assets.car`, signs with Hardened Runtime (`--options runtime`) and `Config/PasteArc-Direct.entitlements`.
3. **Debug Symbols (`dSYM`)**: Generates and archives `PasteArc-<ver>-build<num>-arm64.dSYM.zip` + `.sha256` for crash log symbolication (keep private; do not distribute to end users).
4. **Distribution Archives**: Produces both `.zip` and `.dmg` installers with SHA-256 checksums in `dist/`.
5. **Notarization & Gatekeeper Verification**: Submits to Apple Notary Service, staples tickets to both `.app` and `.dmg`, and verifies via `spctl --assess --type execute --verbose`.

## 3. Post-Release Verification (Clean Mac Smoke Test)
- [ ] Download the published `.dmg` on a clean macOS 14/15 machine (quarantine flag intact).
- [ ] Drag `PasteArc.app` to `/Applications` and launch—confirm zero Gatekeeper warnings.
- [ ] Verify first-run Accessibility prompt, main strip search, Revolver caret + screen-center fallback, Shake Wheel, and Paste Sequence.
- [ ] Archive the `.dSYM.zip` alongside the Git tag (`git tag -a v1.0.0 -m "PasteArc 1.0.0"`).

## 4. Incident & Rollback Protocol
- If a critical regression is reported post-release, immediately delist the faulty DMG/appcast entry and publish a hotfix incrementing `CFBundleVersion` and `PATCH` version.
- Request an offline zero-PII diagnostic bundle from affected users and symbolicate any `.ips` crash reports against the archived `.dSYM.zip`.
