import AppKit
import Foundation
import CoreModels
import StorageEngine

/// Native macOS auxiliary pasteboard bridges (`NSPasteboard.Name.find` and `NSPasteboard.Name.font`).
extension AppCoordinator {
    /// Writes a clip's text into the macOS system Find Pasteboard (`⌘E` / `⌘G`) without overwriting the main clipboard (`⌘C`).
    public func sendToSystemFindPasteboard(_ item: ClipItem) {
        let text = item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let findPB = NSPasteboard(name: .find)
        findPB.clearContents()
        findPB.setString(text, forType: .string)
        notifyTransientFeedback("Sent to System Find (Press ⌘G in any app)")
    }

    /// Extracts the primary text font/style from a Rich Text clip and writes it to `NSPasteboard.Name.font`
    /// so the user can apply it in Notes, Pages, Mail, or Keynote via `⌥⌘V` (Paste Style).
    public func copyTextStyleToFontPasteboard(_ item: ClipItem) {
        guard item.kind == .richText, let blobRef = item.blobReference, let blobStore else {
            notifyTransientFeedback("No rich text style available")
            return
        }
        let url = blobStore.blobURL(for: blobRef)
        guard let raw = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            notifyTransientFeedback("Could not read rich text style")
            return
        }

        let rtfData: Data?
        if item.payloadUTI == PasteboardRepresentationBundle.uti,
           let bundle = PasteboardRepresentationBundle.decode(from: raw),
           let first = bundle.items.first {
            rtfData = first.representations[NSPasteboard.PasteboardType.rtf.rawValue]
                ?? first.representations[NSPasteboard.PasteboardType.rtfd.rawValue]
        } else if item.payloadUTI == NSPasteboard.PasteboardType.rtf.rawValue
                    || item.payloadUTI == NSPasteboard.PasteboardType.rtfd.rawValue {
            rtfData = raw
        } else {
            rtfData = nil
        }

        guard let rtfData,
              let attrStr = NSAttributedString(rtf: rtfData, documentAttributes: nil)
                ?? NSAttributedString(rtfd: rtfData, documentAttributes: nil),
              attrStr.length > 0 else {
            notifyTransientFeedback("No extractable font style found")
            return
        }

        let attrs = attrStr.attributes(at: 0, effectiveRange: nil)
        let sample = NSAttributedString(string: " ", attributes: attrs)
        if let styleRTF = try? sample.data(
            from: NSRange(location: 0, length: sample.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        ) {
            let fontPB = NSPasteboard(name: .font)
            fontPB.clearContents()
            fontPB.setData(styleRTF, forType: .rtf)
            notifyTransientFeedback("Copied Text Style — Press ⌥⌘V in Notes/Pages")
        } else {
            notifyTransientFeedback("Could not export font style")
        }
    }
}
