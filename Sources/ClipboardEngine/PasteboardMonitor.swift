import AppKit
import Foundation
import CoreModels
import PrivacyShield
import StorageEngine

/// Energy-efficient, adaptive NSPasteboard monitor.
/// Polls every 150ms when active (500ms in Low Power Mode) plus immediate polls on app switch,
/// enforces Stage-1 Zero-Read privacy filtering before touching pasteboard payloads,
/// applies Safe Mode for heavy lazy-provider apps (Adobe Creative Cloud, Excel),
/// and offloads PNG conversion, oversized-text offloading, SHA-256 hashing & blob disk I/O off the Main Thread.
@MainActor
public final class PasteboardMonitor: ClipboardMonitoring {
    public var isPaused: Bool = false {
        didSet {
            guard isPaused != oldValue, onCapture != nil else { return }
            if isPaused {
                timer?.invalidate()
                timer = nil
            } else {
                lastObservedChangeCount = pasteboard.changeCount
                lastActivityUptime = ProcessInfo.processInfo.systemUptime
                pollingTier = .active
                scheduleAdaptiveTimer()
            }
        }
    }
    /// When enabled, Adobe Creative Cloud & Microsoft Excel use Safe Mode (Text & Colors Only)
    /// so heavy lazy `NSPasteboardItemDataProvider`s are never triggered on Cmd+C.
    public var safeModeForCreativeApps: Bool = true
    /// Optional predicate (e.g. Finder Cut `⌘X` history suppression) checked before reading pasteboard payloads.
    public var shouldIgnoreChangeCount: (@MainActor (Int) -> Bool)? = nil

    /// Texts larger than this threshold have their full UTF-8 payload offloaded to `ContentAddressedBlobStore`
    /// while SQLite/UI retain a crisp bounded preview so 30MB copies never stall the app.
    public nonisolated static let maxInlinePreviewCharacters: Int = 16_000
    public nonisolated static let oversizeTextThresholdCharacters: Int = 100_000

    /// Progressive backoff delays (2.55s total) for Continuity / Universal Clipboard payloads streaming from iPhone/iPad.
    private static let universalClipboardBackoffMs: [Int] = [250, 350, 500, 650, 800]

    private enum PollingTier: Equatable {
        case active
        case idle
        case deepIdle
    }

    private let pasteboard: NSPasteboard
    private let privacyShield: any PrivacyShielding
    private let blobStore: ContentAddressedBlobStore?
    private let activeInterval: TimeInterval
    private let idleInterval: TimeInterval = 0.50
    private let idleBackoffThreshold: TimeInterval = 15.0
    private let deepIdleInterval: TimeInterval = 1.0
    private let deepIdleBackoffThreshold: TimeInterval = 60.0
    private let lowPowerInterval: TimeInterval
    private var timer: Timer?
    private var powerObserver: (any NSObjectProtocol)?
    private var appSwitchObserver: (any NSObjectProtocol)?
    private var appActiveObserver: (any NSObjectProtocol)?
    private var lastObservedChangeCount: Int
    private var lastActivityUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var pollingTier: PollingTier = .active
    private var onCapture: (@Sendable (ClipItem) -> Void)?

    public init(
        pasteboard: NSPasteboard = .general,
        privacyShield: any PrivacyShielding = DefaultPrivacyShield(),
        blobStore: ContentAddressedBlobStore? = nil,
        activeInterval: TimeInterval = 0.15,
        lowPowerInterval: TimeInterval = 0.50
    ) {
        self.pasteboard = pasteboard
        self.privacyShield = privacyShield
        self.blobStore = blobStore
        self.activeInterval = activeInterval
        self.lowPowerInterval = lowPowerInterval
        self.lastObservedChangeCount = pasteboard.changeCount
    }

    public func start(onCapture: @escaping @Sendable (ClipItem) -> Void) {
        stop()
        self.onCapture = onCapture
        self.lastObservedChangeCount = pasteboard.changeCount
        self.lastActivityUptime = ProcessInfo.processInfo.systemUptime
        self.pollingTier = .active
        if !isPaused {
            scheduleAdaptiveTimer()
        }

        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleAdaptiveTimer()
            }
        }

        // Catch rapid copies right before switching apps without waiting for the next timer tick
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.bumpToActiveCadenceAndPoll()
            }
        }

        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollIfNeeded()
            }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
            self.powerObserver = nil
        }
        if let appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appSwitchObserver)
            self.appSwitchObserver = nil
        }
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
            self.appActiveObserver = nil
        }
        onCapture = nil
    }

    private func scheduleAdaptiveTimer() {
        timer?.invalidate()
        timer = nil
        guard onCapture != nil, !isPaused else { return }
        let interval: TimeInterval
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            interval = max(lowPowerInterval, pollingTier == .deepIdle ? deepIdleInterval : lowPowerInterval)
        } else {
            switch pollingTier {
            case .active: interval = activeInterval
            case .idle: interval = idleInterval
            case .deepIdle: interval = deepIdleInterval
            }
        }
        let scheduled = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollIfNeeded()
            }
        }
        scheduled.tolerance = interval * 0.3
        RunLoop.main.add(scheduled, forMode: .common)
        self.timer = scheduled
    }

    private func bumpToActiveCadenceAndPoll() {
        guard !isPaused else { return }
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
        if pollingTier != .active {
            pollingTier = .active
            scheduleAdaptiveTimer()
        }
        pollIfNeeded()
    }

    private func resolveSourceApp(from types: Set<String>) -> (bundleID: String?, appName: String?) {
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        var bundleID = frontmostApp?.bundleIdentifier
        var appName = frontmostApp?.localizedName

        // Honor explicit `org.nspasteboard.source` when background/menu-bar apps declare their own bundle ID.
        if types.contains(PasteboardContentExtractor.nspasteboardSourceType),
           let declaredSource = pasteboard.string(forType: NSPasteboard.PasteboardType(PasteboardContentExtractor.nspasteboardSourceType))?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !declaredSource.isEmpty {
            bundleID = declaredSource
            if declaredSource != frontmostApp?.bundleIdentifier {
                appName = NSRunningApplication.runningApplications(withBundleIdentifier: declaredSource).first?.localizedName
                    ?? declaredSource.split(separator: ".").last.map(String.init)
                    ?? appName
            }
        }
        return (bundleID, appName)
    }

    private func pollIfNeeded() {
        guard !isPaused else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let currentCount = pasteboard.changeCount
        guard currentCount != lastObservedChangeCount else {
            let idleElapsed = now - lastActivityUptime
            let targetTier: PollingTier
            if idleElapsed >= deepIdleBackoffThreshold {
                targetTier = .deepIdle
            } else if idleElapsed >= idleBackoffThreshold {
                targetTier = .idle
            } else {
                targetTier = .active
            }
            if targetTier != pollingTier {
                pollingTier = targetTier
                scheduleAdaptiveTimer()
            }
            return
        }
        lastObservedChangeCount = currentCount
        lastActivityUptime = now
        if pollingTier != .active {
            pollingTier = .active
            scheduleAdaptiveTimer()
        }

        if shouldIgnoreChangeCount?(currentCount) == true { return }

        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        // Fast self-capture guard before reading any pasteboard metadata or strings
        if types.contains("com.pastearc.internal") { return }

        let (bundleID, appName) = resolveSourceApp(from: types)
        if bundleID == Bundle.main.bundleIdentifier { return }

        // Stage 1 Zero-Read Privacy Shield: reject password managers, concealed/transient markers,
        // text expanders, and ignored Universal Clipboard BEFORE reading any payload bytes.
        if privacyShield.shouldIgnoreBeforeReading(
            pasteboardTypes: types,
            sourceBundleID: bundleID
        ) != nil {
            return
        }

        let captureMode = AppCompatibilityDefaults.defaultCaptureMode(
            forBundleID: bundleID,
            safeModeForCreativeApps: safeModeForCreativeApps
        )
        if captureMode == .ignore { return }

        // Only read plainText when `public.utf8-plain-text` is actually advertised to avoid lazy string synthesis.
        let plainText: String? = types.contains(NSPasteboard.PasteboardType.string.rawValue)
            ? pasteboard.string(forType: .string)
            : nil

        let decision = privacyShield.evaluate(
            pasteboardTypes: types,
            sourceBundleID: bundleID,
            plainText: plainText
        )
        if case .ignore = decision { return }

        let observedAt = Date()
        if let extracted = PasteboardContentExtractor.extract(
            from: pasteboard,
            sourceBundleID: bundleID,
            sourceAppName: appName,
            captureMode: captureMode
        ) {
            dispatchMaterialize(extracted: extracted, decision: decision, observedAt: observedAt)
        } else if types.contains(PasteboardContentExtractor.remoteClipboardMarker) {
            // Universal Clipboard (iPhone / iPad) may still be streaming over Continuity; retry with progressive backoff.
            let expectedCount = currentCount
            Task { @MainActor [weak self] in
                for delayMs in Self.universalClipboardBackoffMs {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard let self,
                          !self.isPaused,
                          self.onCapture != nil,
                          self.pasteboard.changeCount == expectedCount else { return }
                    let retryTypes = Set((self.pasteboard.types ?? []).map(\.rawValue))
                    if self.privacyShield.shouldIgnoreBeforeReading(
                        pasteboardTypes: retryTypes,
                        sourceBundleID: bundleID
                    ) != nil {
                        return
                    }
                    let retryText: String? = retryTypes.contains(NSPasteboard.PasteboardType.string.rawValue)
                        ? self.pasteboard.string(forType: .string)
                        : nil
                    let retryDecision = self.privacyShield.evaluate(
                        pasteboardTypes: retryTypes,
                        sourceBundleID: bundleID,
                        plainText: retryText
                    )
                    if case .ignore = retryDecision { return }
                    if let retryExtracted = PasteboardContentExtractor.extract(
                        from: self.pasteboard,
                        sourceBundleID: bundleID,
                        sourceAppName: appName,
                        captureMode: captureMode
                    ) {
                        self.dispatchMaterialize(extracted: retryExtracted, decision: retryDecision, observedAt: observedAt)
                        return
                    }
                }
            }
        }
    }

    private func dispatchMaterialize(extracted: ExtractedClipPayload, decision: PrivacyDecision, observedAt: Date) {
        let callback = onCapture
        let store = blobStore

        // Offload PNG conversion, oversized text offloading, hashing & disk blob write off Main Thread.
        Task.detached(priority: .utility) {
            guard let item = await Self.materializeClip(
                from: extracted,
                decision: decision,
                observedAt: observedAt,
                blobStore: store
            ) else {
                return
            }
            callback?(item)
        }
    }

    /// Runs strictly off `@MainActor` so PNG encoding, SHA-256 hashing, and blob I/O never stall 120Hz UI rendering.
    private nonisolated static func materializeClip(
        from payload: ExtractedClipPayload,
        decision: PrivacyDecision,
        observedAt: Date,
        blobStore: ContentAddressedBlobStore?
    ) async -> ClipItem? {
        var resolvedPreview = payload.plainTextPreview
        var resolvedBinary = payload.binaryData
        var resolvedUTI = payload.payloadUTI

        // 1. Off-main-thread image PNG conversion + pixel dimension detection
        if payload.kind == .image, let raw = payload.binaryData {
            guard let normalized = PasteboardContentExtractor.normalizeImageOffMain(
                rawData: raw,
                needsPNGConversion: payload.needsPNGNormalization
            ) else {
                return nil
            }
            resolvedBinary = normalized.pngData
            resolvedPreview = normalized.dimensionsLabel
        }

        // 2. Prepare oversized text (> 100K chars) for blobStore offload WITHOUT truncating yet;
        // truncation happens ONLY after blobStore.store succeeds so full text is never lost on I/O failure.
        let isOversizedText = (payload.kind != .image && payload.kind != .file && resolvedPreview.count > Self.oversizeTextThresholdCharacters)
        if isOversizedText && resolvedBinary == nil {
            resolvedBinary = Data(resolvedPreview.utf8)
            resolvedUTI = NSPasteboard.PasteboardType.string.rawValue
        }

        var blobRef: String?
        let contentHash: String
        let byteSize: Int

        // Never write sensitive secrets to disk blobs
        if case .allowSensitive = decision {
            let data = Data(resolvedPreview.precomposedStringWithCanonicalMapping.utf8)
            contentHash = PasteboardContentExtractor.sha256Hex(of: data)
            byteSize = Data(resolvedPreview.utf8).count
        } else if let binary = resolvedBinary, let blobStore, let ref = try? await blobStore.store(binary) {
            blobRef = ref
            contentHash = ref
            byteSize = binary.count
            if isOversizedText {
                resolvedPreview = String(resolvedPreview.prefix(Self.maxInlinePreviewCharacters))
            }
        } else if let binary = resolvedBinary {
            contentHash = PasteboardContentExtractor.sha256Hex(of: binary)
            byteSize = binary.count
        } else {
            let seed = payload.fileURLStrings.isEmpty
                ? resolvedPreview.precomposedStringWithCanonicalMapping
                : payload.fileURLStrings.joined(separator: "\n")
            let data = Data(seed.utf8)
            contentHash = PasteboardContentExtractor.sha256Hex(of: data)
            byteSize = data.count
        }

        switch decision {
        case .allowSensitive(let interval, let reason):
            return ClipItem(
                contentHash: contentHash,
                kind: .plainText,
                title: "Sensitive (\(reason))",
                plainTextPreview: resolvedPreview,
                sourceBundleID: payload.sourceBundleID,
                sourceAppName: payload.sourceAppName,
                createdAt: observedAt,
                lastUsedAt: observedAt,
                sensitivity: .sensitiveSecret,
                expiresAt: interval > 0 ? observedAt.addingTimeInterval(interval) : nil,
                payloadUTI: resolvedUTI,
                payloadByteSize: byteSize
            )
        default:
            return ClipItem(
                contentHash: contentHash,
                kind: payload.kind,
                title: payload.title,
                plainTextPreview: resolvedPreview,
                sourceBundleID: payload.sourceBundleID,
                sourceAppName: payload.sourceAppName,
                createdAt: observedAt,
                lastUsedAt: observedAt,
                blobReference: blobRef,
                payloadUTI: resolvedUTI,
                payloadByteSize: byteSize,
                fileURLStrings: payload.fileURLStrings
            )
        }
    }
}
