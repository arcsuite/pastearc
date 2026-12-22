# PasteArc Launch Runbook

Everything engineering-wise is complete and verified:
- **Signed App Bundle**: `PasteArc.app` (`1.0.0`, build `3`, 617/617 ReliabilityVerifier PASS, zero Keychain prompts)
- **DMG Installer**: `dist/PasteArc-1.0.0-build3-arm64.dmg` & `Website/downloads/PasteArc-1.0.0-build3-arm64.dmg` (`9.5 MB`)
- **Landing Page + Showcase**: `Website/` (local Vazirmatn fonts, Open Graph card, 3 Retina `1920×1200` native SwiftUI screenshots in `Website/assets/showcase/`)
- **Zero-Server License Pool**: `.pastearc-secrets/license_keys_pool_100.txt` (100 unique, self-verified `PA2.` Lifetime keys, gitignored & `0600`)

Only **2 external-account steps** remain to go live:

## 1. Create the Store Product (Lemon Squeezy / Gumroad — Zero Server Needed)
1. Create a one-time product: **PasteArc Lifetime** — **$14.99** launch price ($24.99 standard).
2. Enable **Custom / Pre-generated License Keys** and paste the 100 keys from `.pastearc-secrets/license_keys_pool_100.txt` (each buyer automatically receives 1 unique offline `PA2.` key — no server or webhook required!).
3. Copy your live Checkout URL and replace `#checkout-link` in `Website/index.html`.

*(Optional advanced alternative: deploy `LicenseFulfillment/worker.mjs` on Cloudflare Workers if you ever want unlimited real-time webhook key generation.)*

## 2. Publish the Landing Page (Cloudflare Pages or Netlify)
Drag and drop the `Website/` folder directly into the **Cloudflare Pages** (or **Netlify**) dashboard — or run:
```bash
cd "/Users/alirezamehrayin/Documents/0. Applications/PasteArc"
npx wrangler pages deploy Website --project-name pastearc
```

## Optional Later: Apple Developer ID Signing & Notarization
When you have an active Apple Developer ID certificate installed in Keychain:
```bash
cd "/Users/alirezamehrayin/Documents/0. Applications/PasteArc"
bash Scripts/build_dmg.sh
xcrun notarytool submit dist/PasteArc-1.0.0-build3-arm64.dmg --keychain-profile "AC_PASSWORD" --wait
xcrun stapler staple dist/PasteArc-1.0.0-build3-arm64.dmg
cp -f dist/PasteArc-1.0.0-build3-arm64.dmg Website/downloads/
```
