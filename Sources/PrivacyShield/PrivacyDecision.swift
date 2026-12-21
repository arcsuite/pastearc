import Foundation
import CoreModels

/// Outcome of evaluating a pasteboard capture against PasteArc's PrivacyShield.
public enum PrivacyDecision: Equatable, Sendable {
    case allowStandard
    case allowSensitive(autoExpireAfter: TimeInterval, reason: String)
    case ignore(reason: String)
}
