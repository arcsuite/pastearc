import AppKit
import CryptoKit
import Foundation
import CoreModels
import PlatformServices
import StorageEngine

public enum BackupImportError: Error, LocalizedError, Equatable {
    case unsupportedSchemaVersion(Int)
    case invalidBlobReference(String)
    case blobIntegrityMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version):
            return "Unsupported backup schema version (\(version)). Please update PasteArc."
        case .invalidBlobReference(let ref):
            return "Backup contains an invalid attachment reference (\(ref.prefix(16)))."
        case .blobIntegrityMismatch:
            return "Backup attachment failed SHA-256 integrity verification."
        }
    }
}

/// Dedicated Encrypted Backup & Restore module for `AppCoordinator`.
/// Preserves all Pinboards, Clips, AND binary payloads (images, screenshots, RTF, oversized text blobs)
/// inside AES-256-GCM archives protected with PBKDF2-HMAC-SHA256 (600,000 iterations).
extension AppCoordinator {
    public func exportEncryptedBackup(to url: URL, passphrase: String) async throws {
        let allClips = try await store.fetch(matching: ClipQuery(limit: 50_000))
            .filter { $0.sensitivity != .sensitiveSecret }
        let allBoards = try await store.fetchPinboards()

        var blobs: [String: Data] = [:]
        if let blobStore {
            let uniqueRefs = Set(allClips.compactMap(\.blobReference))
            for ref in uniqueRefs where ContentAddressedBlobStore.isValidReference(ref) {
                if let data = try await blobStore.load(reference: ref) {
                    blobs[ref] = data
                }
            }
        }

        let payload = BackupArchivePayload(
            schemaVersion: 2,
            pinboards: allBoards,
            clips: allClips,
            blobs: blobs
        )
        let encrypted = try EncryptedBackupManager.encrypt(payload: payload, passphrase: passphrase)
        try encrypted.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        self.lastBackupDate = Date()
    }

    @discardableResult
    public func importEncryptedBackup(from url: URL, passphrase: String) async throws -> Int {
        let data = try Data(contentsOf: url)
        let payload = try EncryptedBackupManager.decrypt(archive: data, passphrase: passphrase)

        guard payload.schemaVersion >= 1 && payload.schemaVersion <= 2 else {
            throw BackupImportError.unsupportedSchemaVersion(payload.schemaVersion)
        }

        // Validate all blob references and SHA-256 integrity before mutating storage
        for (ref, blobData) in payload.blobs {
            guard ContentAddressedBlobStore.isValidReference(ref) else {
                throw BackupImportError.invalidBlobReference(ref)
            }
            let actualHash = SHA256.hash(data: blobData).map { String(format: "%02x", $0) }.joined()
            guard actualHash == ref else {
                throw BackupImportError.blobIntegrityMismatch(expected: ref, actual: actualHash)
            }
        }

        var validatedClips: [ClipItem] = []
        validatedClips.reserveCapacity(payload.clips.count)
        for clip in payload.clips where clip.sensitivity != .sensitiveSecret {
            if let ref = clip.blobReference, !ContentAddressedBlobStore.isValidReference(ref) {
                throw BackupImportError.invalidBlobReference(ref)
            }
            validatedClips.append(clip)
        }

        if let blobStore, !payload.blobs.isEmpty {
            for (ref, blobData) in payload.blobs {
                let storedRef = try await blobStore.store(blobData)
                guard storedRef == ref else {
                    throw BackupImportError.blobIntegrityMismatch(expected: ref, actual: storedRef)
                }
            }
        }

        let importedCount = try await store.importBackup(pinboards: payload.pinboards, clips: validatedClips)
        await reloadItems()
        if spotlightIndexingEnabled {
            let source = recentUnfilteredItems.isEmpty ? items : recentUnfilteredItems
            SpotlightIndexManager.syncIndex(items: source, enabled: true)
        }
        return importedCount
    }
}
