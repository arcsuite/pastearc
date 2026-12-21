import assert from "node:assert/strict";
import { signPA2Key, verifyHmacSha256Hex, extractBuyerFromWebhook, buildReceiptEmail } from "./worker.mjs";

// 1. Generate an ephemeral Ed25519 keypair in Web Crypto and export raw 32B private + 32B public keys
const pair = await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"]);
const pkcs8 = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
const rawPrivate = pkcs8.slice(pkcs8.length - 32);
const rawPublic = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));

const privB64 = Buffer.from(rawPrivate).toString("base64");
const pubB64 = Buffer.from(rawPublic).toString("base64");

// 2. Sign a compact PA2. key using worker.mjs
const issued = await signPA2Key(privB64, { issuedAtSec: 1766000000 });
assert(issued.key.startsWith("PA2."), "Key must start with PA2.");
assert(issued.key.length < 115, `Key length should stay under 115 chars, got ${issued.key.length}`);
assert(issued.keyID.startsWith("PA-") && issued.keyID.length === 11, "KeyID must be PA-XXXXXXXX");

// 3. Verify HMAC-SHA256 webhook signature check
const sampleBody = JSON.stringify({
  meta: { event_name: "order_created" },
  data: { id: "ord_123", attributes: { status: "paid", user_email: "buyer@example.com", user_name: "Sara" } },
});
const secret = "whsec_test_secret_123";
const enc = new TextEncoder();
const hmacKey = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
const mac = await crypto.subtle.sign("HMAC", hmacKey, enc.encode(sampleBody));
const sigHex = Buffer.from(mac).toString("hex");

assert.equal(await verifyHmacSha256Hex(sampleBody, sigHex, secret), true, "Valid HMAC must pass");
assert.equal(await verifyHmacSha256Hex(sampleBody, sigHex.replace(/.$/, sigHex.endsWith("a") ? "b" : "a"), secret), false, "Tampered HMAC must fail");

// 4. Verify buyer extraction & receipt email generation
const buyer = extractBuyerFromWebhook(JSON.parse(sampleBody));
assert.equal(buyer.ignored, false);
assert.equal(buyer.email, "buyer@example.com");
const email = buildReceiptEmail({ buyerName: buyer.name, key: issued.key, keyID: issued.keyID });
assert(email.html.includes("pastearc://activate?key="), "Receipt email must contain 1-click activate deep link");

// Print JSON so Swift CryptoKit can cross-verify the exact JS-signed PA2. key!
console.log(JSON.stringify({ pubB64, key: issued.key, keyID: issued.keyID, length: issued.key.length }));
