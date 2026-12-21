import Foundation
import AppCore
import PlatformServices

/// Coordinates PasteArc's 14-day offline trial and Ed25519 Lifetime license state.
/// Reads `LicensePublicED25519Key` from `Info.plist` and accesses macOS Keychain via
/// a single cached record to eliminate redundant Keychain prompts.
@MainActor
@Observable
public final class LicenseManager {
    public static let shared = LicenseManager()

    public private(set) var status: LicenseStatus
    public private(set) var activationCeremonyToken: Int = 0

    public var isCaptureAllowed: Bool {
        TrialPolicyCore.isCaptureAllowed(status: status)
    }

    public var isPublicKeyConfigured: Bool {
        !publicKeyBase64.isEmpty
    }

    private var publicKeyBase64: String {
        (Bundle.main.object(forInfoDictionaryKey: "LicensePublicED25519Key") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public init() {
        let now = Date()
        let state = LicenseKeychainStore.recordObservedTimestampIfNeeded(now)
        let pubKey = (Bundle.main.object(forInfoDictionaryKey: "LicensePublicED25519Key") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var verified: LicensePayload?
        if let savedKey = state.licenseKey, !pubKey.isEmpty {
            if case .success(let payload) = LicenseKeyCodec.verify(key: savedKey, publicKeyBase64: pubKey) {
                verified = payload
            }
        }
        self.status = TrialPolicyCore.evaluate(
            firstLaunchAt: Date(timeIntervalSince1970: state.firstLaunchEpoch),
            lastObservedAt: Date(timeIntervalSince1970: state.lastObservedEpoch),
            now: now,
            verifiedLicense: verified
        )
    }

    public func refresh() {
        let now = Date()
        let state = LicenseKeychainStore.recordObservedTimestampIfNeeded(now)
        var verified: LicensePayload?
        if let savedKey = state.licenseKey, !publicKeyBase64.isEmpty {
            if case .success(let payload) = LicenseKeyCodec.verify(key: savedKey, publicKeyBase64: publicKeyBase64) {
                verified = payload
            }
        }
        status = TrialPolicyCore.evaluate(
            firstLaunchAt: Date(timeIntervalSince1970: state.firstLaunchEpoch),
            lastObservedAt: Date(timeIntervalSince1970: state.lastObservedEpoch),
            now: now,
            verifiedLicense: verified
        )
    }

    public func activate(licenseKey: String) -> Result<LicensePayload, LicenseVerificationError> {
        let result = LicenseKeyCodec.verify(key: licenseKey, publicKeyBase64: publicKeyBase64)
        if case .success(let payload) = result {
            LicenseKeychainStore.saveLicenseKey(licenseKey)
            status = .licensed(payload)
            activationCeremonyToken += 1
        }
        return result
    }

    public func deactivate() {
        LicenseKeychainStore.deleteLicenseKey()
        refresh()
    }
}
