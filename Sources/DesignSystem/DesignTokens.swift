import SwiftUI

/// Centralized spacing (4pt/8pt grid), concentric corner radii, and motion tokens.
public enum DesignTokens {
    public enum Spacing {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let sm: CGFloat = 12
        public static let md: CGFloat = 16
        public static let lg: CGFloat = 24
    }

    /// Concentric radii: outerRadius = innerRadius + padding.
    public enum Radius {
        public static let badge: CGFloat = 6
        public static let card: CGFloat = 12
        public static let panel: CGFloat = 18
    }

    public enum Stroke {
        public static let hairline: CGFloat = 0.65
    }
}
