import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ContentIntelligence
import CoreModels
import DesignSystem

/// Crisp, 100% offline QR Code popover for instant Mac → Phone transfer (iPhone & Android).
/// Renders a razor-sharp white-framed QR matrix (scannable even in Dark Mode) with byte gauge,
/// one-click PNG copy, and Save PNG export.
struct SendToPhoneQRPopoverView: View {
    let text: String
    let isURL: Bool
    let fontScale: CGFloat

    @State private var didCopyPNG: Bool = false
    @State private var qrImage: NSImage?
    @State private var payloadBytes: Int = 0

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var domainSummary: String? {
        guard isURL,
              let url = URL(string: trimmedText),
              let host = url.host else { return nil }
        return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "qrcode")
                    .font(.system(size: 12 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.accent)
                Text("Send to Phone")
                    .font(.system(size: 13 * fontScale, weight: .semibold))
                    .foregroundStyle(ColorTokens.primaryText)
                Spacer(minLength: 4)
                Text("\(payloadBytes) B")
                    .font(.system(size: 10.5 * fontScale, weight: .medium, design: .monospaced))
                    .foregroundStyle(payloadBytes > QRCodeGenerator.maxPayloadBytes ? ColorTokens.sensitiveWarning : ColorTokens.secondaryText)
            }

            if let qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 196, height: 196)
                    .padding(12)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: Color.black.opacity(0.14), radius: 8, y: 2)
                    .accessibilityLabel("QR Code for instant transfer to phone")

                Text(domainSummary ?? "Scan with iPhone or Android camera — 100% offline.")
                    .font(.system(size: 11 * fontScale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Button(action: copyPNGToClipboard) {
                        Label(didCopyPNG ? "Copied!" : "Copy PNG", systemImage: didCopyPNG ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5 * fontScale, weight: .semibold))
                    }
                    .nativeProminentCapsuleButton()
                    .controlSize(.small)

                    Button(action: savePNGToDisk) {
                        Label("Save…", systemImage: "square.and.arrow.down")
                            .font(.system(size: 11.5 * fontScale, weight: .medium))
                    }
                    .nativeGlassCapsuleButton()
                    .controlSize(.small)
                }
            } else if payloadBytes > QRCodeGenerator.maxPayloadBytes {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(ColorTokens.sensitiveWarning)
                    Text("Text too large for QR Code")
                        .font(.system(size: 12.5 * fontScale, weight: .semibold))
                        .foregroundStyle(ColorTokens.primaryText)
                    Text("Payload is \(payloadBytes) bytes (QR maximum is \(QRCodeGenerator.maxPayloadBytes) bytes).")
                        .font(.system(size: 11 * fontScale))
                        .foregroundStyle(ColorTokens.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 8)
            } else {
                Text("Nothing to encode.")
                    .font(.system(size: 11.5 * fontScale))
                    .foregroundStyle(ColorTokens.secondaryText)
                    .padding(.vertical, 24)
            }
        }
        .padding(14)
        .frame(width: 248)
        .task(id: trimmedText) {
            let source = trimmedText
            payloadBytes = source.data(using: .utf8)?.count ?? 0
            guard !source.isEmpty, payloadBytes <= QRCodeGenerator.maxPayloadBytes else {
                qrImage = nil
                return
            }
            qrImage = QRCodeGenerator.generateNSImage(from: source, dimension: 512)
        }
    }

    private func copyPNGToClipboard() {
        guard let pngData = QRCodeGenerator.generatePNGData(from: trimmedText, dimension: 512) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)
        didCopyPNG = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_200))
            didCopyPNG = false
        }
    }

    private func savePNGToDisk() {
        guard let pngData = QRCodeGenerator.generatePNGData(from: trimmedText, dimension: 768) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "PasteArc-QR.png"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            try? pngData.write(to: url, options: .atomic)
        }
    }
}
