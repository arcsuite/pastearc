/**
 * PasteArc Offline License Fulfillment Worker (Zero-Dependency Web Crypto)
 *
 * Receives verified checkout webhooks (Lemon Squeezy / Polar / custom HMAC-SHA256),
 * signs a compact 103-char PA2. Ed25519 license key byte-compatible with PasteArc's
 * Swift CryptoKit `LicenseKeyCodec`, and dispatches a minimalist receipt email with
 * a 1-click `pastearc://activate?key=...` link.
 *
 * Required secrets (set via `wrangler secret put`):
 *   - LICENSE_ED25519_PRIVATE_KEY_B64 : 32-byte raw Ed25519 private key (same format as .pastearc-secrets)
 *   - WEBHOOK_SIGNING_SECRET          : HMAC-SHA256 webhook secret from your payment provider
 *   - EMAIL_API_KEY                   : Bearer API key for your transactional email provider (e.g. Resend)
 *
 * Required vars (wrangler.toml):
 *   - EMAIL_API_ENDPOINT              : Transactional email send endpoint
 *   - EMAIL_FROM                      : Verified sender, e.g. "PasteArc <licenses@yourdomain.com>"
 */

// PKCS#8 DER prefix for a 32-byte raw Ed25519 private key seed (RFC 8410)
const ED25519_PKCS8_PREFIX = new Uint8Array([
  0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06,
  0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20,
]);

export function base64ToBytes(b64) {
  const clean = b64.trim();
  const bin = atob(clean);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function bytesToBase64URL(bytes) {
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function bytesToHex(bytes) {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

/**
 * Imports a 32-byte raw Ed25519 private key (Base64) into Web Crypto.
 * Matches Apple CryptoKit `Curve25519.Signing.PrivateKey.rawRepresentation`.
 */
export async function importRawEd25519PrivateKey(rawPrivateKeyBase64) {
  const rawSeed = base64ToBytes(rawPrivateKeyBase64);
  if (rawSeed.length !== 32) {
    throw new Error(`Expected 32-byte Ed25519 raw private key, got ${rawSeed.length} bytes.`);
  }
  const pkcs8 = new Uint8Array(ED25519_PKCS8_PREFIX.length + 32);
  pkcs8.set(ED25519_PKCS8_PREFIX, 0);
  pkcs8.set(rawSeed, ED25519_PKCS8_PREFIX.length);
  return crypto.subtle.importKey("pkcs8", pkcs8, { name: "Ed25519" }, false, ["sign"]);
}

/**
 * Signs a compact PA2. binary Ed25519 license key (~103 chars):
 *   Payload (9 bytes): [1B edition=0x01][4B big-endian unix epoch][4B random keyID]
 *   Signature (64 bytes): Ed25519(payload)
 *   Format: PA2.<base64url(payload)>.<base64url(signature)>
 */
export async function signPA2Key(rawPrivateKeyBase64, { editionByte = 0x01, issuedAtSec = Math.floor(Date.now() / 1000), keyIDBytes = null } = {}) {
  const privateKey = await importRawEd25519PrivateKey(rawPrivateKeyBase64);

  const idBytes = keyIDBytes && keyIDBytes.length === 4
    ? new Uint8Array(keyIDBytes)
    : crypto.getRandomValues(new Uint8Array(4));

  const payload = new Uint8Array(9);
  payload[0] = editionByte & 0xff;
  const epoch = Math.max(0, Math.min(0xffffffff, Math.floor(issuedAtSec)));
  payload[1] = (epoch >>> 24) & 0xff;
  payload[2] = (epoch >>> 16) & 0xff;
  payload[3] = (epoch >>> 8) & 0xff;
  payload[4] = epoch & 0xff;
  payload.set(idBytes, 5);

  const sigBuffer = await crypto.subtle.sign("Ed25519", privateKey, payload);
  const sigBytes = new Uint8Array(sigBuffer);
  const key = `PA2.${bytesToBase64URL(payload)}.${bytesToBase64URL(sigBytes)}`;
  const keyID = `PA-${bytesToHex(idBytes).toUpperCase()}`;

  return { key, keyID, issuedAtSec: epoch };
}

/**
 * Constant-time HMAC-SHA256 verification for hex-encoded webhook signatures
 * (e.g. Lemon Squeezy `X-Signature` header).
 */
export async function verifyHmacSha256Hex(rawBodyText, expectedHexSignature, secret) {
  if (!expectedHexSignature || !secret) return false;
  const enc = new TextEncoder();
  const cryptoKey = await crypto.subtle.importKey(
    "raw",
    enc.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"]
  );
  const mac = await crypto.subtle.sign("HMAC", cryptoKey, enc.encode(rawBodyText));
  const computedHex = bytesToHex(new Uint8Array(mac)).toLowerCase();
  const providedHex = expectedHexSignature.trim().toLowerCase();
  if (computedHex.length !== providedHex.length) return false;
  let diff = 0;
  for (let i = 0; i < computedHex.length; i++) {
    diff |= computedHex.charCodeAt(i) ^ providedHex.charCodeAt(i);
  }
  return diff === 0;
}

/**
 * Extracts buyer email and name from Lemon Squeezy, Polar, or generic JSON payloads.
 */
export function extractBuyerFromWebhook(payload) {
  // Lemon Squeezy: meta.event_name === "order_created"
  if (payload?.meta?.event_name) {
    if (payload.meta.event_name !== "order_created") return { ignored: true };
    const attrs = payload?.data?.attributes ?? {};
    if (attrs.status && attrs.status !== "paid") return { ignored: true };
    return {
      ignored: false,
      email: attrs.user_email ?? "",
      name: attrs.user_name ?? "",
      orderId: String(payload?.data?.id ?? ""),
    };
  }

  // Polar.sh: type === "order.paid" or "checkout.updated" (succeeded)
  if (payload?.type) {
    if (payload.type !== "order.paid") return { ignored: true };
    const data = payload?.data ?? {};
    return {
      ignored: false,
      email: data.customer?.email ?? data.customer_email ?? "",
      name: data.customer?.name ?? "",
      orderId: String(data.id ?? ""),
    };
  }

  // Generic direct payload
  if (payload?.email) {
    return {
      ignored: false,
      email: String(payload.email),
      name: String(payload.name ?? ""),
      orderId: String(payload.order_id ?? ""),
    };
  }

  return { ignored: true };
}

export function buildReceiptEmail({ buyerName, key, keyID }) {
  const greeting = buyerName ? `Hi ${buyerName},` : "Hi there,";
  const activateURL = `pastearc://activate?key=${encodeURIComponent(key)}`;

  const text = [
    greeting,
    "",
    "Thank you for backing PasteArc. Your Lifetime license is ready.",
    "",
    `1-Click Activate (on your Mac): ${activateURL}`,
    "",
    `License ID: ${keyID}`,
    `License Key: ${key}`,
    "",
    "Or open PasteArc -> Settings -> General -> License & Trial -> Activate and paste the key above.",
    "Your license is verified locally on-device with Ed25519 — zero accounts, zero tracking, valid on all personal Macs you own.",
    "",
    "— PasteArc",
  ].join("\n");

  const html = `<!DOCTYPE html>
<html lang="en">
<body style="margin:0;padding:32px 16px;background:#090c14;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text',system-ui,sans-serif;color:#eef2fa;">
  <div style="max-width:540px;margin:0 auto;background:#111623;border:1px solid rgba(255,255,255,0.12);border-radius:18px;padding:28px;">
    <div style="font-size:12px;font-weight:600;letter-spacing:0.06em;text-transform:uppercase;color:#34d399;margin-bottom:8px;">PasteArc Lifetime</div>
    <h1 style="margin:0 0 12px;font-size:22px;letter-spacing:-0.02em;color:#ffffff;">Your offline license is ready.</h1>
    <p style="margin:0 0 22px;font-size:14px;line-height:1.6;color:#a5b0c7;">${greeting} Thank you for supporting independent macOS software. Click below on your Mac to activate PasteArc immediately:</p>
    <p style="margin:0 0 24px;">
      <a href="${activateURL}" style="display:inline-block;padding:12px 22px;border-radius:999px;background:#4c8dff;color:#ffffff;text-decoration:none;font-weight:600;font-size:14px;">Activate PasteArc on This Mac</a>
    </p>
    <div style="background:#0a0e17;border:1px solid rgba(255,255,255,0.10);border-radius:12px;padding:14px 16px;margin-bottom:18px;">
      <div style="font-size:11px;color:#7e8aa3;margin-bottom:6px;letter-spacing:0.04em;">LICENSE ID · ${keyID}</div>
      <div style="font-family:ui-monospace,'SF Mono',Menlo,monospace;font-size:12px;word-break:break-all;color:#dbe4f7;line-height:1.5;">${key}</div>
    </div>
    <p style="margin:0;font-size:12.5px;line-height:1.6;color:#7e8aa3;">
      You can also copy the key above and open <strong>PasteArc → Settings → License &amp; Trial → Activate…</strong>. Verified locally with Ed25519 — zero accounts, zero phone-home tracking, valid on all personal Macs you own.
    </p>
  </div>
</body>
</html>`;

  return { subject: `Your PasteArc Lifetime License (${keyID})`, text, html };
}

export default {
  async fetch(request, env) {
    if (request.method === "GET") {
      return new Response(JSON.stringify({ service: "pastearc-license-fulfillment", status: "ok" }), {
        headers: { "content-type": "application/json" },
      });
    }
    if (request.method !== "POST") {
      return new Response("Method Not Allowed", { status: 405 });
    }

    const rawBody = await request.text();
    const signature = request.headers.get("x-signature") ?? request.headers.get("x-pastearc-signature") ?? "";
    const valid = await verifyHmacSha256Hex(rawBody, signature, env.WEBHOOK_SIGNING_SECRET);
    if (!valid) {
      return new Response("Invalid webhook signature", { status: 401 });
    }

    let payload;
    try {
      payload = JSON.parse(rawBody);
    } catch {
      return new Response("Invalid JSON", { status: 400 });
    }

    const buyer = extractBuyerFromWebhook(payload);
    if (buyer.ignored) {
      return new Response(JSON.stringify({ status: "ignored" }), {
        headers: { "content-type": "application/json" },
      });
    }
    if (!buyer.email) {
      return new Response("Missing buyer email", { status: 422 });
    }

    const { key, keyID } = await signPA2Key(env.LICENSE_ED25519_PRIVATE_KEY_B64);
    const email = buildReceiptEmail({ buyerName: buyer.name, key, keyID });

    if (env.EMAIL_API_ENDPOINT && env.EMAIL_API_KEY && env.EMAIL_FROM) {
      const resp = await fetch(env.EMAIL_API_ENDPOINT, {
        method: "POST",
        headers: {
          "authorization": `Bearer ${env.EMAIL_API_KEY}`,
          "content-type": "application/json",
        },
        body: JSON.stringify({
          from: env.EMAIL_FROM,
          to: [buyer.email],
          subject: email.subject,
          html: email.html,
          text: email.text,
        }),
      });
      if (!resp.ok) {
        const errText = await resp.text();
        return new Response(`Email delivery failed: ${resp.status} ${errText}`, { status: 502 });
      }
    }

    return new Response(JSON.stringify({ status: "issued", keyID, orderId: buyer.orderId }), {
      headers: { "content-type": "application/json" },
    });
  },
};
