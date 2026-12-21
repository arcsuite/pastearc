import Foundation
import CoreModels

/// Describes how a selected clip should be dispatched back to the user's workflow.
public struct PasteRequest: Sendable {
    public let item: ClipItem
    public let asPlainText: Bool
    public let overrideText: String?

    public init(item: ClipItem, asPlainText: Bool = false, overrideText: String? = nil) {
        self.item = item
        self.asPlainText = asPlainText
        self.overrideText = overrideText
    }
}
