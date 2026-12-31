import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreModels
import PasteDispatch
import PrivacyShield
import PlatformServices
import StorageEngine

/// Centralized transient state and native file-panel actions for the Settings window.
@MainActor
@Observable
final class SettingsViewState {
    var selectedRadialCategory: RadialWheelCategory = .image
    var backupPassphrase: String = ""
    var confirmBackupPassphrase: String = ""
    var hasSavedKeychainPassphrase: Bool = BackupKeychainStore.hasSavedPassphrase()
    var statusMessage: String?
    var statusUndoAction: (@MainActor () -> Void)?
    var accessibilityGranted: Bool = AccessibilityPermissionHelper.isAccessibilityGranted
    var actualDiskBytes: Int64?
    var isRunningMaintenance: Bool = false
    var isMigratingStorage: Bool = false
    var isErasingAllData: Bool = false
    var confirmingEmptyTrash: Bool = false
    var confirmingClearUnpinned: Bool = false
    var confirmingResetPreferences: Bool = false
    var confirmingEraseAllData: Bool = false
    var confirmingResetShortcuts: Bool = false
    var confirmingResetShakeWheel: Bool = false
    var confirmingResetIgnoredApps: Bool = false
    var showPrivacyPolicySheet: Bool = false

    private var statusDismissTask: Task<Void, Never>?

    func clearInlineConfirmations() {
        confirmingEmptyTrash = false
        confirmingClearUnpinned = false
        confirmingResetPreferences = false
        confirmingEraseAllData = false
        confirmingResetShortcuts = false
        confirmingResetShakeWheel = false
        confirmingResetIgnoredApps = false
    }

    func refreshSystemState() {
        accessibilityGranted = AccessibilityPermissionHelper.isAccessibilityGranted
        hasSavedKeychainPassphrase = BackupKeychainStore.hasSavedPassphrase()
    }

    func showStatus(_ message: String, undoAction: (@MainActor () -> Void)? = nil) {
        statusDismissTask?.cancel()
        statusMessage = message
        statusUndoAction = undoAction
        let duration: Double = undoAction != nil ? 5.2 : 3.6
        statusDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self?.statusMessage = nil
                self?.statusUndoAction = nil
            }
        }
    }

    func chooseAppToExclude(coordinator: AppCoordinator) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Exclude App"
        if ModalPresentationHelper.runOpenPanel(panel) == .OK,
           let url = panel.url,
           let bundleID = Bundle(url: url)?.bundleIdentifier {
            coordinator.addExcludedApp(bundleID: bundleID)
            showStatus("Excluded \(url.deletingPathExtension().lastPathComponent).")
        }
    }

    func chooseScreenshotsFolder(coordinator: AppCoordinator) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch Screenshots Folder"
        if ModalPresentationHelper.runOpenPanel(panel) == .OK, let url = panel.url {
            coordinator.watchScreenshotsFolder(url)
            showStatus("Watching screenshots in \(url.lastPathComponent).")
        }
    }

    func exportBackup(coordinator: AppCoordinator) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "PasteArc-Backup.pastearcbak"
        if ModalPresentationHelper.runSavePanel(panel) == .OK, let url = panel.url {
            let passphrase = backupPassphrase
            Task { @MainActor in
                do {
                    try await coordinator.exportEncryptedBackup(to: url, passphrase: passphrase)
                    showStatus("Encrypted backup saved to \(url.lastPathComponent).")
                } catch {
                    showStatus(error.localizedDescription)
                }
            }
        }
    }

    func importBackup(coordinator: AppCoordinator) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if ModalPresentationHelper.runOpenPanel(panel) == .OK, let url = panel.url {
            let confirm = NSAlert()
            confirm.alertStyle = .informational
            confirm.messageText = "Import Encrypted Backup?"
            confirm.informativeText = "Restore clips and Pinboards from \"\(url.lastPathComponent)\"? Existing clips are preserved and merged safely without overwriting."
            confirm.addButton(withTitle: "Import Backup")
            let cancelBtn = confirm.addButton(withTitle: "Cancel")
            cancelBtn.keyEquivalent = "\u{1b}"
            guard ModalPresentationHelper.runAlert(confirm) == .alertFirstButtonReturn else { return }

            let passphrase = backupPassphrase
            Task { @MainActor in
                do {
                    let count = try await coordinator.importEncryptedBackup(from: url, passphrase: passphrase)
                    actualDiskBytes = nil
                    showStatus("Restored \(count) items from encrypted backup.")
                } catch {
                    showStatus(error.localizedDescription)
                }
            }
        }
    }

    func chooseStorageLocation(coordinator: AppCoordinator) {
        guard !isMigratingStorage && !isErasingAllData else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = coordinator.storageDirectoryURL.deletingLastPathComponent()
        panel.prompt = "Select Folder"
        panel.message = "Choose a local folder for PasteArc's database and media blobs. Unrelated files in that folder will not be touched."

        guard ModalPresentationHelper.runOpenPanel(panel) == .OK, let selectedURL = panel.url else { return }

        if StorageLocationEngine.isCloudSyncedPath(selectedURL) {
            let cloudAlert = NSAlert()
            cloudAlert.alertStyle = .warning
            cloudAlert.messageText = "Cloud-Synced Folder Detected"
            cloudAlert.informativeText = "Storing a live SQLite database inside iCloud Drive, Dropbox, Google Drive, or OneDrive can cause corruption if synced concurrently across Macs. A local folder or external SSD is strongly recommended."
            cloudAlert.addButton(withTitle: "Choose Another Folder")
            cloudAlert.addButton(withTitle: "Use Anyway")
            if ModalPresentationHelper.runAlert(cloudAlert) == .alertFirstButtonReturn {
                return
            }
        }

        let targetRoot: URL
        do {
            targetRoot = try StorageLocationEngine.validateDestination(
                from: coordinator.storageDirectoryURL,
                selectedFolder: selectedURL
            )
        } catch {
            showStatus(error.localizedDescription)
            return
        }

        let targetHasExistingDB = FileManager.default.fileExists(
            atPath: StoragePaths(rootDirectory: targetRoot).databaseURL.path
        )
        let displayTarget = StorageLocationResolver.abbreviatedDisplayPath(for: targetRoot)

        let confirm = NSAlert()
        confirm.alertStyle = .informational
        confirm.messageText = targetHasExistingDB
            ? "Attach Existing PasteArc Folder?"
            : "Move PasteArc Data Folder?"
        confirm.informativeText = targetHasExistingDB
            ? "PasteArc found an existing database at:\n\(displayTarget)\n\nPasteArc will switch to that folder without overwriting it, then restart automatically."
            : "PasteArc will safely copy and verify your database, media blobs, and Paste Sequences to:\n\(displayTarget)\n\nYour original files are only removed after verification succeeds, and PasteArc will restart automatically."
        confirm.addButton(withTitle: targetHasExistingDB ? "Switch & Restart" : "Move & Restart")
        confirm.addButton(withTitle: "Cancel")
        guard ModalPresentationHelper.runAlert(confirm) == .alertFirstButtonReturn else { return }

        isMigratingStorage = true
        showStatus("Verifying and moving local storage…")
        Task { @MainActor in
            do {
                _ = try await coordinator.migrateStorageLocation(to: selectedURL)
                coordinator.relaunchApplication()
            } catch {
                isMigratingStorage = false
                showStatus(error.localizedDescription)
            }
        }
    }

    func resetStorageLocationToDefault(coordinator: AppCoordinator) {
        guard !isMigratingStorage && !isErasingAllData else { return }
        let defaultDisplay = StorageLocationResolver.abbreviatedDisplayPath(for: StoragePaths.defaultRootDirectory())
        let confirm = NSAlert()
        confirm.alertStyle = .informational
        confirm.messageText = "Reset Storage to Default Location?"
        confirm.informativeText = "PasteArc will safely copy and verify your data back to:\n\(defaultDisplay)\n\nPasteArc will restart automatically once verified."
        confirm.addButton(withTitle: "Move to Default & Restart")
        confirm.addButton(withTitle: "Cancel")
        guard ModalPresentationHelper.runAlert(confirm) == .alertFirstButtonReturn else { return }

        isMigratingStorage = true
        showStatus("Moving storage back to default folder…")
        Task { @MainActor in
            do {
                _ = try await coordinator.resetStorageLocationToDefault()
                coordinator.relaunchApplication()
            } catch {
                isMigratingStorage = false
                showStatus(error.localizedDescription)
            }
        }
    }

    func executeResetPreferencesOnly(coordinator: AppCoordinator) {
        guard !isMigratingStorage && !isErasingAllData else { return }
        clearInlineConfirmations()
        coordinator.resetPreferencesOnly()
        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()
        showStatus("Preferences reset to factory defaults. Clipboard history preserved.")
    }

    func executeResetShortcuts(
        coordinator: AppCoordinator,
        onShortcutsUpdated: () -> [ShortcutAction]
    ) {
        clearInlineConfirmations()
        coordinator.resetShortcutsToDefaults()
        _ = onShortcutsUpdated()
        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()
        showStatus("Global shortcuts reset to defaults.")
    }

    func executeResetShakeWheel(
        category: RadialWheelCategory,
        coordinator: AppCoordinator
    ) {
        clearInlineConfirmations()
        let categoryLabel = category.displayName
        coordinator.radialWheelConfig.resetCategory(category)
        HapticDetentEngine.deleteSnap()
        RevolverSoundEngine.shared.playUndoShimmer()
        showStatus("Reset \(categoryLabel) wheel to defaults.")
    }

    func executeResetIgnoredApps(coordinator: AppCoordinator) {
        clearInlineConfirmations()
        coordinator.resetExcludedAppsToDefault()
        HapticDetentEngine.stampConfirm()
        RevolverSoundEngine.shared.playUndoShimmer()
        showStatus("Restored default ignored password managers.")
    }

    func executeEraseAllData(coordinator: AppCoordinator, quitAfterReset: Bool) {
        guard !isMigratingStorage && !isErasingAllData else { return }
        clearInlineConfirmations()
        isErasingAllData = true
        showStatus("Erasing all local PasteArc data…")
        Task { @MainActor in
            do {
                try await coordinator.eraseAllLocalDataAndReset(quitAfterReset: quitAfterReset)
            } catch {
                isErasingAllData = false
                showStatus("Reset failed: \(error.localizedDescription)")
            }
        }
    }
}
