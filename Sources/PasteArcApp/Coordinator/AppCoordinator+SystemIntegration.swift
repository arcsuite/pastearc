import AppKit
import CryptoKit
import Foundation
import ServiceManagement
import AppCore
import CoreModels
import PasteDispatch
import PrivacyShield
import StorageEngine
import PlatformServices

extension AppCoordinator {
    // MARK: - Dock, Launch at Login, Air Clips, Spotlight/Shortcuts & Native macOS Services

    public func applyDockIconPolicy() {
        let policy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        guard NSApplication.shared.activationPolicy() != policy else { return }
        if let transition = onDockTransition {
            transition {
                NSApplication.shared.setActivationPolicy(policy)
            }
        } else {
            NSApplication.shared.setActivationPolicy(policy)
        }
    }

    public func refreshLaunchAtLoginStatus() {
        let current = (SMAppService.mainApp.status == .enabled)
        if launchAtLogin != current {
            launchAtLogin = current
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            showTransientFeedback(launchAtLogin ? "Launch at Login Enabled" : "Launch at Login Disabled")
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            showTransientFeedback("Could not update Launch at Login")
        }
    }

    public func resolveAirClipPayloads(for item: ClipItem) -> (fullText: String?, imageData: Data?) {
        var imageData: Data? = nil
        if item.kind == .image, let blobRef = item.blobReference, let blobStore,
           let url = blobStore.safeBlobURL(for: blobRef) {
            imageData = try? Data(contentsOf: url, options: .mappedIfSafe)
        } else if item.kind == .image, let firstURLStr = item.fileURLStrings.first,
                  let url = URL(string: firstURLStr) {
            imageData = try? Data(contentsOf: url, options: .mappedIfSafe)
        }
        var fullText: String? = item.plainTextPreview
        if item.kind != .image && item.kind != .file,
           let blobRef = item.blobReference, let blobStore,
           let url = blobStore.safeBlobURL(for: blobRef),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           data.count <= 65_536,
           let str = String(data: data, encoding: .utf8),
           !str.isEmpty {
            fullText = str
        }
        return (fullText, imageData)
    }

    public func pinToAir(_ item: ClipItem, at screenPoint: NSPoint? = nil) {
        guard airClipConfig.isEnabled else {
            showTransientFeedback("Pin to Air is disabled in Settings")
            return
        }
        guard item.sensitivity != .sensitiveSecret else {
            showTransientFeedback("Secret clips cannot be pinned to Air")
            return
        }
        let payloads = resolveAirClipPayloads(for: item)
        onPinToAirRequested?(item, payloads.fullText, payloads.imageData, screenPoint)
    }

    /// Saves an externally dragged item (from any macOS app) into PasteArc clipboard history
    /// while respecting Privacy Shield, deduplication, and RAM-only secrets, then floats it as an Air Clip.
    public func saveExternalDraggedClipAndPinToAir(_ item: ClipItem, at screenPoint: NSPoint) {
        guard airClipConfig.isEnabled else {
            showTransientFeedback("Pin to Air is disabled in Settings")
            return
        }
        let decision = privacyShield.evaluate(
            pasteboardTypes: [],
            sourceBundleID: item.sourceBundleID,
            plainText: (item.kind == .image || item.kind == .file) ? nil : item.plainTextPreview
        )
        if case .ignore = decision {
            pinToAir(item, at: screenPoint)
            showTransientFeedback("Pinned to Air (Not saved — Privacy Shield)")
            return
        }

        var resolvedImageData: Data? = nil
        let initialBlobRef: String? = item.blobReference
        var resolvedByteSize: Int = item.payloadByteSize
        var resolvedHash: String = item.contentHash

        if item.kind == .image {
            if let existingRef = item.blobReference, let blobStore,
               let url = blobStore.safeBlobURL(for: existingRef) {
                resolvedImageData = try? Data(contentsOf: url, options: .mappedIfSafe)
            } else if let firstURLStr = item.fileURLStrings.first,
                      let url = URL(string: firstURLStr),
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
                resolvedImageData = data
                resolvedByteSize = data.count
                resolvedHash = Self.sha256Hex(of: data)
            }
        } else {
            let rawBasis = item.fileURLStrings.isEmpty
                ? item.plainTextPreview
                : item.fileURLStrings.joined(separator: "\n")
            if resolvedHash.isEmpty || resolvedHash.hasPrefix("external-drag-") {
                resolvedHash = Self.sha256Hex(of: Data(rawBasis.utf8))
            }
            if resolvedByteSize <= 0 {
                resolvedByteSize = rawBasis.utf8.count
            }
        }

        var resolvedSensitivity = item.sensitivity
        var resolvedExpiresAt = item.expiresAt
        if case .allowSensitive(let expiry, _) = decision {
            resolvedSensitivity = .sensitiveSecret
            resolvedExpiresAt = expiry > 0 ? Date().addingTimeInterval(expiry) : nil
        }

        let makeSavedItem: (String?) -> ClipItem = { blobRef in
            ClipItem(
                id: item.id,
                contentHash: resolvedHash,
                kind: item.kind,
                title: item.title,
                plainTextPreview: item.plainTextPreview,
                characterCount: item.characterCount,
                sourceBundleID: item.sourceBundleID,
                sourceAppName: item.sourceAppName,
                createdAt: item.createdAt,
                lastUsedAt: item.lastUsedAt,
                isPinned: item.isPinned,
                pinboardID: item.pinboardID,
                sensitivity: resolvedSensitivity,
                expiresAt: resolvedExpiresAt,
                deletedAt: item.deletedAt,
                blobReference: blobRef,
                payloadUTI: item.payloadUTI,
                payloadByteSize: resolvedByteSize,
                fileURLStrings: item.fileURLStrings,
                ocrText: item.ocrText
            )
        }

        let immediateItem = makeSavedItem(initialBlobRef)
        let imageDataToPersist = (initialBlobRef == nil) ? resolvedImageData : nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            var finalBlobRef = initialBlobRef
            if finalBlobRef == nil, let data = imageDataToPersist, let blobStore = self.blobStore {
                do {
                    finalBlobRef = try await blobStore.store(data)
                } catch {
                    await LocalDiagnosticLogger.shared.log("Storage", "Failed to store external dragged image blob: \(error.localizedDescription)")
                }
            }
            let persistedItem = makeSavedItem(finalBlobRef)
            await self.handleCaptured(persistedItem)
        }
        if resolvedSensitivity == .sensitiveSecret {
            showTransientFeedback("Saved to RAM-Only Secret Vault (secrets cannot be pinned to Air)")
        } else {
            onPinToAirRequested?(immediateItem, immediateItem.plainTextPreview, resolvedImageData, screenPoint)
            showTransientFeedback("Saved & Pinned to Air")
        }
    }

    private static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func pinLatestClipToAir() {
        guard let latest = recentUnfilteredItems.first ?? items.first else {
            showTransientFeedback("No clips available to pin to air")
            return
        }
        pinToAir(latest, at: nil)
    }

    public func toggleAllAirClipsGhostMode() {
        onToggleAllAirGhostRequested?()
    }

    public func closeAllAirClips() {
        onCloseAllAirClipsRequested?()
    }

    /// Reveals and selects a specific non-sensitive clip when launched from Apple Spotlight or a `pastearc://clip/<id>` URL.
    public func revealClipFromSystem(id: UUID, sourceLabel: String = "Spotlight") {
        updateFilter(reload: .none) { state in
            state = CollectionFilterState()
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.reloadItems(resetToStart: false, animateScroll: false)
            if self.visualDisplayedItems.contains(where: { $0.id == id }) {
                self.selectClip(id: id, revealInStage: true)
                self.showTransientFeedback("Opened from \(sourceLabel)")
            } else {
                self.showTransientFeedback("Clip is no longer in active history")
            }
        }
    }

    /// Saves text received from Apple Shortcuts (`SaveClipToPasteArcIntent`) or macOS Services (`Pin Selection to Air`)
    /// strictly through PrivacyShield and optionally floats it as an Air Clip.
    public func saveTextFromSystem(_ rawText: String, pinToAir shouldPinToAir: Bool, sourceName: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let kind: ClipContentKind = {
            if analyzer.detectColor(in: trimmed) != nil { return .color }
            if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" { return .url }
            return .plainText
        }()
        let item = ClipItem(
            contentHash: Self.sha256Hex(of: Data(trimmed.utf8)),
            kind: kind,
            plainTextPreview: trimmed,
            sourceAppName: sourceName,
            payloadByteSize: trimmed.utf8.count
        )
        if shouldPinToAir {
            saveExternalDraggedClipAndPinToAir(item, at: NSEvent.mouseLocation)
        } else {
            let decision = privacyShield.evaluate(pasteboardTypes: [], sourceBundleID: nil, plainText: trimmed)
            if case .ignore = decision { return }
            var resolved = item
            if case .allowSensitive(let expiry, _) = decision {
                resolved.sensitivity = .sensitiveSecret
                resolved.expiresAt = expiry > 0 ? Date().addingTimeInterval(expiry) : nil
            }
            Task { @MainActor [weak self] in
                await self?.handleCaptured(resolved)
                self?.showTransientFeedback("Saved from \(sourceName)")
            }
        }
    }

    /// Reuses the live `blobStore` to resolve full non-sensitive UTF-8 text for Apple Shortcuts and macOS Services.
    public func resolveNonSensitiveTextForSystem(_ item: ClipItem, maxBytes: Int = 102_400) -> String {
        guard item.sensitivity != .sensitiveSecret else { return "" }
        if item.kind != .image && item.kind != .file,
           let ref = item.blobReference, let blobStore,
           let url = blobStore.safeBlobURL(for: ref),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           data.count <= maxBytes,
           let full = String(data: data, encoding: .utf8),
           !full.isEmpty {
            return full
        }
        return item.plainTextPreview
    }

    /// Reuses the live `store` to fetch pinned non-sensitive clips for Apple Shortcuts without opening a second SQLite connection.
    public func fetchPinnedNonSensitiveForSystem(limit: Int = 20) async -> [ClipItem] {
        let fetched = (try? await store.fetch(matching: ClipQuery(pinnedOnly: true, limit: limit))) ?? []
        return fetched.filter { $0.sensitivity != .sensitiveSecret }
    }

    public func previewWithQuickLook(_ item: ClipItem) {
        NativeQuickLookController.shared.togglePreview(
            for: item,
            blobStore: blobStore,
            hideInScreenSharing: effectiveHideInScreenSharing
        )
    }

    public func shareClip(_ item: ClipItem) {
        NativeShareHelper.share(item, blobStore: blobStore)
    }

    public func addDetectedDateToCalendar(date: Date, title: String, notes: String?) {
        Task { @MainActor [weak self] in
            let message = await NativeCalendarHelper.addEvent(title: title, startDate: date, notes: notes)
            self?.showTransientFeedback(message)
        }
    }

    public func toggleSpeakClip(_ item: ClipItem) {
        guard item.sensitivity != .sensitiveSecret else { return }
        let started = speechController.toggleSpeak(for: item)
        showTransientFeedback(started ? "Reading Clip Aloud…" : "Stopped Reading")
    }

    public func refreshAccessibilityStatus() {
        let wasGranted = isAccessibilityGranted
        let nowGranted = AccessibilityPermissionHelper.isAccessibilityGranted
        isAccessibilityGranted = nowGranted
        if nowGranted && !hadAccessibilityPermissionBefore {
            hadAccessibilityPermissionBefore = true
        }
        if wasGranted != nowGranted {
            if wasGranted && !nowGranted {
                dismissAccessibilityBanner = false
            }
            onInlineHookConfigChanged?()
            onFinderCutConfigChanged?()
            onLayoutContextChanged?()
            Task { await LocalDiagnosticLogger.shared.log("Accessibility", "Permission changed: \(nowGranted ? "granted" : "revoked")") }
        }
        if !wasGranted && nowGranted {
            onLayoutContextChanged?()
            showTransientFeedback("Accessibility Active — Auto-Paste, Revolver & Finder Cut Ready")
        }
    }

    public func requestAccessibilityForAutoPaste() {
        AccessibilityPermissionHelper.requestAccessibilityPrompt()
        AccessibilityPermissionHelper.openAccessibilitySettings()
        Task { @MainActor [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(1))
                self?.refreshAccessibilityStatus()
                if self?.isAccessibilityGranted == true { break }
            }
        }
    }
}
