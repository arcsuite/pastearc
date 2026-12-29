import SwiftUI
import DesignSystem

/// Compact, scannable Keyboard Shortcuts Cheat Sheet (`⌘/`) styled with PasteArc's Liquid Glass & Solid design system.
/// Dismissed via `Esc`, `⌘/`, or the Close button.
struct ShortcutsCheatSheetOverlay: View {
    let fontScale: CGFloat
    let isSolid: Bool
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private struct ShortcutGroup: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let items: [(keys: String, label: String)]
    }

    private static let groups: [ShortcutGroup] = [
        ShortcutGroup(
            id: "nav",
            title: "Navigation & Search",
            symbol: "magnifyingglass",
            items: [
                ("↑ / ↓ / ← / →", "Move clip selection"),
                ("⌘1 … ⌘9", "Instant paste clip #1–#9"),
                ("⌃1 / ⌃2", "Switch to All / Pinned"),
                ("⌃3 … ⌃9", "Jump to Pinboards"),
                ("⌘F", "Focus search bar"),
                ("Esc", "Close overlay or dismiss")
            ]
        ),
        ShortcutGroup(
            id: "paste",
            title: "Copy, Paste & Edit",
            symbol: "doc.on.clipboard",
            items: [
                ("↵", "Paste / Copy selected clip"),
                ("⇧↵", "Alternate format (Plain / Rich)"),
                ("⌃↵", "Ghost Type into active field"),
                ("⌃⌥⌘C", "Burn Copy (one-time paste)"),
                ("⌘E", "Quick Edit & Rename"),
                ("⌘I", "Open Content Lens"),
                ("Space", "Quick Look preview")
            ]
        ),
        ShortcutGroup(
            id: "org",
            title: "Organization & Safety",
            symbol: "pin.fill",
            items: [
                ("⌘P", "Pin / Unpin selected clip"),
                ("⇧⌘P", "Pin to Air (floating card)"),
                ("⌘⌫", "Move to Trash / Delete"),
                ("⌘Z", "Undo last delete"),
                ("⌘A", "Select all visible clips"),
                ("⌘N", "New reusable snippet")
            ]
        ),
        ShortcutGroup(
            id: "surfaces",
            title: "Surfaces & Tools",
            symbol: "sparkles",
            items: [
                ("⌘⇧S", "Toggle Paste Sequence rail"),
                ("⌘T", "Toggle Timeline Scrubber"),
                ("⌘,", "Open Settings"),
                ("⌘/", "Toggle this Cheat Sheet"),
                ("Revolver ⌘P", "Pin / Unpin in Revolver"),
                ("Revolver ⇧Tab", "Toggle Pinned filter in Revolver")
            ]
        )
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ColorTokens.accent.opacity(colorScheme == .dark ? 0.22 : 0.14))
                        .frame(width: 28, height: 28)
                    Image(systemName: "keyboard")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ColorTokens.accent)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("Keyboard Shortcuts")
                        .font(.system(size: 14.5 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Text("Press ⌘/ or Esc anytime to dismiss")
                        .font(.system(size: 11 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                }

                Spacer()

                Button(action: onClose) {
                    Label("Close", systemImage: "xmark")
                        .font(.system(size: 11.5 * fontScale, weight: .medium))
                }
                .nativeGlassCapsuleButton()
                .controlSize(.small)
                .accessibilityLabel("Close Keyboard Shortcuts Cheat Sheet")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Rectangle()
                .fill(ColorTokens.hairlineBorder)
                .frame(height: 0.5)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(minimum: 220), spacing: 14, alignment: .top),
                        GridItem(.flexible(minimum: 220), spacing: 14, alignment: .top)
                    ],
                    spacing: 14
                ) {
                    ForEach(Self.groups) { group in
                        groupCard(group)
                    }
                }
                .padding(18)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keyboard Shortcuts Cheat Sheet")
    }

    private func groupCard(_ group: ShortcutGroup) -> some View {
        let highContrast = colorSchemeContrast == .increased
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: group.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ColorTokens.accent)
                Text(group.title)
                    .font(.system(size: 12 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
            }

            VStack(spacing: 6) {
                ForEach(Array(group.items.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 8) {
                        Text(entry.label)
                            .font(.system(size: 11.5 * fontScale))
                            .foregroundStyle(ColorTokens.secondaryText)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(entry.keys)
                            .font(.system(size: 10.5 * fontScale, weight: .semibold, design: .monospaced))
                            .foregroundStyle(ColorTokens.primaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.065))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(
                                        highContrast ? Color.primary.opacity(0.4) : ColorTokens.hairlineBorder,
                                        lineWidth: highContrast ? 1.0 : 0.6
                                    )
                            )
                            .fixedSize()
                    }
                }
            }
        }
        .padding(12)
        .background(
            isSolid
                ? Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03)
                : Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    highContrast ? Color.primary.opacity(0.35) : ColorTokens.hairlineBorder,
                    lineWidth: highContrast ? 1.0 : 0.65
                )
        )
    }
}
