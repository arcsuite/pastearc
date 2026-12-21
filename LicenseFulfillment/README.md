# PasteArc License Fulfillment Webhook

Zero-dependency **Cloudflare Worker** that verifies checkout webhooks (Lemon Squeezy, Polar.sh, or custom HMAC-SHA256), signs a compact 103-character `PA2.` Ed25519 license key byte-compatible with PasteArc's offline `CryptoKit` verifier, and emails the buyer a 1-click `pastearc://activate?key=...` link.

## 4-Step Deploy (Cloudflare Workers Free Tier)

1. **Install Wrangler & log in** (once):
   ```bash
   npm i -g wrangler && wrangler login
   ```
2. **Set `EMAIL_API_ENDPOINT` and `EMAIL_FROM`** in `wrangler.toml` (for example, your Resend `/emails` endpoint and verified sender domain).
3. **Upload the 3 encrypted secrets** (using the exact raw Base64 private key already in `../.pastearc-secrets/license_ed25519_private.key`):
   ```bash
   cd LicenseFulfillment
   wrangler secret put LICENSE_ED25519_PRIVATE_KEY_B64 < ../.pastearc-secrets/license_ed25519_private.key
   wrangler secret put WEBHOOK_SIGNING_SECRET
   wrangler secret put EMAIL_API_KEY
   ```
4. **Deploy & connect webhook**:
   ```bash
   wrangler deploy
   ```
   Paste the deployed Worker URL into your Lemon Squeezy (`order_created`) or Polar (`order.paid`) webhook settings with the same `WEBHOOK_SIGNING_SECRET`.
