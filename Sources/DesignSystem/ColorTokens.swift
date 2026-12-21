import SwiftUI

/// Semantic, glass-native color palette designed to melt seamlessly into macOS Liquid Glass
/// in both Light and Dark appearances with WCAG AA+ contrast.
public enum ColorTokens {
    public static let primaryText = Color(nsColor: .labelColor)
    public static let secondaryText = Color(nsColor: .secondaryLabelColor)
    public static let hairlineBorder = Color.primary.opacity(0.10)
    public static let cardBackground = Color.primary.opacity(0.055)
    public static let sensitiveWarning = Color(nsColor: .systemOrange)
    public static let accent = Color.accentColor
}
