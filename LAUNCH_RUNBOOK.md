# PasteArc Launch Runbook

Everything engineering-wise is complete and verified (`PasteArc.app` + `PasteArc-1.0.0-build3-arm64.dmg` + `Website/` + `LicenseFulfillment/worker.mjs`). Only these 4 external-account steps remain to go live:

## 1. (Optional) Add Real Showcase Clips to the Landing Page
Record 3 short 5–7s 16:10 clips (or Retina PNGs) of `PasteArc.app` and drop them into `Website/assets/showcase/`:
- `shake-wheel.mp4` (or `.png`)
- `revolver.mp4` (or `.png`)
- `pin-to-air.mp4` (or `.png`)

## 2. Deploy the Landing Page (Cloudflare Pages)
```bash
cd "/Users/alirezamehrayin/Documents/0. Applications/PasteArc"
npx wrangler pages deploy Website --project-name pastearc
```
*(Or drag-and-drop the `Website/` folder into Cloudflare Pages / Netlify dashboard.)*

## 3. Deploy the Offline License Fulfillment Worker (Cloudflare Workers)
```bash
cd "/Users/alirezamehrayin/Documents/0. Applications/PasteArc/LicenseFulfillment"
npx wrangler secret put PA2_PRIVATE_KEY_RAW_B64 < ../.pastearc-secrets/license_ed25519_private.key
npx wrangler secret put WEBHOOK_SIGNING_SECRET
npx wrangler secret put EMAIL_API_ENDPOINT
npx wrangler secret put EMAIL_API_KEY
npx wrangler secret put EMAIL_FROM
npx wrangler deploy
```

## 4. Connect Your Checkout Provider (Lemon Squeezy / Paddle)
1. Create a one-time product: **PasteArc Lifetime** — **$14.99** launch price ($24.99 standard).
2. Point the `order_created` webhook to your deployed Cloudflare Worker URL from Step 3.
3. Replace `#checkout-link` in `Website/index.html` with your live Checkout URL, then re-run Step 2.

## Optional: Apple Developer ID Signing & Notarization
When you have an active Apple Developer ID certificate installed in Keychain:
```bash
cd "/Users/alirezamehrayin/Documents/0. Applications/PasteArc"
bash Scripts/build_dmg.sh
xcrun notarytool submit dist/PasteArc-1.0.0-build3-arm64.dmg --keychain-profile "AC_PASSWORD" --wait
xcrun stapler staple dist/PasteArc-1.0.0-build3-arm64.dmg
cp -f dist/PasteArc-1.0.0-build3-arm64.dmg Website/downloads/
```
