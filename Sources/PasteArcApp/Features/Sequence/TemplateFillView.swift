import AppKit
import SwiftUI
import AppCore
import CoreModels
import ContentIntelligence
import DesignSystem

@MainActor
@Observable
final class TemplateFillState {
    var values: [String: String] = [:]
    var cachedClipboardText: String = ""
    var initializedForID: UUID?

    func sync(with item: ClipItem, specs: [(name: String, defaultValue: String)]) {
        guard initializedForID != item.id else { return }
        initializedForID = item.id
        cachedClipboardText = PasteboardCoordinator.shared.readCurrentString() ?? ""
        var initial: [String: String] = [:]
        for spec in specs where !spec.defaultValue.isEmpty {
            initial[spec.name] = spec.defaultValue
        }
        values = initial
    }
}

/// Breathable inline variable-filler for dynamic `{{placeholder}}` / `{{key:default}}` template clips,
/// with `{{date_fa}}` (Jalali), `{{clipboard}}`, Return-to-submit, and live bilingual Vazirmatn + RTL preview.
struct TemplateFillView: View {
    let item: ClipItem
    let placeholders: [String]
    let fontScale: CGFloat
    var showScrollbars: Bool = false
    let onCopyFilled: (String) -> Void
    let onCancel: () -> Void

    @State private var state = TemplateFillState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var specs: [(name: String, defaultValue: String)] {
        TemplateEngine.customPlaceholderSpecs(in: item.plainTextPreview)
    }

    var body: some View {
        let filledCount = specs.filter { !(state.values[$0.name]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }.count
        let allFilled = !specs.isEmpty && filledCount == specs.count
        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: 8) {
                Label("Fill Template Variables", systemImage: "curlybraces.square")
                    .font(TypographyTokens.panelTitle(scale: fontScale))
                    .foregroundStyle(ColorTokens.primaryText)
                if !specs.isEmpty {
                    Text("\(filledCount)/\(specs.count)")
                        .font(.system(size: 10.5 * fontScale, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(allFilled ? Color(nsColor: .systemGreen) : ColorTokens.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background((allFilled ? Color(nsColor: .systemGreen) : ColorTokens.accent).opacity(0.14))
                        .clipShape(Capsule())
                        .animation(ProMotionPhysics.snappyDetent(reduceMotion: reduceMotion), value: filledCount)
                }
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(ColorTokens.secondaryText)
                }
                .buttonStyle(TactilePressButtonStyle())
                .accessibilityLabel("Cancel template fill")
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(specs, id: \.name) { spec in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(spec.name)
                                    .font(TypographyTokens.metadata(scale: fontScale))
                                    .foregroundStyle(ColorTokens.secondaryText)
                                if !spec.defaultValue.isEmpty {
                                    Text("default: \(spec.defaultValue)")
                                        .font(.system(size: 10 * fontScale))
                                        .foregroundStyle(ColorTokens.secondaryText.opacity(0.7))
                                }
                            }
                            TextField(spec.defaultValue.isEmpty ? "Enter \(spec.name)…" : spec.defaultValue, text: Binding(
                                get: { state.values[spec.name] ?? "" },
                                set: { state.values[spec.name] = $0 }
                            ))
                            .textFieldStyle(.plain)
                            .font(BilingualFontEngine.font(for: state.values[spec.name] ?? "", size: 13 * fontScale))
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(Color.primary.opacity(0.055))
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(ColorTokens.hairlineBorder, lineWidth: 0.75))
                            .onSubmit {
                                onCopyFilled(renderedPreview)
                            }
                        }
                    }
                }
                .background(ScrollViewPanBridge(axis: .vertical, showScrollbar: showScrollbars))
            }
            .frame(maxHeight: 170)

            Text("Live Preview")
                .font(TypographyTokens.metadata(scale: fontScale))
                .foregroundStyle(ColorTokens.secondaryText)
                .padding(.top, DesignTokens.Spacing.xxs)

            ScrollView(.vertical, showsIndicators: false) {
                let preview = renderedPreview
                let isRTL = BilingualFontEngine.prefersRightToLeft(preview)
                BilingualParagraphsView(
                    text: preview,
                    font: BilingualFontEngine.font(for: preview, size: 13 * fontScale),
                    color: ColorTokens.primaryText,
                    lineSpacing: isRTL ? 5 : 3.5
                )
                    .contentTransition(.interpolate)
                    .padding(DesignTokens.Spacing.sm)
                    .background(Color.primary.opacity(0.045))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .animation(reduceMotion ? .none : .easeOut(duration: 0.14), value: preview)
                    .background(ScrollViewPanBridge(axis: .vertical, showScrollbar: showScrollbars))
            }
            .frame(maxHeight: 130)

            HStack {
                Text("Press Return to paste immediately")
                    .font(.system(size: 10.5 * fontScale))
                    .foregroundStyle(ColorTokens.secondaryText)
                Spacer()
                Button("Cancel", action: onCancel)
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                Button("Copy / Paste Filled") {
                    onCopyFilled(renderedPreview)
                }
                .nativeProminentCapsuleButton()
                .controlSize(.small)
            }
        }
        .onAppear {
            state.sync(with: item, specs: specs)
        }
        .onChange(of: item.id) { _, _ in
            state.sync(with: item, specs: specs)
        }
    }

    private var renderedPreview: String {
        TemplateEngine.render(
            template: item.plainTextPreview,
            values: state.values,
            clipboardText: state.cachedClipboardText
        )
    }
}
