import AppKit
import SwiftUI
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

    private var unpinnedActiveCount: Int {
        max(0, coordinator.storageSummary.totalClips - coordinator.storageSummary.pinnedClips)
    }

    var body: some View {
        let summary = coordinator.storageSummary
        let onDiskStr = ByteCountFormatter.string(fromByteCount: resolvedDiskBytes, countStyle: .file)
        let budgetStr = ByteCountFormatter.string(fromByteCount: coordinator.storageQuota.maxBytes, countStyle: .file)
        let trashCount = coordinator.trashItems.count

        VStack(alignment: .leading, spacing: 20) {
            SettingsGroupCard(
                title: "Local Storage Usage (100% Offline)",
                isSolid: isSolid,
                fontScale: scale
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(minimum: 110), spacing: 10),
                            GridItem(.flexible(minimum: 110), spacing: 10),
                            GridItem(.flexible(minimum: 110), spacing: 10),
                            GridItem(.flexible(minimum: 110), spacing: 10)
                        ],
                        spacing: 10
                    ) {
                        storageTile(value: "\(summary.totalClips)", label: "Active Clips", symbol: "doc.on.clipboard")
                        storageTile(value: "\(summary.pinnedClips)", label: "Pinned", symbol: "pin.fill")
                        storageTile(value: "\(summary.imageClips)", label: "Images", symbol: "photo")
                        storageTile(value: onDiskStr, label: "On Disk", symbol: "internaldrive")
                    }

                    // Compact live quota progress bar (database + deduplicated blobs vs. budget)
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

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
                                Capsule()
                                    .fill(quotaBarTint)
                                    .frame(width: max(quotaRatio > 0 ? 6 : 0, geo.size.width * quotaRatio))
                                    .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: quotaRatio)
                            }
                        }
                        .frame(height: 6)
                    }
                    .padding(.top, 2)
                }
                .padding(14)
            }

            SettingsGroupCard(
                title: "Retention & Disk Limits",
                footer: "Pinned clips and Pinboards are always exempt from expiration and quotas. Large payloads are deduplicated via SHA-256.",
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
                title: "Maintenance & Cleanup",
                footer: "All clipboard data lives locally in Application Support/PasteArc — zero cloud sync, zero telemetry.",
                isSolid: isSolid,
                fontScale: scale
            ) {
                SettingsControlRow(
                    "Local Storage Folder",
                    subtitle: "Inspect your SQLite database and deduplicated media blobs in Finder.",
                    fontScale: scale
                ) {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([coordinator.storageDirectoryURL])
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }

                SettingsRowDivider()

                SettingsControlRow(
                    "Database Maintenance",
                    subtitle: "Compact SQLite storage and sweep orphaned payload files.",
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
                            state.showStatus("Storage maintenance & Orphan GC completed.")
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
                        : "\(trashCount) \(trashCount == 1 ? "item" : "items") waiting for permanent removal.",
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
                                coordinator.emptyTrash()
                                state.showStatus("Emptied Trash permanently.")
                                Task {
                                    try? await Task.sleep(for: .milliseconds(300))
                                    await refreshLiveDiskStats()
                                }
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                        } else {
                            Button("Empty Trash", role: .destructive) {
                                state.confirmingClearUnpinned = false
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
                    subtitle: "Moves unpinned clips to Trash (undoable via ⌘Z). Pinned & Pinboards stay safe.",
                    fontScale: scale
                ) {
                    HStack(spacing: 6) {
                        if state.confirmingClearUnpinned && unpinnedActiveCount > 0 {
                            Button("Cancel") {
                                state.confirmingClearUnpinned = false
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)

                            Button("Move to Trash", role: .destructive) {
                                state.confirmingClearUnpinned = false
                                coordinator.clearUnpinnedHistory()
                                state.showStatus("Moved unpinned history to Trash.")
                                Task {
                                    try? await Task.sleep(for: .milliseconds(300))
                                    await refreshLiveDiskStats()
                                }
                            }
                            .nativeProminentCapsuleButton()
                            .controlSize(.small)
                        } else {
                            Button("Clear History…", role: .destructive) {
                                state.confirmingEmptyTrash = false
                                state.confirmingClearUnpinned = true
                            }
                            .nativeGlassCapsuleButton()
                            .controlSize(.small)
                            .disabled(unpinnedActiveCount == 0)
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .onAppear {
            state.confirmingEmptyTrash = false
            state.confirmingClearUnpinned = false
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
                .minimumScaleFactor(0.8)

            Text(label)
                .font(.system(size: 10.5 * scale))
                .foregroundStyle(ColorTokens.secondaryText)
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
