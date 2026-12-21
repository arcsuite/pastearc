#!/usr/bin/env swift
import CryptoKit
import Foundation

// Offline Ed25519 keypair & PA1 license key generator for PasteArc.
// Usage:
//   swift Scripts/license_keygen.swift generate-keypair
//   swift Scripts/license_keygen.swift issue --private-key-file <path> --name "<Name>" --email "<email>" [--edition lifetime]

struct LicensePayload: Codable {
    let edition: String
    let licensee: String
    let email: String
    let issuedAt: Date
    let keyID: String
}

func base64URLEncode(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func base64URLDecode(_ string: String) -> Data? {
    var b64 = string
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    let remainder = b64.count % 4
    if remainder > 0 { b64 += String(repeating: "=", count: 4 - remainder) }
    return Data(base64Encoded: b64)
}

func argValue(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    fputs("Usage: swift Scripts/license_keygen.swift <generate-keypair|issue>\n", stderr)
    exit(1)
}

switch command {
case "generate-keypair":
    let priv = Curve25519.Signing.PrivateKey()
    let pub = priv.publicKey
    print("PRIVATE_KEY_BASE64=\(priv.rawRepresentation.base64EncodedString())")
    print("PUBLIC_KEY_BASE64=\(pub.rawRepresentation.base64EncodedString())")

case "issue":
    guard let name = argValue("--name", in: args), !name.isEmpty,
          let email = argValue("--email", in: args), !email.isEmpty else {
        fputs("Error: --name and --email are required.\n", stderr)
        exit(1)
    }
    let edition = argValue("--edition", in: args) ?? "lifetime"
    let privB64: String
    if let keyFile = argValue("--private-key-file", in: args) {
        guard let content = try? String(contentsOfFile: keyFile, encoding: .utf8) else {
            fputs("Error: Could not read private key file at \(keyFile)\n", stderr)
            exit(1)
        }
        privB64 = content.trimmingCharacters(in: .whitespacesAndNewlines)
    } else if let inline = argValue("--private-key", in: args) {
        privB64 = inline.trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
        fputs("Error: provide --private-key-file or --private-key.\n", stderr)
        exit(1)
    }

    guard let rawPriv = Data(base64Encoded: privB64),
          let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawPriv) else {
        fputs("Error: Invalid Ed25519 private key.\n", stderr)
        exit(1)
    }

    let keyID = "PA-\(UUID().uuidString.prefix(8).uppercased())"
    let payload = LicensePayload(
        edition: edition,
        licensee: name,
        email: email,
        issuedAt: Date(),
        keyID: keyID
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]

    guard let payloadData = try? encoder.encode(payload),
          let signature = try? privateKey.signature(for: payloadData) else {
        fputs("Error: Failed to encode or sign payload.\n", stderr)
        exit(1)
    }

    let key = "PA1.\(base64URLEncode(payloadData)).\(base64URLEncode(signature))"

    // Self-verify signature immediately before outputting.
    let parts = key.split(separator: ".")
    guard parts.count == 3,
          let checkPayload = base64URLDecode(String(parts[1])),
          let checkSig = base64URLDecode(String(parts[2])),
          privateKey.publicKey.isValidSignature(checkSig, for: checkPayload) else {
        fputs("Error: Self-verification failed.\n", stderr)
        exit(1)
    }

    print(key)

default:
    fputs("Unknown command: \(command)\n", stderr)
    exit(1)
}
