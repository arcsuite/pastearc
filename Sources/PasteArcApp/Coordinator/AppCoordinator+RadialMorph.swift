import AppKit
import Foundation
import AppCore
import ContentIntelligence
import CoreModels

/// Thin forwarding facade delegating Shake Wheel morph execution to `RadialMorphOrchestrator`.
extension AppCoordinator {
    public func executeRadialMorphActionAsync(
        _ action: RadialMorphAction,
        on item: ClipItem
    ) async -> RadialMorphExecutionResult {
        await radialMorphOrchestrator.executeRadialMorphActionAsync(action, on: item)
    }

    public func makeExternalDraggedClip(from dragPasteboard: NSPasteboard) -> ClipItem? {
        radialMorphOrchestrator.makeExternalDraggedClip(from: dragPasteboard)
    }

    public func fixSpellingAndCopy(_ item: ClipItem) {
        radialMorphOrchestrator.fixSpellingAndCopy(item)
    }

    public func copyQRCodePNG(for text: String, onCompleted: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        radialMorphOrchestrator.copyQRCodePNG(for: text, onCompleted: onCompleted)
    }

    public func removeBackgroundAndCopy(
        _ item: ClipItem,
        onMorphResult: (@MainActor @Sendable (_ deltaSummary: String?, _ chainedItem: ClipItem?) -> Void)? = nil
    ) {
        radialMorphOrchestrator.removeBackgroundAndCopy(item, onMorphResult: onMorphResult)
    }

    public func scanQRAndCopy(_ item: ClipItem) {
        radialMorphOrchestrator.scanQRAndCopy(item)
    }
}
