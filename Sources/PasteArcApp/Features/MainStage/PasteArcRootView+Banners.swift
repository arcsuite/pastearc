import SwiftUI
import CoreModels
import DesignSystem
import PasteDispatch

/// SRP Extension for `PasteArcRootView`:
/// Top contextual status banners (Accessibility Auto-Paste guidance, Trash retention/empty bar,
/// and Copy-Burst Paste Sequence suggestion banner).
extension PasteArcRootView {

    @ViewBuilder
    var stageStatusBanners: some View {
        let isModalOverlayActive = coordinator.showFeatureGuide || coordinator.showNewSnippetSheet

        #if DIRECT_DISTRIBUTION
        if !isModalOverlayActive,
           SparkleUpdaterController.shared.hasBannerUpdate,
           let update = SparkleUpdaterController.shared.availableUpdate {
            let gold = Color(red: 0.918, green: 0.702, blue: 0.220)
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(gold)
                Text("PasteArc v\(update.version) is available")
                    .font(.system(size: 11 * coordinator.userFontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button("What's New & Update") {
                    SparkleUpdaterController.shared.presentUpdateWindow()
                }
                .nativeProminentCapsuleButton()
                .controlSize(.mini)
                .fixedSize()
                Button {
                    SparkleUpdaterController.shared.dismissBannerForSession()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Dismiss Update Banner")
                .help("Dismiss until next launch")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6.5)
            .background(gold.opacity(colorSchemeContrast == .increased ? 0.20 : 0.11))
            .overlay(alignment: .bottom) { hairlineHorizontal }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
        #endif

        if !isModalOverlayActive && coordinator.needsAccessibilityAttention && !coordinator.dismissAccessibilityBanner {
            let isReset = coordinator.isAccessibilityPermissionReset
            let affected = coordinator.accessibilityAffectedSummary
            HStack(spacing: 8) {
                Image(systemName: isReset ? "exclamationmark.shield.fill" : "bolt.shield.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(ColorTokens.sensitiveWarning)
                ViewThatFits(in: .horizontal) {
                    Text(isReset
                         ? "macOS reset Accessibility — \(affected) paused. Remove (−) & re-add (+) PasteArc."
                         : "Enable Accessibility for \(affected)")
                        .font(.system(size: 11 * coordinator.userFontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                    Text(isReset
                         ? "Accessibility reset — remove (−) & re-add (+) PasteArc"
                         : "Enable Accessibility for Auto-Paste & Revolver")
                        .font(.system(size: 11 * coordinator.userFontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.primaryText)
                        .lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 6)
                Button {
                    coordinator.refreshAccessibilityStatus()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(width: 24, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityLabel("Refresh Accessibility Permission Status")
                .accessibilityHint("Checks whether macOS Accessibility permission is now enabled.")
                .help("Re-check Accessibility permission")
                Button(isReset ? "Fix…" : "Enable…") {
                    coordinator.requestAccessibilityForAutoPaste()
                }
                .nativeProminentCapsuleButton()
                .controlSize(.mini)
                .fixedSize()
                .accessibilityLabel(isReset ? "Fix Accessibility Permission" : "Enable Accessibility Permission")
                .accessibilityHint("Opens macOS Accessibility settings. If PasteArc is already listed after an update, remove it with minus and add it again.")
                .help("Opens System Settings → Privacy & Security → Accessibility. If PasteArc is already listed after an update, remove it with − and add it again.")
                Button {
                    coordinator.dismissAccessibilityBanner = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Dismiss Accessibility Banner")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(ColorTokens.sensitiveWarning.opacity(colorSchemeContrast == .increased ? 0.22 : 0.13))
            .overlay(alignment: .bottom) {
                if colorSchemeContrast == .increased {
                    Rectangle()
                        .fill(ColorTokens.sensitiveWarning.opacity(0.65))
                        .frame(height: 1)
                } else {
                    hairlineHorizontal
                }
            }
            .accessibilityElement(children: .contain)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }

        if coordinator.showRecentlyDeleted && !coordinator.trashItems.isEmpty {
            HStack(spacing: 10) {
                Label("Deleted clips auto-expire after 30 days", systemImage: "trash")
                    .font(.system(size: 11.5 * coordinator.userFontScale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button("Restore All") {
                    coordinator.restoreAllTrash()
                }
                .nativeGlassCapsuleButton()
                .controlSize(.mini)

                Button("Empty Trash", role: .destructive) {
                    entrance.isConfirmingEmptyTrash = true
                }
                .nativeGlassCapsuleButton()
                .controlSize(.mini)
                .confirmationDialog(
                    "Permanently empty Trash?",
                    isPresented: Binding(
                        get: { entrance.isConfirmingEmptyTrash },
                        set: { entrance.isConfirmingEmptyTrash = $0 }
                    ),
                    titleVisibility: .visible
                ) {
                    Button("Empty Trash Permanently", role: .destructive) {
                        coordinator.emptyTrash()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    let count = max(coordinator.storageSummary.trashClips, coordinator.trashItems.count)
                    Text("This permanently deletes \(count) \(count == 1 ? "clip" : "clips") and cannot be undone.")
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }

        if !isModalOverlayActive && coordinator.pasteSequenceEnabled && !coordinator.pasteQueue.burstSuggestedItems.isEmpty && !coordinator.pasteQueue.isDrawerExpanded {
            HStack(spacing: 8) {
                Image(systemName: "arrow.right.to.line.compact")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ColorTokens.accent)
                Text("Copied \(coordinator.pasteQueue.burstSuggestedItems.count) items quickly — start a Paste Sequence?")
                    .font(.system(size: 11 * coordinator.userFontScale, weight: .medium))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Start Sequence") {
                    coordinator.pasteQueue.acceptCopyBurstSuggestion()
                    onSyncQueuePill()
                }
                .nativeProminentCapsuleButton()
                .controlSize(.mini)
                Button {
                    coordinator.pasteQueue.dismissCopyBurstSuggestion()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss Paste Sequence Suggestion")
                .help("Dismiss suggestion")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(ColorTokens.accent.opacity(0.09))
            .overlay(alignment: .bottom) { hairlineHorizontal }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}
