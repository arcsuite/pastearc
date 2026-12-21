import Foundation
import AppCore
import PlatformServices

/// Coordinates PasteArc's 14-day offline trial and Ed25519 Lifetime license state.
/// Reads `LicensePublicED25519Key` from `Info.plist` (empty until production release keys are embedded).
@MainActor
@Observable
public final class LicenseManager {
    public static let shared = LicenseManager()

    public private(set) var status: LicenseStatus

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
        let firstLaunch = LicenseKeychainStore.loadOrInitializeFirstLaunch(now: now)
        let lastObserved = LicenseKeychainStore.loadLastObservedAt()
        LicenseKeychainStore.recordObservedTimestamp(now)

        let pubKey = (Bundle.main.object(forInfoDictionaryKey: "LicensePublicED25519Key") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var verified: LicensePayload?
        if let savedKey = LicenseKeychainStore.loadLicenseKey(), !pubKey.isEmpty {
            if case .success(let payload) = LicenseKeyCodec.verify(key: savedKey, publicKeyBase64: pubKey) {
                verified = payload
            }
        }
        self.status = TrialPolicyCore.evaluate(
            firstLaunchAt: firstLaunch,
            lastObservedAt: lastObserved,
            now: now,
            verifiedLicense: verified
        )
    }

    public func refresh() {
        let now = Date()
        let firstLaunch = LicenseKeychainStore.loadOrInitializeFirstLaunch(now: now)
        let lastObserved = LicenseKeychainStore.loadLastObservedAt()
        LicenseKeychainStore.recordObservedTimestamp(now)

        var verified: LicensePayload?
        if let savedKey = LicenseKeychainStore.loadLicenseKey(), !publicKeyBase64.isEmpty {
            if case .success(let payload) = LicenseKeyCodec.verify(key: savedKey, publicKeyBase64: publicKeyBase64) {
                verified = payload
            }
        }
        status = TrialPolicyCore.evaluate(
            firstLaunchAt: firstLaunch,
            lastObservedAt: lastObserved,
            now: now,
            verifiedLicense: verified
        )
    }

    public func activate(licenseKey: String) -> Result<LicensePayload, LicenseVerificationError> {
        let result = LicenseKeyCodec.verify(key: licenseKey, publicKeyBase64: publicKeyBase64)
        if case .success(let payload) = result {
            LicenseKeychainStore.saveLicenseKey(licenseKey)
            status = .licensed(payload)
        }
        return result
    }

    public func deactivate() {
        LicenseKeychainStore.deleteLicenseKey()
        refresh()
    }
}
