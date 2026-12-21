import CryptoKit
import Foundation

/// Signed payload embedded inside every offline PasteArc Lifetime license key (`PA1.<payload>.<sig>`).
public struct LicensePayload: Codable, Equatable, Sendable {
    public let edition: String
    public let licensee: String
    public let email: String
    public let issuedAt: Date
    public let keyID: String

    public init(
        edition: String = "lifetime",
        licensee: String,
        email: String,
        issuedAt: Date,
        keyID: String
    ) {
        self.edition = edition
        self.licensee = licensee
        self.email = email
        self.issuedAt = issuedAt
        self.keyID = keyID
    }
}

public enum LicenseVerificationError: Error, Equatable, Sendable, LocalizedError {
    case emptyKey
    case malformedFormat
    case publicKeyMissing
    case invalidPublicKey
    case invalidSignature
    case corruptedPayload

    public var errorDescription: String? {
        switch self {
        case .emptyKey:
            return "Please enter a PasteArc license key."
        case .malformedFormat:
            return "Invalid license key format. Expected a key starting with PA1."
        case .publicKeyMissing:
            return "License verification key is not configured in this build yet."
        case .invalidPublicKey:
            return "License verification key configuration is invalid."
        case .invalidSignature:
            return "This license key signature could not be verified."
        case .corruptedPayload:
            return "This license key payload is corrupted."
        }
    }
}

/// Offline Ed25519 license key codec powered by Apple's `CryptoKit`.
/// Zero network calls, zero phone-home tracking.
/// Format: `PA1.<base64url(payloadJSON)>.<base64url(ed25519Signature)>`
public enum LicenseKeyCodec: Sendable {
    public static let prefix = "PA1"

    public static func sign(payload: LicensePayload, privateKeyBase64: String) -> String? {
        guard let rawKey = Data(base64Encoded: privateKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawKey) else {
            return nil
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let payloadData = try? encoder.encode(payload),
              let signature = try? privateKey.signature(for: payloadData) else {
            return nil
        }
        return "\(prefix).\(base64URLEncode(payloadData)).\(base64URLEncode(signature))"
    }

    public static func verify(
        key: String,
        publicKeyBase64: String
    ) -> Result<LicensePayload, LicenseVerificationError> {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyKey) }

        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == prefix else {
            return .failure(.malformedFormat)
        }

        let trimmedPub = publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPub.isEmpty else {
            return .failure(.publicKeyMissing)
        }
        guard let pubData = Data(base64Encoded: trimmedPub),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData) else {
            return .failure(.invalidPublicKey)
        }

        guard let payloadData = base64URLDecode(String(parts[1])),
              let signatureData = base64URLDecode(String(parts[2])) else {
            return .failure(.malformedFormat)
        }

        guard publicKey.isValidSignature(signatureData, for: payloadData) else {
            return .failure(.invalidSignature)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(LicensePayload.self, from: payloadData) else {
            return .failure(.corruptedPayload)
        }
        return .success(payload)
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ string: String) -> Data? {
        var b64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = b64.count % 4
        if remainder > 0 {
            b64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: b64)
    }
}

/// Resolved offline license & 14-day trial state.
public enum LicenseStatus: Equatable, Sendable {
    case licensed(LicensePayload)
    case trialActive(daysRemaining: Int, expiresAt: Date)
    case trialExpired(endedAt: Date)

    public var isLicensed: Bool {
        if case .licensed = self { return true }
        return false
    }

    public var isTrialExpired: Bool {
        if case .trialExpired = self { return true }
        return false
    }
}

/// Pure, clock-rollback-resistant 14-day trial policy evaluator.
/// After expiration, PasteArc enters kind Read-Only mode: existing history, search,
/// pinning, and export stay 100% accessible while new clipboard captures pause until activated.
public enum TrialPolicyCore: Sendable {
    public static let trialDurationDays: Int = 14
    public static let trialDurationSeconds: TimeInterval = TimeInterval(trialDurationDays) * 86_400
    /// Tolerates minor NTP/DST/timezone adjustments without tripping rollback defense.
    public static let clockRollbackToleranceSeconds: TimeInterval = 3_600

    public static func evaluate(
        firstLaunchAt: Date,
        lastObservedAt: Date?,
        now: Date,
        verifiedLicense: LicensePayload?
    ) -> LicenseStatus {
        if let verifiedLicense {
            return .licensed(verifiedLicense)
        }

        let effectiveNow: Date
        if let lastObservedAt, now.addingTimeInterval(clockRollbackToleranceSeconds) < lastObservedAt {
            effectiveNow = lastObservedAt
        } else {
            effectiveNow = now
        }

        let expiresAt = firstLaunchAt.addingTimeInterval(trialDurationSeconds)
        let remainingSeconds = expiresAt.timeIntervalSince(effectiveNow)
        if remainingSeconds <= 0 {
            return .trialExpired(endedAt: expiresAt)
        }
        let daysRemaining = max(1, Int(ceil(remainingSeconds / 86_400)))
        return .trialActive(daysRemaining: min(daysRemaining, trialDurationDays), expiresAt: expiresAt)
    }

    public static func isCaptureAllowed(status: LicenseStatus) -> Bool {
        switch status {
        case .licensed, .trialActive:
            return true
        case .trialExpired:
            return false
        }
    }
}
