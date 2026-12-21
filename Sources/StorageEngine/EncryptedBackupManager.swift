import CommonCrypto
import CryptoKit
import Foundation
import CoreModels

/// Offline AES-256-GCM encrypted local backup archive (.pastearcbak) with PBKDF2-HMAC-SHA256
/// key stretching (600,000 iterations) and full binary blob preservation (images, screenshots, RTF).
public struct BackupArchivePayload: Codable, Sendable {
    public let schemaVersion: Int
    public let exportedAt: Date
    public let pinboards: [Pinboard]
    public let clips: [ClipItem]
    /// Binary payloads keyed by `ClipItem.blobReference` (SHA-256 hex) so images & RTF survive restore.
    public let blobs: [String: Data]

    public init(
        schemaVersion: Int = 2,
        exportedAt: Date = Date(),
        pinboards: [Pinboard],
        clips: [ClipItem],
        blobs: [String: Data] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.pinboards = pinboards
        self.clips = clips
        self.blobs = blobs
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAt, pinboards, clips, blobs
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        self.pinboards = try container.decodeIfPresent([Pinboard].self, forKey: .pinboards) ?? []
        self.clips = try container.decodeIfPresent([ClipItem].self, forKey: .clips) ?? []
        self.blobs = try container.decodeIfPresent([String: Data].self, forKey: .blobs) ?? [:]
    }
}

public enum EncryptedBackupError: Error, LocalizedError, Sendable {
    case emptyPassphrase
    case invalidCiphertext
    case authenticationFailed
    case keyDerivationFailed

    public var errorDescription: String? {
        switch self {
        case .emptyPassphrase: "A passphrase is required to encrypt or decrypt a PasteArc backup."
        case .invalidCiphertext: "The selected backup file is damaged or not a valid PasteArc archive."
        case .authenticationFailed: "Incorrect passphrase or tampered backup archive."
        case .keyDerivationFailed: "Could not derive encryption key from passphrase."
        }
    }
}

public enum EncryptedBackupManager {
    private static let legacyMagicV1 = Data("PARC1".utf8)
    private static let magicV2 = Data("PARC2".utf8)
    private static let saltByteCount = 32
    /// OWASP-recommended PBKDF2-HMAC-SHA256 iteration count (600,000 rounds).
    public static let pbkdf2Iterations: UInt32 = 600_000

    /// Encrypts clips, pinboards, and binary blobs into an authenticated AES-256-GCM binary archive
    /// using PBKDF2-HMAC-SHA256 (600,000 iterations) + 256-bit random salt.
    public static func encrypt(payload: BackupArchivePayload, passphrase: String) throws -> Data {
        guard !passphrase.isEmpty else { throw EncryptedBackupError.emptyPassphrase }

        let salt = randomSalt(count: saltByteCount)
        let key = try deriveKeyPBKDF2(passphrase: passphrase, salt: salt, iterations: pbkdf2Iterations)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(payload)

        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw EncryptedBackupError.invalidCiphertext
        }

        var archive = Data()
        archive.append(magicV2)
        archive.append(salt)
        archive.append(combined)
        return archive
    }

    /// Decrypts and authenticates a `.pastearcbak` archive (supports both v2 PBKDF2 and legacy v1 HKDF).
    public static func decrypt(archive: Data, passphrase: String) throws -> BackupArchivePayload {
        guard !passphrase.isEmpty else { throw EncryptedBackupError.emptyPassphrase }
        let headerSize = magicV2.count + saltByteCount
        guard archive.count > headerSize else {
            throw EncryptedBackupError.invalidCiphertext
        }

        let magic = archive.prefix(magicV2.count)
        let salt = archive.subdata(in: magicV2.count..<headerSize)
        let combined = archive.subdata(in: headerSize..<archive.count)

        let key: SymmetricKey
        if magic == magicV2 {
            key = try deriveKeyPBKDF2(passphrase: passphrase, salt: salt, iterations: pbkdf2Iterations)
        } else if magic == legacyMagicV1 {
            key = deriveLegacyKeyHKDF(passphrase: passphrase, salt: salt)
        } else {
            throw EncryptedBackupError.invalidCiphertext
        }

        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let plaintext = try AES.GCM.open(box, using: key)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(BackupArchivePayload.self, from: plaintext)
        } catch {
            throw EncryptedBackupError.authenticationFailed
        }
    }

    private static func deriveKeyPBKDF2(passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let passwordData = Data(passphrase.utf8)
        var derivedBytes = [UInt8](repeating: 0, count: 32)
        let status = passwordData.withUnsafeBytes { passPtr in
            salt.withUnsafeBytes { saltPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passPtr.baseAddress?.assumingMemoryBound(to: Int8.self),
                    passwordData.count,
                    saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    &derivedBytes,
                    derivedBytes.count
                )
            }
        }
        defer {
            derivedBytes.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress {
                    memset_s(base, buf.count, 0, buf.count)
                }
            }
        }
        guard status == kCCSuccess else {
            throw EncryptedBackupError.keyDerivationFailed
        }
        return SymmetricKey(data: Data(derivedBytes))
    }

    private static func deriveLegacyKeyHKDF(passphrase: String, salt: Data) -> SymmetricKey {
        let inputKey = SymmetricKey(data: Data(passphrase.utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: salt,
            info: Data("PasteArc-Local-Backup-v1".utf8),
            outputByteCount: 32
        )
    }

    private static func randomSalt(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }
}
