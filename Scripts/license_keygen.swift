#!/usr/bin/env swift
import CryptoKit
import Foundation

// Offline Ed25519 keypair & compact PA2 license key generator for PasteArc.
// Usage:
//   swift Scripts/license_keygen.swift generate-keypair
//   swift Scripts/license_keygen.swift issue --private-key-file <path> [--format pa2|pa1] [--name "<Name>" --email "<email>"]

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
    let format = (argValue("--format", in: args) ?? "pa2").lowercased()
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

    let key: String
    if format == "pa1" {
        guard let name = argValue("--name", in: args), !name.isEmpty,
              let email = argValue("--email", in: args), !email.isEmpty else {
            fputs("Error: --name and --email are required for --format pa1.\n", stderr)
            exit(1)
        }
        let edition = argValue("--edition", in: args) ?? "lifetime"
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
            fputs("Error: Failed to encode or sign PA1 payload.\n", stderr)
            exit(1)
        }
        key = "PA1.\(base64URLEncode(payloadData)).\(base64URLEncode(signature))"
    } else {
        // Compact PA2 binary format: 1B edition (0x01=lifetime) + 4B Unix epoch + 4B random keyID + 64B Ed25519 sig (~103 chars).
        let clampedEpoch = UInt32(max(0, min(Double(UInt32.max), Date().timeIntervalSince1970.rounded(.down))))
        var epochBE = clampedEpoch.bigEndian
        var randomID = UInt32.random(in: 0...UInt32.max).bigEndian

        var payloadData = Data(capacity: 9)
        payloadData.append(0x01)
        withUnsafeBytes(of: &epochBE) { payloadData.append(contentsOf: $0) }
        withUnsafeBytes(of: &randomID) { payloadData.append(contentsOf: $0) }

        guard let signature = try? privateKey.signature(for: payloadData) else {
            fputs("Error: Failed to sign PA2 payload.\n", stderr)
            exit(1)
        }
        key = "PA2.\(base64URLEncode(payloadData)).\(base64URLEncode(signature))"
    }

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
