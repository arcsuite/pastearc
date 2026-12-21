import Foundation
import os
import CoreModels

/// Live payload representation for Lazy Dynamic `NSItemProvider` delivery during internal drags.
public enum DynamicDragPayload: Equatable, Sendable {
    case text(String)
    case imageData(Data, uti: String)
    case fileURLs([URL])

    public var isText: Bool {
        if case .text = self { return true }
        return false
    }

    public var isImage: Bool {
        if case .imageData = self { return true }
        return false
    }

    public var isFileURLs: Bool {
        if case .fileURLs = self { return true }
        return false
    }
}

/// Structured completion outcome returned by `AppCoordinator.executeRadialMorphActionAsync`.
public struct RadialMorphExecutionResult: Sendable {
    public let succeeded: Bool
    public let producesClipboardPayload: Bool
    public let deltaSummary: String?
    public let previewSnippet: String?
    public let chainedItem: ClipItem?
    public let payloadOverride: DynamicDragPayload?

    public init(
        succeeded: Bool,
        producesClipboardPayload: Bool,
        deltaSummary: String? = nil,
        previewSnippet: String? = nil,
        chainedItem: ClipItem? = nil,
        payloadOverride: DynamicDragPayload? = nil
    ) {
        self.succeeded = succeeded
        self.producesClipboardPayload = producesClipboardPayload
        self.deltaSummary = deltaSummary
        self.previewSnippet = previewSnippet
        self.chainedItem = chainedItem
        self.payloadOverride = payloadOverride
    }
}

/// Thread-safe live payload registry backing Lazy Dynamic `NSItemProvider`s for internal PasteArc drags.
/// `NSItemProvider` invokes its data-representation closure on an arbitrary background XPC queue at drop time;
/// reading from this `OSAllocatedUnfairLock`-backed registry guarantees zero main-thread deadlocks and keeps
/// recent sessions alive briefly after mouseUp so AppKit's asynchronous drop handoff always resolves the morphed payload.
public final class DynamicDragPayloadRegistry: @unchecked Sendable {
    public static let shared = DynamicDragPayloadRegistry()

    private struct SessionEntry: @unchecked Sendable {
        let initialPayload: DynamicDragPayload
        var currentPayload: DynamicDragPayload
        var didMorph: Bool
        var payloadTypeChanged: Bool
        var deliveredMorphedNatively: Bool
        var createdOrder: UInt64
        var inFlightGroup: DispatchGroup?
    }

    private struct State: @unchecked Sendable {
        var entries: [UUID: SessionEntry] = [:]
        var activeSessionID: UUID?
        var nextOrder: UInt64 = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private static let maxRetainedSessions = 6

    public init() {}

    @discardableResult
    public func beginSession(initialPayload: DynamicDragPayload) -> UUID {
        let id = UUID()
        let evictedGroups: [DispatchGroup] = lock.withLock { state in
            var evicted: [DispatchGroup] = []
            state.nextOrder &+= 1
            state.entries[id] = SessionEntry(
                initialPayload: initialPayload,
                currentPayload: initialPayload,
                didMorph: false,
                payloadTypeChanged: false,
                deliveredMorphedNatively: false,
                createdOrder: state.nextOrder,
                inFlightGroup: nil
            )
            state.activeSessionID = id
            if state.entries.count > Self.maxRetainedSessions {
                let oldestKeys = state.entries
                    .sorted { $0.value.createdOrder < $1.value.createdOrder }
                    .prefix(state.entries.count - Self.maxRetainedSessions)
                    .map(\.key)
                for key in oldestKeys where key != id {
                    if let removed = state.entries.removeValue(forKey: key),
                       let group = removed.inFlightGroup {
                        evicted.append(group)
                    }
                }
            }
            return evicted
        }
        for group in evictedGroups {
            group.leave()
        }
        return id
    }

    /// Marks an asynchronous morph as in-flight for `sessionID` so any background XPC `NSItemProvider`
    /// drop reader calling `awaitCurrentPayload` waits for the morphed payload before handing bytes to the target app.
    public func beginMorphInFlight(for sessionID: UUID? = nil) {
        lock.withLock { state in
            guard let id = sessionID ?? state.activeSessionID,
                  var entry = state.entries[id] else {
                return
            }
            entry.deliveredMorphedNatively = false
            if entry.inFlightGroup == nil {
                let group = DispatchGroup()
                group.enter()
                entry.inFlightGroup = group
            }
            state.entries[id] = entry
        }
    }

    /// Completes an in-flight morph, optionally updating the live payload, and unblocks all waiting XPC drop readers.
    public func completeMorphInFlight(for sessionID: UUID? = nil, payload: DynamicDragPayload?) {
        let groupToLeave: DispatchGroup? = lock.withLock { state in
            guard let id = sessionID ?? state.activeSessionID,
                  var entry = state.entries[id] else {
                return nil
            }
            if let payload {
                let sameCategory = (entry.initialPayload.isText && payload.isText)
                    || (entry.initialPayload.isImage && payload.isImage)
                    || (entry.initialPayload.isFileURLs && payload.isFileURLs)
                entry.currentPayload = payload
                entry.didMorph = true
                entry.payloadTypeChanged = !sameCategory
                entry.deliveredMorphedNatively = false
            }
            let group = entry.inFlightGroup
            entry.inFlightGroup = nil
            state.entries[id] = entry
            return group
        }
        groupToLeave?.leave()
    }

    /// Cancels an in-flight morph without altering the payload and immediately unblocks any waiting XPC drop readers.
    public func cancelMorphInFlight(for sessionID: UUID? = nil) {
        completeMorphInFlight(for: sessionID, payload: nil)
    }

    public func updatePayload(_ payload: DynamicDragPayload, for sessionID: UUID? = nil) {
        lock.withLock { state in
            guard let id = sessionID ?? state.activeSessionID,
                  var entry = state.entries[id] else {
                return
            }
            let sameCategory = (entry.initialPayload.isText && payload.isText)
                || (entry.initialPayload.isImage && payload.isImage)
                || (entry.initialPayload.isFileURLs && payload.isFileURLs)
            entry.currentPayload = payload
            entry.didMorph = true
            entry.payloadTypeChanged = !sameCategory
            entry.deliveredMorphedNatively = false
            state.entries[id] = entry
        }
    }

    public func restoreInitialPayload(for sessionID: UUID? = nil) {
        let groupToLeave: DispatchGroup? = lock.withLock { state in
            guard let id = sessionID ?? state.activeSessionID,
                  var entry = state.entries[id] else {
                return nil
            }
            entry.currentPayload = entry.initialPayload
            entry.didMorph = false
            entry.payloadTypeChanged = false
            entry.deliveredMorphedNatively = false
            let group = entry.inFlightGroup
            entry.inFlightGroup = nil
            state.entries[id] = entry
            return group
        }
        groupToLeave?.leave()
    }

    public func currentPayload(for sessionID: UUID) -> DynamicDragPayload? {
        lock.withLock { $0.entries[sessionID]?.currentPayload }
    }

    /// Awaits any in-flight async morph on a background XPC queue (never blocks the main thread)
    /// before returning the latest payload for `NSItemProvider` drop delivery.
    public func awaitCurrentPayload(for sessionID: UUID, timeoutSeconds: TimeInterval = 2.5) -> DynamicDragPayload? {
        if !Thread.isMainThread {
            let group = lock.withLock { $0.entries[sessionID]?.inFlightGroup }
            if let group {
                _ = group.wait(timeout: .now() + timeoutSeconds)
            }
        }
        return lock.withLock { $0.entries[sessionID]?.currentPayload }
    }

    public func didPayloadTypeChange(for sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        return lock.withLock { $0.entries[sessionID]?.payloadTypeChanged ?? false }
    }

    public func hasMorphedOverride(for sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        return lock.withLock { $0.entries[sessionID]?.didMorph ?? false }
    }

    public func isMorphInFlight(for sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        return lock.withLock { $0.entries[sessionID]?.inFlightGroup != nil }
    }

    public func markMorphedPayloadDeliveredNatively(for sessionID: UUID) {
        lock.withLock { state in
            guard var entry = state.entries[sessionID], entry.didMorph else { return }
            entry.deliveredMorphedNatively = true
            state.entries[sessionID] = entry
        }
    }

    public func wasMorphedPayloadDeliveredNatively(for sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        return lock.withLock { $0.entries[sessionID]?.deliveredMorphedNatively ?? false }
    }

    public func markSessionInactive(_ sessionID: UUID?) {
        lock.withLock { state in
            if state.activeSessionID == sessionID {
                state.activeSessionID = nil
            }
        }
    }
}

/// Explicit lifecycle phase for the Shake Wheel (Radial Morph) controller.
public enum ShakeWheelPhase: Equatable, Sendable {
    case idle
    case trackingDrag(isInternal: Bool)
    case wheelOpen(isPreview: Bool)
    case morphing(action: RadialMorphAction)
    case completingDrop
}

/// Pure, unit-testable state machine governing Shake Wheel transitions, replacing scattered boolean flags.
public struct ShakeWheelStateMachine: Equatable, Sendable {
    public private(set) var phase: ShakeWheelPhase = .idle
    public private(set) var isInternalDrag: Bool = false
    public private(set) var didApplyMorph: Bool = false
    public private(set) var didAutoHideMainPanel: Bool = false
    public private(set) var sessionGeneration: UInt64 = 0

    public init() {}

    public var isWheelVisible: Bool {
        switch phase {
        case .wheelOpen:
            return true
        case .morphing:
            return true
        case .idle, .trackingDrag, .completingDrop:
            return false
        }
    }

    public var isActive: Bool {
        phase != .idle
    }

    public var isMorphing: Bool {
        if case .morphing = phase { return true }
        return false
    }

    public mutating func beginDrag(isInternal: Bool) {
        sessionGeneration &+= 1
        isInternalDrag = isInternal
        didApplyMorph = false
        didAutoHideMainPanel = false
        phase = .trackingDrag(isInternal: isInternal)
    }

    public mutating func openWheel(isPreview: Bool = false) {
        if isPreview {
            sessionGeneration &+= 1
            isInternalDrag = false
            didApplyMorph = false
            didAutoHideMainPanel = false
        }
        phase = .wheelOpen(isPreview: isPreview)
    }

    public mutating func markMainPanelAutoHidden() {
        didAutoHideMainPanel = true
    }

    public mutating func beginMorph(action: RadialMorphAction) {
        phase = .morphing(action: action)
    }

    public mutating func finishMorph(succeeded: Bool, producesClipboardPayload: Bool, wheelStillOpen: Bool) {
        if succeeded && producesClipboardPayload {
            didApplyMorph = true
        }
        if case .morphing = phase {
            phase = wheelStillOpen ? .wheelOpen(isPreview: false) : .trackingDrag(isInternal: isInternalDrag)
        }
    }

    public mutating func undoMorph() {
        didApplyMorph = false
        if case .morphing = phase {
            phase = .wheelOpen(isPreview: false)
        }
    }

    public mutating func dismissWheelKeepDragging() {
        phase = .trackingDrag(isInternal: isInternalDrag)
    }

    public mutating func beginDropCompletion() {
        phase = .completingDrop
    }

    public mutating func reset() {
        sessionGeneration &+= 1
        phase = .idle
        isInternalDrag = false
        didApplyMorph = false
        didAutoHideMainPanel = false
    }
}

/// Materializes Shake-Wheel file & image-file morph outputs directly alongside the original file on disk
/// with collision-safe unique naming (never overwriting existing files).
public enum RadialFileMaterializer {
    /// Saves `payload` next to `sourceItem`'s original user file on disk when applicable.
    /// Returns the newly created destination `URL`, or `nil` for text-only actions or non-disk/temp sources.
    public static func materializeAlongsideSource(
        sourceItem: ClipItem,
        payload: DynamicDragPayload,
        action: RadialMorphAction
    ) -> URL? {
        materializeAllAlongsideSource(sourceItem: sourceItem, payload: payload, action: action).first
    }

    /// Saves all generated file or image outputs in `payload` alongside `sourceItem`'s original disk file
    /// using collision-safe unique naming. Preserves multi-file outputs cleanly without dropping secondary URLs.
    public static func materializeAllAlongsideSource(
        sourceItem: ClipItem,
        payload: DynamicDragPayload,
        action: RadialMorphAction
    ) -> [URL] {
        guard let sourceFileURL = firstUserDiskFileURL(for: sourceItem) else { return [] }
        let parentDir = sourceFileURL.deletingLastPathComponent()
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: parentDir.path) else { return [] }

        switch payload {
        case .fileURLs(let generatedURLs):
            var savedURLs: [URL] = []
            for generated in generatedURLs where fm.fileExists(atPath: generated.path) {
                var isDir: ObjCBool = false
                fm.fileExists(atPath: generated.path, isDirectory: &isDir)
                let destURL: URL
                if isDir.boolValue {
                    destURL = uniqueDestinationURL(in: parentDir, baseName: generated.lastPathComponent, fileExtension: "")
                } else {
                    destURL = uniqueDestinationURL(
                        in: parentDir,
                        baseName: generated.deletingPathExtension().lastPathComponent,
                        fileExtension: generated.pathExtension
                    )
                }
                do {
                    try fm.copyItem(at: generated, to: destURL)
                    savedURLs.append(destURL)
                } catch {
                    continue
                }
            }
            return savedURLs

        case .imageData(let data, let uti):
            guard !data.isEmpty else { return [] }
            let ext = fileExtension(forUTI: uti)
            let rawStem = sourceFileURL.deletingPathExtension().lastPathComponent
            let suffix: String
            switch action {
            case .imageResize50: suffix = "-50%"
            case .imageResize25: suffix = "-25%"
            case .imageSquareCrop: suffix = "-1x1"
            case .imageRemoveBackground: suffix = "-nobg"
            case .fileVideoThumbnail: suffix = "-frame"
            default: suffix = ""
            }
            let destURL = uniqueDestinationURL(in: parentDir, baseName: rawStem + suffix, fileExtension: ext)
            do {
                try data.write(to: destURL, options: [.atomic])
                return [destURL]
            } catch {
                return []
            }

        case .text:
            return []
        }
    }

    /// Returns the first real user-owned file URL for `item`, excluding `/tmp` and PasteArc's internal blob store.
    public static func firstUserDiskFileURL(for item: ClipItem) -> URL? {
        let fm = FileManager.default
        let tempPath = fm.temporaryDirectory.standardizedFileURL.path
        for raw in item.fileURLStrings {
            guard let url = URL(string: raw), url.isFileURL else { continue }
            let stdPath = url.standardizedFileURL.path
            guard fm.fileExists(atPath: stdPath) else { continue }
            if stdPath.hasPrefix(tempPath)
                || stdPath.hasPrefix("/tmp/")
                || stdPath.hasPrefix("/private/tmp/")
                || stdPath.hasPrefix("/var/folders/")
                || stdPath.hasPrefix("/private/var/folders/")
                || stdPath.contains("/Application Support/PasteArc/blobs") {
                continue
            }
            return url
        }
        return nil
    }

    public static func uniqueDestinationURL(in directory: URL, baseName: String, fileExtension: String) -> URL {
        let fm = FileManager.default
        let cleanBase = baseName.isEmpty ? "Output" : baseName
        let extSuffix = fileExtension.isEmpty ? "" : ".\(fileExtension)"
        var candidate = directory.appendingPathComponent("\(cleanBase)\(extSuffix)")
        var counter = 2
        while fm.fileExists(atPath: candidate.path) && counter < 999 {
            candidate = directory.appendingPathComponent("\(cleanBase) \(counter)\(extSuffix)")
            counter += 1
        }
        return candidate
    }

    private static func fileExtension(forUTI uti: String) -> String {
        switch uti {
        case "public.jpeg": return "jpg"
        case "public.heic": return "heic"
        case "public.avif": return "avif"
        case "public.tiff": return "tiff"
        case "com.adobe.pdf": return "pdf"
        default: return "png"
        }
    }
}
