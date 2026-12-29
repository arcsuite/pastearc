import AppKit
import SwiftUI
import CoreModels
import ContentIntelligence
import DesignSystem

/// SRP Overlay Module for `PasteArcRootView`:
/// - Full-Size Image Lightbox with Save As & Escape dismissal
/// - Bilingual RTL/LTR Manual Snippet & Dynamic Template Editor.
extension PasteArcRootView {

    func imageLightboxOverlay(item: ClipItem, image: NSImage) -> some View {
        ZStack {
            ZStack {
                if isSolid {
                    Color.black.opacity(0.86)
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                    Color.black.opacity(0.46)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onTapGesture {
                coordinator.lightboxImageItem = nil
            }

            VStack(spacing: 12) {
                HStack {
                    Text("\(Int(image.size.width))×\(Int(image.size.height))  ·  \(ByteCountFormatter.string(fromByteCount: Int64(item.payloadByteSize), countStyle: .file))")
                        .font(.system(size: 12 * coordinator.userFontScale, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Button {
                        coordinator.saveImageAs(item)
                    } label: {
                        Label("Save As…", systemImage: "square.and.arrow.down")
                            .font(.system(size: 12 * coordinator.userFontScale, weight: .medium))
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)

                    Button {
                        coordinator.lightboxImageItem = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close image preview")
                }

                LiveTextImageView(image: image)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(20)
        }
        .padding(EdgeInsets(top: 18, leading: 26, bottom: 32, trailing: 26))
    }

    var newSnippetEditorView: some View {
        NewSnippetEditorView(coordinator: coordinator, draft: entrance.newSnippetDraft)
    }
}

@MainActor
@Observable
final class NewSnippetDraftState {
    var title: String = ""
    var body: String = ""
    var pinPermanently: Bool = true
    var destinationPinboardID: UUID?

    func reset(pinboardID: UUID?) {
        title = ""
        body = ""
        pinPermanently = true
        destinationPinboardID = pinboardID
    }
}

/// Focused, keyboard-first manual Snippet & Dynamic Template composer (`⌘N` to open, `⌘↩` to save, `Esc` to cancel).
private struct NewSnippetEditorView: View {
    @Bindable var coordinator: AppCoordinator
    let draft: NewSnippetDraftState
    @FocusState private var focusedField: Field?

    private enum Field {
        case title
        case body
    }

    private static let tokenCatalog: [(token: String, help: String)] = [
        ("{{date}}", "Insert today's date (e.g. Dec 12, 2026)"),
        ("{{date_fa}}", "Insert Persian Jalali date (yyyy/MM/dd)"),
        ("{{time}}", "Insert current local time"),
        ("{{iso_date}}", "Insert ISO-8601 date (YYYY-MM-DD)"),
        ("{{uuid}}", "Generate a fresh UUID on paste"),
        ("{{clipboard}}", "Insert current clipboard text on paste"),
        ("{{name:Client}}", "Prompt for a custom variable (with default value) on paste")
    ]

    private var canSave: Bool {
        !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isDynamicTemplate: Bool {
        TemplateEngine.hasAnyPlaceholder(in: draft.body)
    }

    private var selectedPinboard: Pinboard? {
        guard let id = draft.destinationPinboardID else { return nil }
        return coordinator.pinboards.first(where: { $0.id == id })
    }

    private func commitSave() {
        guard canSave else { return }
        coordinator.createManualSnippet(
            title: draft.title,
            content: draft.body,
            pinboardID: draft.destinationPinboardID,
            pin: draft.pinPermanently
        )
    }

    var body: some View {
        let scale = coordinator.userFontScale
        let titleIsRTL = BilingualFontEngine.prefersRightToLeft(draft.title)
        let bodyIsRTL = BilingualFontEngine.prefersRightToLeft(draft.body)

        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(ColorTokens.accent)
                Text("New Snippet & Template")
                    .font(TypographyTokens.panelTitle(scale: scale))
                    .foregroundStyle(ColorTokens.primaryText)

                if isDynamicTemplate {
                    Label("Dynamic Template", systemImage: "sparkles")
                        .font(.system(size: 10 * scale, weight: .semibold))
                        .foregroundStyle(ColorTokens.accent)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(ColorTokens.accent.opacity(0.12))
                        .clipShape(Capsule())
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                Spacer()

                Button {
                    coordinator.showNewSnippetSheet = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.07))
                        .clipShape(Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("Cancel (Esc)")
                .accessibilityLabel("Cancel new snippet")
            }

            // Native frosted title field
            HStack(spacing: 8) {
                Image(systemName: "tag")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ColorTokens.secondaryText)
                TextField("Title (optional, e.g. Meeting Follow-Up, SQL Template)…", text: Binding(
                    get: { draft.title },
                    set: { draft.title = $0 }
                ))
                .textFieldStyle(.plain)
                .focused($focusedField, equals: .title)
                .onSubmit {
                    focusedField = .body
                }
                .font(BilingualFontEngine.font(for: draft.title, size: 13 * scale, weight: .medium))
                .environment(\.layoutDirection, titleIsRTL ? .rightToLeft : .leftToRight)
                .accessibilityLabel("Snippet title")
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Color.primary.opacity(0.055))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(focusedField == .title ? ColorTokens.accent.opacity(0.45) : ColorTokens.hairlineBorder, lineWidth: 0.9)
            )

            // Multi-line frosted body editor
            ZStack(alignment: .topLeading) {
                if draft.body.isEmpty {
                    Text("Write your reusable snippet or dynamic template with {{tokens}}…")
                        .font(.system(size: 13 * scale))
                        .foregroundStyle(ColorTokens.secondaryText.opacity(0.65))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }

                TextEditor(text: Binding(
                    get: { draft.body },
                    set: { draft.body = $0 }
                ))
                .focused($focusedField, equals: .body)
                .font(BilingualFontEngine.font(for: draft.body, size: 13 * scale))
                .environment(\.layoutDirection, bodyIsRTL ? .rightToLeft : .leftToRight)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .accessibilityLabel("Snippet content")
            }
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(focusedField == .body ? ColorTokens.accent.opacity(0.45) : ColorTokens.hairlineBorder, lineWidth: 0.9)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Dynamic template token bar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("Tokens")
                        .font(.system(size: 10.5 * scale, weight: .semibold))
                        .foregroundStyle(ColorTokens.secondaryText)
                    ForEach(Self.tokenCatalog, id: \.token) { entry in
                        Button {
                            let needsSpace = !draft.body.isEmpty && !draft.body.hasSuffix(" ") && !draft.body.hasSuffix("\n")
                            draft.body += (needsSpace ? " " : "") + entry.token
                            focusedField = .body
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plus")
                                    .font(.system(size: 8.5, weight: .bold))
                                Text(entry.token)
                                    .font(.system(size: 10.5 * scale, weight: .medium, design: .monospaced))
                            }
                            .foregroundStyle(ColorTokens.accent)
                            .padding(.horizontal, 8.5)
                            .frame(height: 24)
                            .background(ColorTokens.accent.opacity(0.11))
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(ColorTokens.accent.opacity(0.24), lineWidth: 0.7))
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help(entry.help)
                        .accessibilityLabel("Insert token \(entry.token)")
                    }
                }
            }

            // Footer: Pin toggle + Pinboard destination picker + Cancel / Save (⌘↩)
            HStack(spacing: 10) {
                Toggle("Pin permanently", isOn: Binding(
                    get: { draft.pinPermanently },
                    set: { draft.pinPermanently = $0 }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11.5 * scale, weight: .medium))

                if !coordinator.pinboards.isEmpty {
                    Menu {
                        Button {
                            draft.destinationPinboardID = nil
                        } label: {
                            if draft.destinationPinboardID == nil {
                                Label("No Pinboard (All Clips)", systemImage: "checkmark")
                            } else {
                                Text("No Pinboard (All Clips)")
                            }
                        }
                        Divider()
                        ForEach(coordinator.pinboards) { board in
                            Button {
                                draft.destinationPinboardID = board.id
                            } label: {
                                if draft.destinationPinboardID == board.id {
                                    Label(board.name, systemImage: "checkmark")
                                } else {
                                    Label(board.name, systemImage: board.symbolName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: selectedPinboard?.symbolName ?? "folder")
                                .font(.system(size: 10.5, weight: .medium))
                            Text(selectedPinboard?.name ?? "No Pinboard")
                                .font(.system(size: 11 * scale, weight: selectedPinboard == nil ? .medium : .semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 7.5, weight: .semibold))
                                .opacity(0.65)
                        }
                        .foregroundStyle(selectedPinboard == nil ? ColorTokens.secondaryText : ColorTokens.accent)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(selectedPinboard == nil ? Color.primary.opacity(0.055) : ColorTokens.accent.opacity(0.12))
                        .clipShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                    .help("Choose which Pinboard stores this snippet")
                    .accessibilityLabel("Destination Pinboard")
                }

                Spacer()

                Button("Cancel") {
                    coordinator.showNewSnippetSheet = false
                }
                .nativeGlassCapsuleButton()
                .controlSize(.small)

                Button {
                    commitSave()
                } label: {
                    HStack(spacing: 4) {
                        Text("Save Snippet")
                        if coordinator.showShortcutHints {
                            Text("⌘↩")
                                .font(.system(size: 10 * scale, weight: .semibold, design: .rounded))
                                .opacity(0.85)
                        }
                    }
                }
                .nativeProminentCapsuleButton()
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSave)
                .help("Save snippet (⌘↩)")
            }
        }
        .padding(18)
        .onAppear {
            draft.reset(pinboardID: coordinator.selectedPinboardID)
            Task { @MainActor in
                await Task.yield()
                focusedField = .title
            }
        }
    }
}
