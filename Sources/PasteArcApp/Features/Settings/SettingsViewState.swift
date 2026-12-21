import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreModels
import PasteDispatch
import PrivacyShield
import PlatformServices

/// Centralized transient state and native file-panel actions for the Settings window.
@MainActor
@Observable
final class SettingsViewState {
    var selectedRadialCategory: RadialWheelCategory = .image
    var backupPassphrase: String = ""
    var confirmBackupPassphrase: String = ""
    var hasSavedKeychainPassphrase: Bool = BackupKeychainStore.hasSavedPassphrase()
    var statusMessage: String?
    var accessibilityGranted: Bool = AccessibilityPermissionHelper.isAccessibilityGranted
    var actualDiskBytes: Int64?
    var isRunningMaintenance: Bool = false
    var confirmingEmptyTrash: Bool = false
    var confirmingClearUnpinned: Bool = false
    var showPrivacyPolicySheet: Bool = false

    private var statusDismissTask: Task<Void, Never>?

    func refreshSystemState() {
        accessibilityGranted = AccessibilityPermissionHelper.isAccessibilityGranted
        hasSavedKeychainPassphrase = BackupKeychainStore.hasSavedPassphrase()
    }

    func showStatus(_ message: String) {
        statusDismissTask?.cancel()
        statusMessage = message
        statusDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self?.statusMessage = nil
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
        if panel.runModal() == .OK,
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
        if panel.runModal() == .OK, let url = panel.url {
            coordinator.watchScreenshotsFolder(url)
            showStatus("Watching screenshots in \(url.lastPathComponent).")
        }
    }

    func exportBackup(coordinator: AppCoordinator) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "PasteArc-Backup.pastearcbak"
        if panel.runModal() == .OK, let url = panel.url {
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
        if panel.runModal() == .OK, let url = panel.url {
            let passphrase = backupPassphrase
            Task { @MainActor in
                do {
                    let count = try await coordinator.importEncryptedBackup(from: url, passphrase: passphrase)
                    showStatus("Restored \(count) items from encrypted backup.")
                } catch {
                    showStatus(error.localizedDescription)
                }
            }
        }
    }
}
