import AppKit
import Foundation

/// Native macOS NSServices provider enabling non-aggressive right-click → Services integration
/// across all macOS apps while remaining 100% compliant with Mac App Store App Sandbox (Guideline 2.4.5).
@MainActor
public final class PasteArcServiceProvider: NSObject {
    private let latestTextProvider: @MainActor () -> String?
    private let onPinTextToAir: @MainActor (String) -> Void

    public init(
        latestTextProvider: @escaping @MainActor () -> String?,
        onPinTextToAir: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.latestTextProvider = latestTextProvider
        self.onPinTextToAir = onPinTextToAir
    }

    @objc(insertFromPasteArc:userData:error:)
    public func insertFromPasteArc(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = latestTextProvider(), !text.isEmpty else {
            error.pointee = "PasteArc has no non-sensitive text clip available." as NSString
            return
        }
        pboard.clearContents()
        pboard.setString(text, forType: .string)
    }

    @objc(pinSelectionToAir:userData:error:)
    public func pinSelectionToAir(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            error.pointee = "Select text first to pin it to Air in PasteArc." as NSString
            return
        }
        onPinTextToAir(text)
    }
}
