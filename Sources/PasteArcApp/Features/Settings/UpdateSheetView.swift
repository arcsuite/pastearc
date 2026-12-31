import AppKit
import SwiftUI
import MarkdownUI
import DesignSystem

/// Floating, Full-Screen-safe Liquid Glass window controller for the native "What's New & Update" sheet.
@MainActor
public final class UpdateWindowController {
    public static let shared = UpdateWindowController()

    private var window: NSPanel?

    private init() {}

    public func show(release: GitHubReleaseInfo, updater: SparkleUpdaterController) {
        if let existing = window {
            existing.contentView = NSHostingView(rootView: UpdateSheetView(release: release, updater: updater))
            existing.center()
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 470),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: UpdateSheetView(release: release, updater: updater))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = panel
    }

    public func close() {
        window?.orderOut(nil)
    }
}

/// Native Liquid Glass "What's New & Update" experience replacing standard NSAlert dialogs.
struct UpdateSheetView: View {
    let release: GitHubReleaseInfo
    @Bindable var updater: SparkleUpdaterController

    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedHomebrew: Bool = false

    private var goldAccent: Color {
        Color(red: 0.918, green: 0.702, blue: 0.220)
    }

    var body: some View {
        LiquidStageContainer(cornerRadius: 18, isSolid: false) {
            VStack(spacing: 0) {
                headerSection
                Divider().opacity(0.24)
                releaseNotesSection
                if updater.downloadState != .idle {
                    Divider().opacity(0.24)
                    downloadStatusStrip
                }
                Divider().opacity(0.24)
                footerActions
            }
        }
        .frame(width: 500, height: 470)
    }

    private var headerSection: some View {
        HStack(spacing: 14) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .shadow(color: Color.black.opacity(0.22), radius: 6, x: 0, y: 3)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text("PasteArc v\(release.version) is Available")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(ColorTokens.primaryText)
                }

                HStack(spacing: 6) {
                    Text("v\(updater.currentShortVersion) → v\(release.version)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(goldAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(goldAccent.opacity(colorScheme == .dark ? 0.18 : 0.14))
                        .clipShape(Capsule())

                    Text("ArcSuite · GitHub Releases")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ColorTokens.secondaryText)
                }
            }

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 20)
        .padding(.top, 26)
        .padding(.bottom, 16)
    }

    private var releaseNotesSection: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 10) {
                if release.releaseNotes.isEmpty {
                    Text("A new version of PasteArc is ready with performance improvements and refinements.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(ColorTokens.secondaryText)
                } else {
                    Markdown(release.releaseNotes)
                        .markdownTextStyle {
                            FontSize(12.5)
                            ForegroundColor(ColorTokens.primaryText)
                        }
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.035 : 0.025))
    }

    @ViewBuilder
    private var downloadStatusStrip: some View {
        HStack(spacing: 10) {
            switch updater.downloadState {
            case .idle:
                EmptyView()
            case .downloading(let progress):
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(goldAccent)
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .frame(width: 34, alignment: .trailing)
                Button("Cancel") {
                    updater.cancelDownload()
                }
                .nativeGlassCapsuleButton()
                .controlSize(.mini)
            case .verifying:
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                Text("Verifying SHA-256 checksum…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ColorTokens.primaryText)
                Spacer()
            case .ready(let fileURL, let verified):
                Image(systemName: verified ? "checkmark.shield.fill" : "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemGreen))
                Text(verified
                     ? "SHA-256 verified — \(fileURL.lastPathComponent) opened."
                     : "Downloaded — \(fileURL.lastPathComponent) opened.")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(1)
                Spacer()
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                }
                .nativeGlassCapsuleButton()
                .controlSize(.mini)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ColorTokens.sensitiveWarning)
                Text(message)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ColorTokens.primaryText)
                    .lineLimit(2)
                Spacer()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var footerActions: some View {
        let isDownloading: Bool = {
            if case .downloading = updater.downloadState { return true }
            if case .verifying = updater.downloadState { return true }
            return false
        }()

        return HStack(spacing: 8) {
            Button("Skip v\(release.version)") {
                updater.skipVersion(release.version)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(ColorTokens.secondaryText)

            Spacer(minLength: 8)

            Button("Later") {
                updater.dismissBannerForSession()
                UpdateWindowController.shared.close()
            }
            .nativeGlassCapsuleButton()
            .controlSize(.regular)

            if updater.isInstalledViaHomebrew {
                Button(release.dmgDownloadURL != nil ? "Download DMG" : "Release Page") {
                    updater.downloadAndVerifyDMG(for: release)
                }
                .nativeGlassCapsuleButton()
                .controlSize(.regular)
                .disabled(isDownloading)

                Button(copiedHomebrew ? "Copied brew upgrade" : "Copy brew upgrade") {
                    updater.copyHomebrewUpgradeCommand()
                    copiedHomebrew = true
                }
                .nativeProminentCapsuleButton()
                .controlSize(.regular)
            } else {
                Button(copiedHomebrew ? "Copied brew" : "Copy brew") {
                    updater.copyHomebrewUpgradeCommand()
                    copiedHomebrew = true
                }
                .nativeGlassCapsuleButton()
                .controlSize(.regular)

                Button(release.dmgDownloadURL != nil ? "Download & Verify DMG" : "Open Release Page") {
                    updater.downloadAndVerifyDMG(for: release)
                }
                .nativeProminentCapsuleButton()
                .controlSize(.regular)
                .disabled(isDownloading)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }
}
