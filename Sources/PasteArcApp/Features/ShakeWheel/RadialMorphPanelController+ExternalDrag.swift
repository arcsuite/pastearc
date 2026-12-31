import AppKit
import SwiftUI
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices

/// External system-wide drag monitoring for `RadialMorphPanelController` (Shake Wheel & Air Drag Hold).
extension RadialMorphPanelController {
    /// Watches for system-wide drag-and-drop gestures (plain text, links, code, colors, or files from ANY website or app).
    /// Throttled to ~75ms with synchronous `MainActor.assumeIsolated` changeCount checks (zero per-event Task allocations)
    /// and retries promised/lazy drag pasteboard payloads for up to 500ms before marking a changeCount as ignored.
    public var isExternalDragMonitoringActive: Bool {
        externalDragMonitor != nil
    }

    public func startExternalDragMonitoring<Content: View>(
        extractClip: @escaping @MainActor (NSPasteboard) -> ClipItem?,
        configuration: @escaping @MainActor () -> RadialWheelConfiguration,
        airClipConfig: @escaping @MainActor () -> AirClipConfiguration = { AirClipConfiguration() },
        hideInScreenSharing: @escaping @MainActor () -> Bool,
        fontScale: @escaping @MainActor () -> CGFloat = { 1.0 },
        onPrepareBasePayload: @escaping @MainActor (ClipItem) -> Void,
        onExecuteAsync: @escaping @MainActor (ClipItem, RadialMorphAction) async -> RadialMorphExecutionResult,
        onDropActivationResult: (@MainActor (DropActivationResult) -> Void)? = nil,
        onPinToAirOnDrop: (@MainActor (ClipItem, NSPoint, Bool) -> Void)? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        externalDragShouldBeActive = {
            let radialEnabled = configuration().isEnabled
            let airCfg = airClipConfig()
            let airDragEnabled = airCfg.isEnabled && airCfg.dragHoldKey != .disabled
            return radialEnabled || airDragEnabled
        }
        externalDragInstallAction = { [weak self] in
            guard let self else { return }
            self.teardownExternalDragMonitorOnly()
            self.lastObservedExternalDragChangeCount = NSPasteboard(name: .drag).changeCount
            self.pendingExternalDragChangeCount = nil
            self.lastExternalDragPollUptime = 0
            self.externalDragMonitor = ScopedEventMonitor.global(matching: .leftMouseDragged) { [weak self] _ in
                guard let self, self.trackingTimer == nil, !self.stateMachine.isActive else { return }
                let now = ProcessInfo.processInfo.systemUptime
                guard (now - self.lastExternalDragPollUptime) >= Self.externalDragPollMinInterval else { return }
                self.lastExternalDragPollUptime = now

                let dragPB = NSPasteboard(name: .drag)
                let currentCount = dragPB.changeCount
                guard currentCount != self.lastObservedExternalDragChangeCount else { return }

                let radialCfg = configuration()
                let airCfg = airClipConfig()
                let airDragEnabled = airCfg.isEnabled && airCfg.dragHoldKey != .disabled
                guard radialCfg.isEnabled || airDragEnabled else {
                    self.lastObservedExternalDragChangeCount = currentCount
                    self.pendingExternalDragChangeCount = nil
                    return
                }

                if let externalClip = extractClip(dragPB) {
                    self.lastObservedExternalDragChangeCount = currentCount
                    self.pendingExternalDragChangeCount = nil
                    self.beginDragSession(
                        for: externalClip,
                        configuration: radialCfg,
                        airClipConfig: airCfg,
                        hideInScreenSharing: hideInScreenSharing(),
                        fontScale: fontScale(),
                        onPrepareBasePayload: onPrepareBasePayload,
                        onExecuteAsync: onExecuteAsync,
                        onDropActivationResult: onDropActivationResult,
                        onPinToAirOnDrop: onPinToAirOnDrop,
                        content: content
                    )
                } else {
                    // Lazy/promised drag types (Safari, Chrome, Finder, Figma) may populate slightly after drag start.
                    // Allow a bounded retry window before locking out this changeCount.
                    if self.pendingExternalDragChangeCount != currentCount {
                        self.pendingExternalDragChangeCount = currentCount
                        self.pendingExternalDragFirstSeenAt = now
                    } else if (now - self.pendingExternalDragFirstSeenAt) >= Self.externalDragPromiseRetryWindow {
                        self.lastObservedExternalDragChangeCount = currentCount
                        self.pendingExternalDragChangeCount = nil
                    }
                }
            }
        }
        syncExternalDragMonitoring()
    }

    /// Dynamically installs or tears down the global `.leftMouseDragged` monitor so PasteArc has 0% drag-monitor wakeups
    /// whenever both Shake Wheel and Air Drag Hold are disabled or while the Mac is asleep/locked.
    public func syncExternalDragMonitoring(isSystemAsleep: Bool? = nil) {
        if let isSystemAsleep {
            isSystemAsleepForExternalDrag = isSystemAsleep
        }
        let shouldRun = !isSystemAsleepForExternalDrag && (externalDragShouldBeActive?() ?? false)
        if shouldRun {
            if externalDragMonitor == nil {
                externalDragInstallAction?()
            }
        } else {
            teardownExternalDragMonitorOnly()
        }
    }

    func teardownExternalDragMonitorOnly() {
        externalDragMonitor?.invalidate()
        externalDragMonitor = nil
        pendingExternalDragChangeCount = nil
    }

    public func stopExternalDragMonitoring() {
        teardownExternalDragMonitorOnly()
        externalDragShouldBeActive = nil
        externalDragInstallAction = nil
    }
}
