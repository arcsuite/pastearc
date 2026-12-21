import Foundation
import CoreModels

/// Contract for observing macOS clipboard changes with low idle energy cost.
@MainActor
public protocol ClipboardMonitoring: AnyObject {
    var isPaused: Bool { get set }
    func start(onCapture: @escaping @Sendable (ClipItem) -> Void)
    func stop()
}
