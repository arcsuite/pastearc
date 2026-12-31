import SwiftUI
import DesignSystem
import PrivacyShield
import PlatformServices

/// Encrypted Backup settings: offline AES-256-GCM archive export/import and local macOS Keychain storage.
struct SettingsBackupSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var scale: CGFloat { coordinator.userFontScale }

    var body: some View {
        let passValid = state.backupPassphrase.count >= 6
        let passMatches = !state.backupPassphrase.isEmpty && state.backupPassphrase == state.confirmBackupPassphrase

        VStack(alignment: .leading, spacing: 20) {
            SettingsGroupCard(
                title: "Offline AES-256-GCM Archive",
                footer: "Backups are encrypted locally on your Mac using AES-256-GCM. Never uploaded to any cloud.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        SecureField("Encryption Passphrase (min 6 characters)", text: $state.backupPassphrase)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5 * scale))
                            .padding(.horizontal, 11)
                            .frame(maxWidth: 360, minHeight: 32, maxHeight: 32)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.75)
                            )
                            .accessibilityLabel("Backup encryption passphrase")
                            .accessibilityHint("Enter at least 6 characters to encrypt or decrypt a local backup.")

                        SecureField("Confirm Passphrase (required for Export)", text: $state.confirmBackupPassphrase)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5 * scale))
                            .padding(.horizontal, 11)
                            .frame(maxWidth: 360, minHeight: 32, maxHeight: 32)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        (!state.confirmBackupPassphrase.isEmpty && !passMatches)
                                            ? Color(nsColor: .systemRed).opacity(0.6)
                                            : ColorTokens.hairlineBorder,
                                        lineWidth: 0.75
                                    )
                            )
                            .accessibilityLabel("Confirm backup encryption passphrase")

                        ZStack(alignment: .leading) {
                            if !state.confirmBackupPassphrase.isEmpty && !passMatches {
                                Label("Passphrases do not match.", systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11 * scale, weight: .medium))
                                    .foregroundStyle(Color(nsColor: .systemRed))
                                    .transition(.opacity)
                            }
                        }
                        .frame(height: 16, alignment: .leading)
                    }

                    HStack(spacing: 8) {
                        Button {
                            state.exportBackup(coordinator: coordinator)
                        } label: {
                            Label("Export Encrypted Backup…", systemImage: "square.and.arrow.up")
                        }
                        .nativeProminentCapsuleButton()
                        .controlSize(.small)
                        .disabled(!passValid || !passMatches)
                        .accessibilityLabel("Export Encrypted Backup")
                        .accessibilityHint("Saves an offline AES-256-GCM encrypted archive of your clips and Pinboards.")

                        Button {
                            state.importBackup(coordinator: coordinator)
                        } label: {
                            Label("Import Backup…", systemImage: "square.and.arrow.down")
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .disabled(state.backupPassphrase.isEmpty)
                        .accessibilityLabel("Import Encrypted Backup")
                        .accessibilityHint("Merges clips and Pinboards from an encrypted PasteArc archive.")
                    }

                    HStack(spacing: 6) {
                        Image(systemName: coordinator.lastBackupDate != nil ? "checkmark.shield.fill" : "clock")
                            .font(.system(size: 11))
                            .foregroundStyle(coordinator.lastBackupDate != nil ? Color(nsColor: .systemGreen) : ColorTokens.secondaryText)
                        if let lastDate = coordinator.lastBackupDate {
                            Text("Last backup: \(lastDate.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: 11 * scale))
                                .foregroundStyle(ColorTokens.secondaryText)
                        } else {
                            Text("No encrypted backup exported yet.")
                                .font(.system(size: 11 * scale))
                                .foregroundStyle(ColorTokens.secondaryText)
                        }
                    }
                }
                .padding(14)
            }

            SettingsGroupCard(
                title: "macOS Keychain (This Device Only)",
                footer: "Save your backup passphrase locally in macOS Keychain and auto-fill it with \(BiometricAuthManager.biometryLabel). Never synced to iCloud.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsControlRow(
                    state.hasSavedKeychainPassphrase ? "Passphrase Saved in Keychain" : "Store Passphrase Locally",
                    subtitle: state.hasSavedKeychainPassphrase
                        ? "Protected by \(BiometricAuthManager.biometryLabel) on this Mac."
                        : "Enter at least 6 characters above to save.",
                    fontScale: scale
                ) {
                    HStack(spacing: 8) {
                        Button("Save") {
                            if BackupKeychainStore.savePassphrase(state.backupPassphrase) {
                                state.hasSavedKeychainPassphrase = true
                                state.showStatus("Saved passphrase in macOS Keychain.")
                            } else {
                                state.showStatus("Could not save passphrase to macOS Keychain.")
                            }
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .disabled(!passValid)
                        .accessibilityLabel("Save passphrase in macOS Keychain")

                        if state.hasSavedKeychainPassphrase {
                            Button("Fill (\(BiometricAuthManager.biometryLabel))") {
                                Task {
                                    let authResult = await BiometricAuthManager.authenticateResult(
                                        reason: "Fill encrypted backup passphrase from macOS Keychain"
                                    )
                                    if authResult.isAuthenticated, let saved = BackupKeychainStore.loadPassphrase() {
                                        state.backupPassphrase = saved
                                        state.confirmBackupPassphrase = saved
                                        state.showStatus("Filled passphrase from macOS Keychain.")
                                    } else if !authResult.isAuthenticated {
                                        state.showStatus(authResult.userFacingFailureReason ?? "Authentication failed.")
                                    } else {
                                        state.hasSavedKeychainPassphrase = false
                                        state.showStatus("No saved passphrase found in Keychain.")
                                    }
                                }
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                            .accessibilityLabel("Fill backup passphrase using \(BiometricAuthManager.biometryLabel)")

                            Button("Remove", role: .destructive) {
                                BackupKeychainStore.deletePassphrase()
                                state.hasSavedKeychainPassphrase = false
                                state.showStatus("Removed passphrase from macOS Keychain.")
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .accessibilityLabel("Remove saved passphrase from macOS Keychain")
                        }
                    }
                }
            }
        }
        .onDisappear {
            state.backupPassphrase = ""
            state.confirmBackupPassphrase = ""
        }
    }
}
