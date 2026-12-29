import AppKit
import SwiftUI
import CoreModels
import DesignSystem
import PlatformServices

/// Rich file preview hero stage and extension pills for `ClipCardView`, extracted for SRP clarity.
extension ClipCardView {
    @ViewBuilder
    func fileExtensionPill(_ label: String, accent: Color, compact: Bool) -> some View {
        Text(label)
            .font(.system(size: (compact ? 8.5 : 9.0) * fontScale, weight: .bold, design: .rounded))
            .tracking(0.3)
            .foregroundStyle(accent.opacity(colorScheme == .dark ? 0.96 : 0.90))
            .padding(.horizontal, compact ? 5 : 6.5)
            .padding(.vertical, compact ? 1.5 : 2.5)
            .background(accent.opacity(colorScheme == .dark ? 0.19 : 0.12))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(accent.opacity(colorScheme == .dark ? 0.34 : 0.22), lineWidth: 0.6)
            )
            .fixedSize()
    }

    @ViewBuilder
    func fileGridHeroStage(summary: FileClipVisualSummary, stageHeight: CGFloat) -> some View {
        let meta = summary.primary
        let accent = meta.accentColor
        let resolvedHeight = max(112, stageHeight)

        ZStack {
            // Calm Apple-native tinted frosted stage
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            accent.opacity(colorScheme == .dark ? 0.13 : 0.08),
                            accent.opacity(colorScheme == .dark ? 0.05 : 0.025)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(accent.opacity(colorScheme == .dark ? 0.20 : 0.13), lineWidth: 0.75)
                )

            if summary.isMultiFile {
                // Fanned multi-file icon stack
                VStack(spacing: 8) {
                    ZStack {
                        if summary.secondaryIcons.count >= 2 {
                            Image(nsImage: summary.secondaryIcons[1])
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 44, height: 44)
                                .rotationEffect(.degrees(12))
                                .offset(x: 18, y: 2)
                                .opacity(0.84)
                                .shadow(color: Color.black.opacity(0.16), radius: 4, y: 2)
                        }
                        if let second = summary.secondaryIcons.first {
                            Image(nsImage: second)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 46, height: 46)
                                .rotationEffect(.degrees(-11))
                                .offset(x: -17, y: 2)
                                .opacity(0.90)
                                .shadow(color: Color.black.opacity(0.18), radius: 5, y: 2)
                        }
                        Image(nsImage: meta.systemIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 52, height: 52)
                            .shadow(color: Color.black.opacity(0.24), radius: 8, y: 4)
                    }

                    Text("\(summary.totalCount) files ready to paste")
                        .font(.system(size: 10.5 * fontScale, weight: .medium))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .lineLimit(1)
                }
                .padding(10)
            } else if let qlThumb = meta.quickLookThumbnail {
                // Real QuickLook document / media page preview with paper shadow
                Image(nsImage: qlThumb)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: resolvedHeight - 16)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.65), lineWidth: 0.6)
                    )
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.40 : 0.16), radius: 7, y: 3)
                    .padding(8)
            } else if !meta.csvHeaders.isEmpty {
                // Mini spreadsheet preview for CSV / TSV files
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(nsImage: meta.systemIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 18, height: 18)
                        Text("Table Preview")
                            .font(.system(size: 10 * fontScale, weight: .semibold))
                            .foregroundStyle(accent)
                        Spacer(minLength: 4)
                        Text("\(meta.csvHeaders.count) cols")
                            .font(.system(size: 9.5 * fontScale, design: .monospaced))
                            .foregroundStyle(ColorTokens.secondaryText)
                    }

                    VStack(spacing: 0) {
                        HStack(spacing: 6) {
                            ForEach(Array(meta.csvHeaders.prefix(3).enumerated()), id: \.offset) { _, col in
                                Text(col)
                                    .font(.system(size: 9.5 * fontScale, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(accent)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(accent.opacity(colorScheme == .dark ? 0.18 : 0.11))

                        if !meta.csvSampleRow.isEmpty {
                            Rectangle()
                                .fill(accent.opacity(0.18))
                                .frame(height: 0.5)

                            HStack(spacing: 6) {
                                ForEach(Array(meta.csvSampleRow.prefix(3).enumerated()), id: \.offset) { _, val in
                                    Text(val)
                                        .font(.system(size: 9.5 * fontScale, design: .monospaced))
                                        .foregroundStyle(ColorTokens.primaryText.opacity(0.88))
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                        }
                    }
                    .background(colorScheme == .dark ? Color.black.opacity(0.24) : Color.white.opacity(0.68))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(accent.opacity(0.22), lineWidth: 0.6)
                    )
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else if !meta.miniPreviewLines.isEmpty {
                // Mini code / text excerpt preview
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Image(nsImage: meta.systemIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 16, height: 16)
                        Text(meta.category.displayLabel)
                            .font(.system(size: 9.5 * fontScale, weight: .semibold))
                            .foregroundStyle(accent)
                        Spacer()
                    }

                    VStack(alignment: .leading, spacing: 2.5) {
                        ForEach(Array(meta.miniPreviewLines.prefix(3).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10 * fontScale, design: .monospaced))
                                .foregroundStyle(ColorTokens.primaryText.opacity(0.86))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(colorScheme == .dark ? Color.black.opacity(0.24) : Color.white.opacity(0.68))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                // Authentic macOS Icon Hero (.app with dominant aura, Folder, Archive, Generic)
                ZStack {
                    if meta.isApplication {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        accent.opacity(colorScheme == .dark ? 0.30 : 0.20),
                                        accent.opacity(0.0)
                                    ],
                                    center: .center,
                                    startRadius: 4,
                                    endRadius: 46
                                )
                            )
                            .frame(width: 92, height: 92)
                    }

                    VStack(spacing: 6) {
                        Image(nsImage: meta.systemIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: meta.isApplication ? 58 : 50, height: meta.isApplication ? 58 : 50)
                            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.16), radius: 8, y: 4)

                        Text(meta.isApplication ? "macOS Application" : meta.category.displayLabel)
                            .font(.system(size: 10 * fontScale, weight: .medium))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: resolvedHeight)
        .saturation(meta.exists ? 1.0 : 0.22)
        .opacity(meta.exists ? 1.0 : 0.72)
        .overlay(alignment: .topTrailing) {
            if !meta.exists {
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text("Missing")
                        .font(.system(size: 9 * fontScale, weight: .semibold))
                }
                .foregroundStyle(ColorTokens.sensitiveWarning)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background {
                    if isSolidSurface || reduceTransparency {
                        Capsule().fill(Color(nsColor: .windowBackgroundColor))
                    } else {
                        Capsule().fill(.ultraThinMaterial)
                    }
                }
                .overlay(Capsule().strokeBorder(ColorTokens.sensitiveWarning.opacity(0.40), lineWidth: 0.6))
                .padding(7)
            }
        }
    }
}
