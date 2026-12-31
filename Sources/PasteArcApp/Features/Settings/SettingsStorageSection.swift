import AppKit
import SwiftUI
import AppCore
import CoreModels
import DesignSystem
import PasteDispatch
import StorageEngine

/// Storage & Resources settings: live on-disk metrics & quota bar, configurable retention & storage caps,
/// Finder folder reveal, maintenance/compaction, and safe two-step Trash & unpinned history cleanup.
struct SettingsStorageSection: View {
    @Bindable var coordinator: AppCoordinator
    @Bindable var state: SettingsViewState
    let isSolid: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scale: CGFloat { coordinator.userFontScale }

    private static let diskBudgetOptions: [(label: String, bytes: Int64)] = [
        ("250 MB", 250 * 1_048_576),
        ("500 MB", 500 * 1_048_576),
        ("1 GB (Default)", 1_073_741_824),
        ("2 GB", 2 * 1_073_741_824),
        ("5 GB", 5 * 1_073_741_824)
    ]

    private static let maxUnpinnedOptions: [(label: String, count: Int)] = [
        ("1,000 Clips", 1_000),
        ("5,000 Clips", 5_000),
        ("10,000 Clips (Default)", 10_000),
        ("25,000 Clips", 25_000)
    ]

    private var resolvedDiskBytes: Int64 {
        state.actualDiskBytes ?? coordinator.storageSummary.totalPayloadBytes
    }

    private var quotaRatio: Double {
        let limit = max(1, Double(coordinator.storageQuota.maxBytes))
        return min(max(Double(resolvedDiskBytes) / limit, 0.0), 1.0)
    }

    private var quotaBarTint: Color {
        if quotaRatio >= 0.90 { return Color(nsColor: .systemRed) }
        if quotaRatio >= 0.75 { return ColorTokens.sensitiveWarning }
        return ColorTokens.accent
    }

    private var clearableHistoryCount: Int {
        coordinator.totalClearableHistoryCount
    }

    var body: some View {
        let summary = coordinator.storageSummary
        let onDiskStr = ByteCountFormatter.string(fromByteCount: resolvedDiskBytes, countStyle: .file)
        let budgetStr = ByteCountFormatter.string(fromByteCount: coordinator.storageQuota.maxBytes, countStyle: .file)
        let trashCount = max(summary.trashClips, coordinator.trashItems.count)

        VStack(alignment: .leading, spacing: 20) {
            SettingsGroupCard(
                title: "Local Storage Usage (100% Offline)",
                isSolid: isSolid,
                fontScale: scale
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    // Single-pass HStack eliminates LazyVGrid two-pass height jump & narrow-window horizontal overflow
                    HStack(spacing: 10) {
                        storageTile(value: "\(summary.totalClips)", label: "Active Clips", symbol: "doc.on.clipboard")
                        storageTile(value: "\(summary.pinnedClips)", label: "Pinned", symbol: "pin.fill")
                        storageTile(value: "\(summary.imageClips)", label: "Images", symbol: "photo")
                        storageTile(value: onDiskStr, label: "On Disk", symbol: "internaldrive")
                    }

                    // Compact live quota progress bar (zero GeometryReader -> zero initial-frame layout shift)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("Disk Budget Used")
                                .font(.system(size: 11 * scale, weight: .medium))
                                .foregroundStyle(ColorTokens.secondaryText)
                            Spacer(minLength: 8)
                            Text("\(onDiskStr) of \(budgetStr)")
                                .font(.system(size: 11 * scale, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(ColorTokens.primaryText)
                        }

                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
                            if quotaRatio > 0 {
                                Rectangle()
                                    .fill(quotaBarTint)
                                    .scaleEffect(x: max(0.015, quotaRatio), y: 1, anchor: .leading)
                                    .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: quotaRatio)
                            }
                        }
                        .frame(height: 6)
                        .clipShape(Capsule())
                    }
                    .padding(.top, 2)
                }
                .padding(14)
            }

            SettingsGroupCard(
                title: "Retention & Disk Limits",
                footer: "Pinned clips and Pinboards are always exempt from expiration and quotas. Duplicate images and large clips are stored only once to save disk space.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsControlRow(
                    "History Retention",
                    subtitle: "Automatically remove older unpinned clips.",
                    fontScale: scale
                ) {
                    Picker("History Retention", selection: $coordinator.retentionPolicy) {
                        ForEach(RetentionPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 196)
                }

                SettingsRowDivider()

                SettingsControlRow(
                    "Max Disk Space",
                    subtitle: "Oldest unpinned items are trimmed when this budget is exceeded.",
                    fontScale: scale
                ) {
                    Picker("Max Disk Space", selection: Binding(
                        get: { coordinator.storageQuota.maxBytes },
                        set: { newBytes in
                            coordinator.storageQuota = StorageQuota(
                                maxBytes: newBytes,
                                maxUnpinnedItems: coordinator.storageQuota.maxUnpinnedItems
                            )
                            Task { await refreshLiveDiskStats() }
                        }
                    )) {
                        ForEach(Self.diskBudgetOptions, id: \.bytes) { option in
                            Text(option.label).tag(option.bytes)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 196)
                }

                SettingsRowDivider()

                SettingsControlRow(
                    "Max Unpinned Clips",
                    subtitle: "Cap total unpinned history items kept in SQLite.",
                    fontScale: scale
                ) {
                    Picker("Max Unpinned Clips", selection: Binding(
                        get: { coordinator.storageQuota.maxUnpinnedItems },
                        set: { newMax in
                            coordinator.storageQuota = StorageQuota(
                                maxBytes: coordinator.storageQuota.maxBytes,
                                maxUnpinnedItems: newMax
                            )
                            Task { await refreshLiveDiskStats() }
                        }
                    )) {
                        ForEach(Self.maxUnpinnedOptions, id: \.count) { option in
                            Text(option.label).tag(option.count)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 196)
                }
            }

            SettingsGroupCard(
                title: "Storage Location & Data Ownership",
                footer: "100% local to this Mac user account — never bundled inside PasteArc.app, never cloud-synced. Secrets live in RAM only; disk files use 0600 permissions + macOS FileVault.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: coordinator.isUsingCustomStorageLocation ? "folder.fill.badge.gearshape" : "internaldrive.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ColorTokens.accent)

                        Text(coordinator.storageDisplayPath)
                            .font(.system(size: 11 * scale, weight: .medium, design: .monospaced))
                            .foregroundStyle(ColorTokens.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)

                        Spacer(minLength: 6)

                        Text(coordinator.isUsingCustomStorageLocation ? "Custom" : "Default")
                            .font(.system(size: 10 * scale, weight: .semibold))
                            .foregroundStyle(coordinator.isUsingCustomStorageLocation ? ColorTokens.accent : ColorTokens.secondaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(
                                    coordinator.isUsingCustomStorageLocation
                                        ? ColorTokens.accent.opacity(0.14)
                                        : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06)
                                )
                            )

                        Button {
                            let path = coordinator.storageDirectoryURL.path
                            PasteboardCoordinator.shared.writeData(Data(path.utf8), forType: .string)
                            state.showStatus("Storage folder path copied.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(ColorTokens.secondaryText)
                        .help("Copy storage folder path")
                        .accessibilityLabel("Copy storage folder path")

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([coordinator.storageDirectoryURL])
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(ColorTokens.secondaryText)
                        .help("Reveal in Finder")
                        .accessibilityLabel("Reveal storage folder in Finder")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.7)
                    )

                    if coordinator.isCustomStorageUnavailable, let missingPath = coordinator.configuredCustomStorageDisplayPath {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(ColorTokens.sensitiveWarning)
                                .padding(.top, 1)

                            Text("Configured custom folder (\(missingPath)) is currently unavailable — temporarily using the default location. Reconnect your drive and restart PasteArc to resume using it.")
                                .font(.system(size: 10.5 * scale))
                                .foregroundStyle(ColorTokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(ColorTokens.sensitiveWarning.opacity(colorScheme == .dark ? 0.14 : 0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)

                SettingsRowDivider()

                SettingsControlRow(
                    "Data Folder",
                    subtitle: "Move your SQLite database, media blobs, and Paste Sequences to any local folder or SSD.",
                    fontScale: scale
                ) {
                    HStack(spacing: 6) {
                        Button(state.isMigratingStorage ? "Moving…" : "Move Folder…") {
                            state.chooseStorageLocation(coordinator: coordinator)
                        }
                        .nativeGlassCapsuleButton()
                        .controlSize(.small)
                        .disabled(state.isMigratingStorage || state.isErasingAllData)

                        if coordinator.isUsingCustomStorageLocation {
                            Button("Reset to Default") {
                                state.resetStorageLocationToDefault(coordinator: coordinator)
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .disabled(state.isMigratingStorage || state.isErasingAllData)
                            .help("Move data back to Application Support/PasteArc")
                        }
                    }
                    .fixedSize()
                }
            }

            SettingsGroupCard(
                title: "Maintenance & Cleanup",
                footer: "Unpinned history moves safely to Trash first (undoable via ⌘Z). Pinned items and Pinboards stay untouched.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsControlRow(
                    "Database Maintenance",
                    subtitle: "Optimize the database and clean up unused leftover files on disk.",
                    fontScale: scale
                ) {
                    Button(state.isRunningMaintenance ? "Running…" : "Run Maintenance") {
                        guard !state.isRunningMaintenance else { return }
                        state.isRunningMaintenance = true
                        Task {
                            await coordinator.performMaintenance()
                            await coordinator.reloadItems()
                            await refreshLiveDiskStats()
                            state.isRunningMaintenance = false
                            state.showStatus("Database optimized and unused files cleaned up.")
                        }
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                    .disabled(state.isRunningMaintenance)
                }

                SettingsRowDivider()

                SettingsControlRow(
                    "Broken File Links",
                    subtitle: "Move file clips whose paths no longer exist on disk to Trash (undoable via ⌘Z).",
                    fontScale: scale
                ) {
                    Button("Prune Missing Files") {
                        Task {
                            let pruned = await coordinator.pruneMissingFileLinksAndWait()
                            await refreshLiveDiskStats()
                            if pruned > 0 {
                                state.showStatus(
                                    "Moved \(pruned) broken file \(pruned == 1 ? "link" : "links") to Trash.",
                                    undoAction: {
                                        coordinator.undoLastAction()
                                        Task { await refreshLiveDiskStats() }
                                        state.showStatus("Restored \(pruned) file \(pruned == 1 ? "link" : "links").")
                                    }
                                )
                            } else {
                                state.showStatus("All file clips are valid.")
                            }
                        }
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                    .disabled(state.isRunningMaintenance)
                }

                SettingsRowDivider()

                SettingsControlRow(
                    "Recently Deleted Trash",
                    subtitle: trashCount == 0
                        ? "Trash is currently empty."
                        : "\(trashCount) \(trashCount == 1 ? "item" : "items") waiting for permanent removal (cannot be undone).",
                    fontScale: scale
                ) {
                    HStack(spacing: 6) {
                        if state.confirmingEmptyTrash && trashCount > 0 {
                            Button("Cancel") {
                                state.confirmingEmptyTrash = false
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)

                            Button("Confirm Empty", role: .destructive) {
                                state.confirmingEmptyTrash = false
                                Task {
                                    await coordinator.emptyTrashAndWait()
                                    await refreshLiveDiskStats()
                                    state.showStatus("Emptied Trash permanently.")
                                }
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                        } else {
                            Button("Empty Trash", role: .destructive) {
                                state.clearInlineConfirmations()
                                state.confirmingEmptyTrash = true
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .disabled(trashCount == 0)
                        }
                    }
                    .fixedSize()
                }

                SettingsRowDivider()

                SettingsControlRow(
                    "Clear Unpinned History",
                    subtitle: "Moves unpinned clips to Trash (undoable via ⌘Z) and clears RAM secrets. Pinned & Pinboards stay safe.",
                    fontScale: scale
                ) {
                    HStack(spacing: 6) {
                        if state.confirmingClearUnpinned && clearableHistoryCount > 0 {
                            Button("Cancel") {
                                state.confirmingClearUnpinned = false
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)

                            Button(coordinator.clearableUnpinnedCount > 0 ? "Move to Trash" : "Clear Secrets", role: .destructive) {
                                let hadPersistent = coordinator.clearableUnpinnedCount > 0
                                state.confirmingClearUnpinned = false
                                Task {
                                    await coordinator.clearUnpinnedHistoryAndWait()
                                    await refreshLiveDiskStats()
                                    if hadPersistent && coordinator.canUndoAction {
                                        state.showStatus(
                                            "Moved unpinned history to Trash.",
                                            undoAction: {
                                                coordinator.undoLastAction()
                                                Task { await refreshLiveDiskStats() }
                                                state.showStatus("Restored unpinned history.")
                                            }
                                        )
                                    } else {
                                        state.showStatus("Cleared unpinned history.")
                                    }
                                }
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                        } else {
                            Button("Clear History…", role: .destructive) {
                                state.clearInlineConfirmations()
                                state.confirmingClearUnpinned = true
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .disabled(clearableHistoryCount == 0)
                        }
                    }
                    .fixedSize()
                }
            }

            SettingsGroupCard(
                title: "Reset & Clean Uninstall",
                footer: "Reset Preferences Only keeps all clips and Pinboards intact. Use Erase All Data before dragging PasteArc.app to Trash if you want zero history or settings left behind on this Mac.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsControlRow(
                    "Reset Preferences Only",
                    subtitle: "Restore all settings, shortcuts, and wheel defaults while keeping your clipboard history, Pinboards, and storage folder intact.",
                    fontScale: scale
                ) {
                    HStack(spacing: 6) {
                        if state.confirmingResetPreferences {
                            Button("Cancel") {
                                state.confirmingResetPreferences = false
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)

                            Button("Confirm Reset", role: .destructive) {
                                state.executeResetPreferencesOnly(coordinator: coordinator)
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                        } else {
                            Button("Reset Preferences…", role: .destructive) {
                                state.clearInlineConfirmations()
                                state.confirmingResetPreferences = true
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .disabled(state.isMigratingStorage || state.isErasingAllData)
                            .accessibilityLabel("Reset All Preferences to Defaults")
                            .accessibilityHint("Restores settings to factory defaults without deleting your clipboard history or Pinboards.")
                        }
                    }
                    .fixedSize()
                }

                SettingsRowDivider()

                VStack(alignment: .leading, spacing: 0) {
                    SettingsControlRow(
                        "Erase All Local Data & Reset",
                        subtitle: "Permanently deletes all history, pinned clips, Pinboards, blobs, and preferences on this Mac (cannot be undone).",
                        fontScale: scale
                    ) {
                        if state.confirmingEraseAllData {
                            Button("Cancel") {
                                state.confirmingEraseAllData = false
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .fixedSize()
                        } else {
                            Button(state.isErasingAllData ? "Erasing…" : "Erase All Data…", role: .destructive) {
                                state.clearInlineConfirmations()
                                state.confirmingEraseAllData = true
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .disabled(state.isMigratingStorage || state.isErasingAllData)
                            .accessibilityLabel("Erase All Local Data and Reset")
                            .accessibilityHint("Permanently deletes all clipboard history, Pinboards, media files, and preferences.")
                            .fixedSize()
                        }
                    }

                    if state.confirmingEraseAllData {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Color(nsColor: .systemRed))

                            Text("Permanent action — cannot be undone.")
                                .font(.system(size: 11 * scale, weight: .medium))
                                .foregroundStyle(ColorTokens.secondaryText)

                            Spacer(minLength: 8)

                            Button("Erase & Restart", role: .destructive) {
                                state.executeEraseAllData(coordinator: coordinator, quitAfterReset: false)
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)

                            Button("Erase & Quit", role: .destructive) {
                                state.executeEraseAllData(coordinator: coordinator, quitAfterReset: true)
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color(nsColor: .systemRed).opacity(colorScheme == .dark ? 0.14 : 0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color(nsColor: .systemRed).opacity(0.28), lineWidth: 0.75)
                        )
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        }
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.confirmingEmptyTrash)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.confirmingClearUnpinned)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.confirmingResetPreferences)
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: state.confirmingEraseAllData)
        .onAppear {
            state.clearInlineConfirmations()
            Task { await refreshLiveDiskStats() }
        }
    }

    private func refreshLiveDiskStats() async {
        await coordinator.refreshAuxiliaryMetadata(purgeExpired: false)
        state.actualDiskBytes = await coordinator.computeActualStorageDirectoryBytes()
    }

    private func storageTile(value: String, label: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ColorTokens.accent)

            Text(value)
                .font(.system(size: 17 * scale, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(ColorTokens.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(height: ceil(21 * scale), alignment: .leading)

            Text(label)
                .font(.system(size: 10.5 * scale))
                .foregroundStyle(ColorTokens.secondaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.7)
        )
    }
}
