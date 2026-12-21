import AppKit
import AppCore
import CoreModels
import PasteDispatch
import PlatformServices

/// Dedicated SRP extension for `FloatingPanelController` stage geometry, display re-clamping,
/// user drag/resize persistence, and normalized cross-display anchor restoration.
@MainActor
extension FloatingPanelController {
    /// Atomically adapts panel geometry for structural changes (viewMode / Timeline / Sequence Rail)
    /// directly from `restingAnchor` + `restingBaseWidth` (NEVER incrementally from a clamped frame),
    /// eliminating vertical step-shifting and permanent horizontal drift completely.
    public func adaptHeight(for spec: StageLayoutSpec, resetManualHeight: Bool = false) {
        currentViewMode = spec.viewMode
        if resetManualHeight { manualHeightOverride = nil }

        guard let panel = mainPanel,
              panel.isVisible,
              let visible = panel.screen?.visibleFrame ?? activeVisibleFrame() else {
            publishSlotAllocation(timeline: spec.showTimeline, sequence: spec.showSequenceRail)
            return
        }

        let anchor = restingAnchor ?? RestingStageAnchor(centerX: panel.frame.midX, topY: panel.frame.maxY)
        if restingAnchor == nil { restingAnchor = anchor }

        let baseW = restingBaseWidth ?? max(680, panel.frame.width - (allocatedSequenceSlot ? Self.sequenceRailExtraWidth : 0))
        if restingBaseWidth == nil { restingBaseWidth = baseW }

        let targetHeight = manualHeightOverride ?? Self.preferredHeight(for: spec, visibleHeight: visible.height)
        let targetFrame = resolvedClampedFrame(
            anchor: anchor,
            baseWidth: baseW,
            height: targetHeight,
            showSequenceRail: spec.showSequenceRail,
            in: visible
        )

        if spec.showTimeline != allocatedTimelineSlot || spec.showSequenceRail != allocatedSequenceSlot {
            publishSlotAllocation(timeline: spec.showTimeline, sequence: spec.showSequenceRail)
        }

        if abs(targetFrame.origin.x - panel.frame.origin.x) > 1
            || abs(targetFrame.origin.y - panel.frame.origin.y) > 1
            || abs(targetFrame.width - panel.frame.width) > 1
            || abs(targetFrame.height - panel.frame.height) > 1 {
            isSettingFrameProgrammatically = true
            panel.setFrame(targetFrame, display: true, animate: false)
            isSettingFrameProgrammatically = false
        }
    }

    /// Re-clamps visible panels onto valid `NSScreen.visibleFrame` bounds after display hot-plug or resolution changes.
    public func reclampToVisibleScreensIfNeeded() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let margin: CGFloat = 14

        if let panel = mainPanel, panel.isVisible {
            let targetVisible = panel.screen?.visibleFrame
                ?? screens.first(where: { $0.visibleFrame.intersects(panel.frame) })?.visibleFrame
                ?? DisplayGeometry.screen(containingOrNearestTo: NSPoint(x: panel.frame.midX, y: panel.frame.midY))?.visibleFrame
            if let vis = targetVisible {
                let clamped = DisplayGeometry.clampedRect(
                    panel.frame,
                    within: vis,
                    margin: margin,
                    minSize: NSSize(width: 680, height: 316)
                )
                if clamped != panel.frame {
                    isSettingFrameProgrammatically = true
                    panel.setFrame(clamped, display: true, animate: false)
                    isSettingFrameProgrammatically = false
                }
                let baseW = max(680, clamped.width - (allocatedSequenceSlot ? Self.sequenceRailExtraWidth : 0))
                restingBaseWidth = min(baseW, max(680, vis.width - margin * 2))
                restingAnchor = RestingStageAnchor(centerX: clamped.midX, topY: clamped.maxY)
            }
        }

        if let pill = queuePillPanel, pill.isVisible {
            let targetVisible = pill.screen?.visibleFrame
                ?? screens.first(where: { $0.visibleFrame.intersects(pill.frame) })?.visibleFrame
                ?? DisplayGeometry.screen(containingOrNearestTo: NSPoint(x: pill.frame.midX, y: pill.frame.midY))?.visibleFrame
            if let vis = targetVisible {
                let clamped = DisplayGeometry.clampedRect(pill.frame, within: vis, margin: margin)
                if clamped != pill.frame {
                    pill.setFrame(clamped, display: true, animate: false)
                }
            }
        }
    }

    public func windowDidMove(_ notification: Notification) {
        guard !isSettingFrameProgrammatically,
              let panel = notification.object as? SpotlightPanel,
              panel === mainPanel,
              panel.isVisible,
              !panel.isUserDragging,
              !panel.isUserResizing else { return }
        if let visible = panel.screen?.visibleFrame ?? activeVisibleFrame() {
            let centeredX = round(visible.midX - panel.frame.width / 2)
            saveUserRestingGeometry(panel.frame, in: visible, snappedToCenter: abs(panel.frame.origin.x - centeredX) < 1)
        } else {
            saveUserRestingGeometry(panel.frame, in: nil, snappedToCenter: false)
        }
    }

    func handleUserMoveCompleted(_ finalFrame: NSRect, snappedToCenter alreadySnapped: Bool, on panel: SpotlightPanel) {
        guard let visible = panel.screen?.visibleFrame
            ?? DisplayGeometry.screen(containingOrNearestTo: NSPoint(x: finalFrame.midX, y: finalFrame.midY))?.visibleFrame
            ?? activeVisibleFrame() else {
            saveUserRestingGeometry(finalFrame, in: nil, snappedToCenter: alreadySnapped)
            return
        }
        var resolved = DisplayGeometry.clampedRect(
            finalFrame,
            within: visible,
            margin: 14,
            minSize: NSSize(width: 680, height: 316)
        )
        let centeredX = round(visible.midX - resolved.width / 2)
        let bypassSnap = NSEvent.modifierFlags.contains(.option)
        let snappedToCenter = alreadySnapped || (!bypassSnap && abs(resolved.origin.x - centeredX) <= 28)
        if snappedToCenter && abs(resolved.origin.x - centeredX) >= 1 {
            resolved.origin.x = centeredX
            if !alreadySnapped {
                HapticDetentEngine.alignmentSnap()
            }
        }
        if resolved != panel.frame {
            isSettingFrameProgrammatically = true
            panel.setFrame(resolved, display: true, animate: false)
            isSettingFrameProgrammatically = false
        }
        saveUserRestingGeometry(resolved, in: visible, snappedToCenter: snappedToCenter)
    }

    public func windowDidResize(_ notification: Notification) {
        guard !isSettingFrameProgrammatically,
              let panel = notification.object as? SpotlightPanel,
              panel === mainPanel,
              panel.isVisible,
              !panel.isUserResizing else { return }
        manualHeightOverride = panel.frame.height
        saveUserRestingGeometry(panel.frame, in: panel.screen?.visibleFrame ?? activeVisibleFrame(), snappedToCenter: false)
    }

    public func resetWindowFrame(for spec: StageLayoutSpec) {
        SettingsStore.remove(for: .savedWindowWidth)
        SettingsStore.remove(for: .savedStageAnchorNormalized)
        SettingsStore.remove(for: .legacyWindowTopOrigin)
        SettingsStore.remove(for: .legacyWindowFrame)
        manualHeightOverride = nil
        restingAnchor = nil
        restingBaseWidth = nil
        publishSlotAllocation(timeline: spec.showTimeline, sequence: spec.showSequenceRail)
        if let panel = mainPanel, let frame = computeStageFrame(for: spec) {
            isSettingFrameProgrammatically = true
            panel.setFrame(frame, display: true, animate: true)
            isSettingFrameProgrammatically = false
        }
    }

    func saveUserRestingGeometry(_ frame: NSRect, in visible: NSRect?, snappedToCenter: Bool) {
        let baseWidth = max(680, frame.width - (isSequenceRailOpen ? Self.sequenceRailExtraWidth : 0))
        restingBaseWidth = baseWidth
        restingAnchor = RestingStageAnchor(centerX: frame.midX, topY: frame.maxY)
        SettingsStore.set(Double(baseWidth), for: .savedWindowWidth)
        // Clean up any legacy raw pixel top-left origin that caused cross-display & Sequence drift
        SettingsStore.remove(for: .legacyWindowTopOrigin)
        SettingsStore.remove(for: .legacyWindowFrame)
        if let visible,
           let normalized = StageGeometryCore.normalizedAnchor(for: frame, in: visible, snappedToCenter: snappedToCenter) {
            SettingsStore.set(NSStringFromPoint(normalized), for: .savedStageAnchorNormalized)
        }
    }

    /// Computes clean, rock-steady height per structural mode (never jumps on tab switches, search, or Timeline scrubbing).
    public static func preferredHeight(for spec: StageLayoutSpec, visibleHeight: CGFloat) -> CGFloat {
        StageGeometryCore.preferredHeight(
            viewMode: spec.viewMode,
            showTimeline: spec.showTimeline,
            visibleHeight: visibleHeight
        )
    }

    /// Resolves a symmetrically centered, top-anchored, screen-clamped frame directly from the resting anchor
    /// without mutating the resting anchor itself.
    func resolvedClampedFrame(
        anchor: RestingStageAnchor,
        baseWidth: CGFloat,
        height: CGFloat,
        showSequenceRail: Bool,
        in visible: NSRect
    ) -> NSRect {
        StageGeometryCore.resolvedClampedFrame(
            anchor: anchor,
            baseWidth: baseWidth,
            height: height,
            showSequenceRail: showSequenceRail,
            in: visible
        )
    }

    func computeStageFrame(for spec: StageLayoutSpec) -> NSRect? {
        guard let visible = activeVisibleFrame() else { return nil }
        let margin: CGFloat = 14
        let height = Self.preferredHeight(for: spec, visibleHeight: visible.height)
        let baseHeight = Self.preferredHeight(
            for: StageLayoutSpec(viewMode: spec.viewMode, showTimeline: false, showSequenceRail: false),
            visibleHeight: visible.height
        )
        isSequenceRailOpen = spec.showSequenceRail

        let savedW = CGFloat(SettingsStore.double(for: .savedWindowWidth, default: 0))
        let defaultW = min(max(visible.width * 0.52, 860), min(1020, visible.width - margin * 2))
        let baseW = (savedW >= 680 && savedW <= 1440)
            ? min(savedW, visible.width - margin * 2)
            : defaultW
        restingBaseWidth = baseW

        // One-time cleanup of legacy raw pixel top-left origin that caused permanent side drift
        if SettingsStore.hasValue(for: .legacyWindowTopOrigin) {
            SettingsStore.remove(for: .legacyWindowTopOrigin)
            SettingsStore.remove(for: .legacyWindowFrame)
        }

        let parsedNormalized = SettingsStore.string(for: .savedStageAnchorNormalized).map(NSPointFromString)
        let anchor = StageGeometryCore.denormalizedAnchor(
            normalized: parsedNormalized,
            in: visible,
            baseHeight: baseHeight
        )
        restingAnchor = anchor

        return resolvedClampedFrame(
            anchor: anchor,
            baseWidth: baseW,
            height: height,
            showSequenceRail: spec.showSequenceRail,
            in: visible
        )
    }

    func activeVisibleFrame() -> NSRect? {
        DisplayGeometry.activeVisibleFrame()
    }
}
