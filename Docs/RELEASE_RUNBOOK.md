# PasteArc Release Runbook (Open-Source GitHub Releases)

This runbook defines the repeatable release procedure for shipping an open-source `arm64` build of **PasteArc** (`macOS 14.0+`) under **ArcSuite** (`arcsuite/pastearc`).

## 1. Pre-Flight Checklist
- [ ] Confirm version (`CFBundleShortVersionString`) and build number (`CFBundleVersion`) in `Config/Info.plist`.
- [ ] Confirm `PasteArcGitHubRepo` is set to `arcsuite/pastearc` in `Config/Info.plist`.
- [ ] Update `CHANGELOG.md` with the release version, date, and verified highlights.
- [ ] Run the full automated quality gate:
  ```bash
  bash Scripts/verify_all.sh
  ```
- [ ] Confirm clean `git status` with zero untracked temporary artifacts.

## 2. Build & Package GitHub Release Assets
Run the open-source release script:
```bash
bash Scripts/release_github.sh
```
This builds the release `PasteArc.app` bundle, packages `dist/PasteArc-v<version>-arm64.dmg`, and writes `dist/SHA256SUMS.txt`.

## 3. Publish on GitHub (`arcsuite/pastearc`)
1. Tag and push the release commit:
   ```bash
   git tag -a v<version> -m "PasteArc v<version>"
   git push origin main --tags
   ```
2. Create a GitHub Release for `v<version>` on `arcsuite/pastearc` and attach:
   - `PasteArc-v<version>-arm64.dmg`
   - `SHA256SUMS.txt`
3. Copy the SHA-256 hash into `arcsuite/homebrew-tap` (`Casks/pastearc.rb`) so `brew upgrade --cask arcsuite/tap/pastearc` picks up the new release immediately.

## 4. Optional Developer ID Notarization
If an Apple Developer ID certificate and `PasteArcNotary` Keychain profile are configured, use `Scripts/release_notarize.sh` to sign with Hardened Runtime and staple an Apple notarization ticket before uploading the DMG.
