import SwiftUI
import DesignSystem

/// Compact, scannable Keyboard Shortcuts Cheat Sheet (`⌘/`) styled with PasteArc's Liquid Glass & Solid design system.
/// Dismissed via `Esc`, `⌘/`, or the Close button.
struct ShortcutsCheatSheetOverlay: View {
    let fontScale: CGFloat
    let isSolid: Bool
    var burnCopyEnabled: Bool = true
    var airClipEnabled: Bool = true
    var pasteSequenceEnabled: Bool = true
    var revolverEnabled: Bool = true
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private struct ShortcutGroup: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let items: [(keys: String, label: String)]
    }

    private var groups: [ShortcutGroup] {
        var pasteItems: [(keys: String, label: String)] = [
            (keys: "↵", label: "Paste / Copy selected clip"),
            (keys: "⇧↵", label: "Alternate format (Plain / Rich)"),
            (keys: "⌃↵", label: "Ghost Type into active field")
        ]
        if burnCopyEnabled {
            pasteItems.append((keys: "⌃⌥⌘C", label: "Burn Copy (one-time paste)"))
        }
        pasteItems.append(contentsOf: [
            (keys: "⌘E", label: "Quick Edit & Rename"),
            (keys: "⌘I", label: "Open Content Lens"),
            (keys: "Space", label: "Quick Look preview")
        ])

        var orgItems: [(keys: String, label: String)] = [
            (keys: "⌘P", label: "Pin / Unpin selected clip")
        ]
        if airClipEnabled {
            orgItems.append((keys: "⇧⌘P", label: "Pin to Air (floating card)"))
        }
        orgItems.append(contentsOf: [
            (keys: "⌘⌫", label: "Move to Trash / Delete"),
            (keys: "⌘Z", label: "Undo last delete"),
            (keys: "⌘A", label: "Select all visible clips"),
            (keys: "⌘N", label: "New reusable snippet")
        ])

        var surfaceItems: [(keys: String, label: String)] = []
        if pasteSequenceEnabled {
            surfaceItems.append((keys: "⌘⇧S", label: "Toggle Paste Sequence rail"))
        }
        surfaceItems.append(contentsOf: [
            (keys: "⌘T", label: "Toggle Timeline Scrubber"),
            (keys: "⌘,", label: "Open Settings"),
            (keys: "⌘/", label: "Toggle this Cheat Sheet")
        ])
        if revolverEnabled {
            surfaceItems.append((keys: "Revolver ⌘P", label: "Pin / Unpin in Revolver"))
            surfaceItems.append((keys: "Revolver ⇧Tab", label: "Toggle Pinned filter in Revolver"))
        }

        return [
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
                items: pasteItems
            ),
            ShortcutGroup(
                id: "org",
                title: "Organization & Safety",
                symbol: "pin.fill",
                items: orgItems
            ),
            ShortcutGroup(
                id: "surfaces",
                title: "Surfaces & Tools",
                symbol: "sparkles",
                items: surfaceItems
            )
        ]
    }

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
                    ForEach(groups) { group in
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
