import Foundation
import LocalAuthentication

/// Structured outcome for biometric / device-owner authentication (strictly fail-closed).
public enum BiometricAuthResult: Equatable, Sendable {
    case authenticated
    case cancelled
    case unavailable(String)
    case failed(String)

    public var isAuthenticated: Bool {
        if case .authenticated = self { return true }
        return false
    }

    public var userFacingFailureReason: String? {
        switch self {
        case .authenticated:
            return nil
        case .cancelled:
            return "Authentication cancelled."
        case .unavailable(let detail):
            return detail.isEmpty ? "macOS authentication is unavailable on this Mac." : detail
        case .failed(let detail):
            return detail.isEmpty ? "Authentication failed." : detail
        }
    }
}

/// Protocol abstraction over `LAContext` for deterministic unit testing of fail-closed auth paths.
@MainActor
public protocol BiometricAuthEvaluating {
    func canEvaluateDeviceOwnerAuth() -> (available: Bool, reason: String?)
    func evaluateDeviceOwnerAuth(reason: String) async -> BiometricAuthResult
}

@MainActor
public struct DefaultLocalAuthEvaluator: BiometricAuthEvaluating {
    public init() {}

    public func canEvaluateDeviceOwnerAuth() -> (available: Bool, reason: String?) {
        let ctx = LAContext()
        var err: NSError?
        let ok = ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err)
        return (ok, err?.localizedDescription)
    }

    public func evaluateDeviceOwnerAuth(reason: String) async -> BiometricAuthResult {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            return .unavailable(err?.localizedDescription ?? "Touch ID or macOS login password is not configured.")
        }
        return await withCheckedContinuation { continuation in
            ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, evalError in
                if success {
                    continuation.resume(returning: .authenticated)
                    return
                }
                if let laErr = evalError as? LAError,
                   laErr.code == .userCancel || laErr.code == .systemCancel || laErr.code == .appCancel {
                    continuation.resume(returning: .cancelled)
                } else {
                    continuation.resume(returning: .failed(evalError?.localizedDescription ?? "Authentication failed."))
                }
            }
        }
    }
}

/// Native macOS Touch ID / Apple Watch / Passcode authentication helper via `LocalAuthentication`.
/// Strictly **fail-closed**: if macOS cannot evaluate device-owner authentication, access is denied.
@MainActor
public enum BiometricAuthManager {
    public static var evaluator: any BiometricAuthEvaluating = DefaultLocalAuthEvaluator()

    public static var isDeviceOwnerAuthAvailable: Bool {
        evaluator.canEvaluateDeviceOwnerAuth().available
    }

    public static var biometryLabel: String {
        let ctx = LAContext()
        var err: NSError?
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
        switch ctx.biometryType {
        case .touchID: return "Touch ID"
        case .faceID: return "Face ID"
        case .opticID: return "Optic ID"
        default: return "Touch ID / Password"
        }
    }

    public static func authenticateResult(reason: String) async -> BiometricAuthResult {
        let check = evaluator.canEvaluateDeviceOwnerAuth()
        guard check.available else {
            return .unavailable(check.reason ?? "Touch ID or macOS password authentication is unavailable.")
        }
        return await evaluator.evaluateDeviceOwnerAuth(reason: reason)
    }

    public static func authenticate(reason: String) async -> Bool {
        await authenticateResult(reason: reason).isAuthenticated
    }
}
