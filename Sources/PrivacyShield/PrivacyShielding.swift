import Foundation

/// Contract for evaluating whether a clipboard snapshot may be stored, masked, or ignored.
public protocol PrivacyShielding: Sendable {
    /// Stage 1 Zero-Read pre-check evaluated strictly from pasteboard UTI metadata & source bundle ID
    /// BEFORE reading any string or binary data from `NSPasteboard`.
    /// Returns a non-nil ignore reason if the clipboard update must be skipped untouched.
    func shouldIgnoreBeforeReading(
        pasteboardTypes: Set<String>,
        sourceBundleID: String?
    ) -> String?

    /// Full evaluation including Stage 1 metadata checks and Stage 2 secret pattern detection on plain text.
    func evaluate(
        pasteboardTypes: Set<String>,
        sourceBundleID: String?,
        plainText: String?
    ) -> PrivacyDecision
}

public extension PrivacyShielding {
    func shouldIgnoreBeforeReading(
        pasteboardTypes: Set<String>,
        sourceBundleID: String?
    ) -> String? {
        if case .ignore(let reason) = evaluate(
            pasteboardTypes: pasteboardTypes,
            sourceBundleID: sourceBundleID,
            plainText: nil
        ) {
            return reason
        }
        return nil
    }
}
