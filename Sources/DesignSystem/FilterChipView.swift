import SwiftUI

/// Minimal, Spotlight-native filter pill with 120Hz spring selection morph, optional matchedGeometryEffect glide,
/// and tactile press detent.
public struct FilterChipView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let title: String
    public let symbolName: String?
    public let isSelected: Bool
    public let fontScale: CGFloat
    public let matchedID: String?
    public let namespace: Namespace.ID?
    public let action: () -> Void

    public init(
        title: String,
        symbolName: String? = nil,
        isSelected: Bool,
        fontScale: CGFloat = 1.0,
        matchedID: String? = nil,
        namespace: Namespace.ID? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.symbolName = symbolName
        self.isSelected = isSelected
        self.fontScale = fontScale
        self.matchedID = matchedID
        self.namespace = namespace
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbolName {
                    Image(systemName: symbolName)
                        .font(.system(size: 11 * fontScale, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? ColorTokens.accent : ColorTokens.secondaryText)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: 12 * fontScale, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9.5)
            .padding(.vertical, 4.5)
            .foregroundStyle(isSelected ? ColorTokens.primaryText : ColorTokens.secondaryText)
            .background {
                if isSelected {
                    selectedCapsule
                } else if matchedID == nil {
                    Capsule()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055))
                        .overlay(
                            Capsule()
                                .strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.7)
                        )
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePressButtonStyle())
        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: isSelected)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private var selectedCapsule: some View {
        let base = Capsule()
            .fill(ColorTokens.accent.opacity(0.15))
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.32), ColorTokens.accent.opacity(0.45)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
            )
        if let matchedID, let namespace {
            base.matchedGeometryEffect(id: matchedID, in: namespace)
        } else {
            base
        }
    }
}
