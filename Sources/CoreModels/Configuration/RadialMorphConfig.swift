import Foundation

/// Sensitivity presets for the cursor Shake-to-Morph gesture during drag-and-drop.
public enum RadialShakeSensitivity: String, CaseIterable, Codable, Identifiable, Sendable {
    case low
    case balanced
    case high

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .low: "Low (Deliberate)"
        case .balanced: "Balanced"
        case .high: "High (Quick Flick)"
        }
    }

    /// Minimum horizontal/diagonal travel (pt) per half-oscillation to count as a shake reversal.
    public var minSwingPoints: Double {
        switch self {
        case .low: 38.0
        case .balanced: 26.0
        case .high: 18.0
        }
    }

    /// Number of rapid direction reversals required within the time window.
    public var requiredReversals: Int {
        switch self {
        case .low: 4
        case .balanced: 3
        case .high: 2
        }
    }

    /// Rolling window duration (seconds) in which reversals must occur.
    public var windowSeconds: Double {
        switch self {
        case .low: 0.55
        case .balanced: 0.46
        case .high: 0.38
        }
    }
}

/// Accent token for each Radial Morph slice, resolved to native macOS system colors in the UI layer.
public enum RadialSliceTint: String, Codable, Sendable {
    case blue
    case indigo
    case purple
    case pink
    case orange
    case teal
    case green
    case red
}

/// Fine-grained sub-type classification for `.file` clips so the Shake Wheel only surfaces
/// actions that are genuinely meaningful for the dragged file(s).
public enum RadialFileSubType: Equatable, Sendable {
    case documentText
    case spreadsheetTabular
    case pdf
    case pdfBatch
    case video
    case audio
    case archive
    case imageSingle
    case imageBatch
    case citationSingle
    case citationBatch
    case folder
    case generic

    private static let textDocExtensions: Set<String> = [
        "txt", "md", "markdown", "rtf", "rtfd", "docx", "doc", "odt",
        "html", "htm", "xml", "svg", "yaml", "yml", "json", "log",
        "swift", "py", "js", "ts", "tsx", "jsx", "css", "scss", "sql", "sh", "zsh", "c", "cpp", "h", "java", "go", "rs", "rb", "php"
    ]
    private static let tabularExtensions: Set<String> = ["csv", "tsv", "xlsx"]
    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv"]
    private static let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "flac", "ogg", "aiff"]
    private static let archiveExtensions: Set<String> = ["zip", "tar", "tgz", "tbz2", "txz"]
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "avif", "webp", "tiff", "tif", "gif", "bmp"]

    /// Whether extracting readable text or converting content to Markdown is supported for this sub-type.
    public var supportsTextExtraction: Bool {
        switch self {
        case .documentText, .spreadsheetTabular, .pdf: true
        case .pdfBatch, .video, .audio, .archive, .imageSingle, .imageBatch, .citationSingle, .citationBatch, .folder, .generic: false
        }
    }

    public static func classify(fileURLStrings: [String]) -> RadialFileSubType {
        let urls = fileURLStrings.compactMap { URL(string: $0) }
        guard !urls.isEmpty else { return .generic }

        if urls.count > 1 {
            let allImages = urls.allSatisfy { imageExtensions.contains($0.pathExtension.lowercased()) }
            if allImages { return .imageBatch }
            let allPDFs = urls.allSatisfy { $0.pathExtension.lowercased() == "pdf" }
            if allPDFs { return .pdfBatch }
            let allCitations = urls.allSatisfy { CitationFormatDetector.isCitationFile($0) }
            if allCitations { return .citationBatch }
            let allTextLike = urls.allSatisfy { ext in
                let e = ext.pathExtension.lowercased()
                return textDocExtensions.contains(e) || tabularExtensions.contains(e) || e == "pdf"
            }
            return allTextLike ? .documentText : .generic
        }

        let url = urls[0]
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            if url.pathExtension.lowercased() == "rtfd" {
                return .documentText
            }
            return .folder
        }

        let ext = url.pathExtension.lowercased()
        let lowerName = url.lastPathComponent.lowercased()
        if ext == "pdf" { return .pdf }
        if CitationFormatDetector.isCitationFile(url) { return .citationSingle }
        if tabularExtensions.contains(ext) { return .spreadsheetTabular }
        if textDocExtensions.contains(ext) { return .documentText }
        if videoExtensions.contains(ext) { return .video }
        if audioExtensions.contains(ext) { return .audio }
        if archiveExtensions.contains(ext)
            || lowerName.hasSuffix(".tar.gz")
            || lowerName.hasSuffix(".tar.bz2")
            || lowerName.hasSuffix(".tar.xz") {
            return .archive
        }
        if imageExtensions.contains(ext) { return .imageSingle }
        return .generic
    }
}

/// Top-level customizable Shake Wheel categories (9 focused, non-overlapping workflows).
/// Preserves rawValue parity with `ClipContentKind` for the original 6 categories so existing
/// user configurations migrate with zero data loss, while elevating `PDF & Docs`, `Video & Audio`,
/// and `Citations` into first-class customizable wheels.
public enum RadialWheelCategory: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case image
    case plainText
    case url
    case code
    case color
    case pdfDocs
    case media
    case citation
    case file

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .image: "Image"
        case .plainText: "Text"
        case .url: "URL"
        case .code: "Code"
        case .color: "Color"
        case .pdfDocs: "PDF & Docs"
        case .media: "Video & Audio"
        case .citation: "Citations"
        case .file: "File"
        }
    }

    /// Compact label for narrow tab bars when needed.
    public var compactLabel: String {
        switch self {
        case .pdfDocs: "PDF & Docs"
        case .media: "Media"
        case .citation: "Citations"
        default: displayName
        }
    }

    public var symbolName: String {
        switch self {
        case .image: "photo"
        case .plainText: "doc.text"
        case .url: "link"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .color: "paintpalette"
        case .pdfDocs: "doc.richtext"
        case .media: "film.stack"
        case .citation: "books.vertical"
        case .file: "folder"
        }
    }

    /// Resolves the canonical Shake Wheel category for any `ClipContentKind`.
    public static func from(kind: ClipContentKind) -> RadialWheelCategory {
        switch kind {
        case .image: .image
        case .plainText, .richText: .plainText
        case .url: .url
        case .code: .code
        case .color: .color
        case .file: .file
        }
    }

    /// Resolves the exact Shake Wheel category for a runtime `ClipItem`
    /// (elevating single images, PDFs/Docs, Video/Audio, and Citation files or copied citation blocks).
    public static func from(item: ClipItem) -> RadialWheelCategory {
        if item.kind != .file {
            if (item.kind == .plainText || item.kind == .richText || item.kind == .code),
               CitationFormatDetector.looksLikeCitationClipboardText(item.plainTextPreview) {
                return .citation
            }
            return from(kind: item.kind)
        }
        switch RadialFileSubType.classify(fileURLStrings: item.fileURLStrings) {
        case .imageSingle:
            return .image
        case .pdf, .pdfBatch, .documentText:
            return .pdfDocs
        case .video, .audio:
            return .media
        case .citationSingle, .citationBatch:
            return .citation
        case .spreadsheetTabular, .archive, .imageBatch, .folder, .generic:
            return .file
        }
    }

    /// Base `ClipContentKind` used for sample previews or fallback mapping.
    public var baseClipKind: ClipContentKind {
        switch self {
        case .image: .image
        case .plainText: .plainText
        case .url: .url
        case .code: .code
        case .color: .color
        case .pdfDocs, .media, .citation, .file: .file
        }
    }
}

/// Complete pragmatic catalog of real-world actions available on the Shake-to-Morph Radial Wheel.
public enum RadialMorphAction: String, CaseIterable, Codable, Identifiable, Sendable {
    // Image Actions
    case imageResize50
    case imageResize25
    case imageCompressJPEG
    case imageConvertPNG
    case imageConvertAVIF
    case imageConvertHEIC
    case imageConvertTIFF
    case imageExportPDF
    case imageSquareCrop
    case imageCopyOCR
    case imageRemoveBackground
    case imageScanQR
    case imageExtractPalette
    case imageCopyBase64
    case imageSaveAs

    // URL Actions
    case urlStripTrackers
    case urlMarkdownLink
    case urlHTMLLink
    case urlDecode
    case urlCopyQueryParams
    case urlOpenBrowser
    case urlCopyDomain

    // Code Actions
    case codeFormatJSON
    case codeMinifyJSON
    case codeFormatSQL
    case codeMarkdownFence
    case codeBase64Encode
    case codeBase64Decode
    case codeEscapeString
    case codeStripComments

    // Color Actions
    case colorHEX
    case colorOKLCH
    case colorRGB
    case colorHSL
    case colorSwiftUI
    case colorCSS
    case colorTailwind

    // Text & Rich Text Actions
    case textPlain
    case textUppercase
    case textLowercase
    case textTitleCase
    case textTrimWhitespace
    case textSingleLine
    case textBulletList
    case textSortLines
    case textRedactPII
    case textCSVToMarkdown
    case textWordCount
    case textFixSpelling
    case textSaveAsMarkdown
    case textSaveAsTxt

    // File, PDF & Docs, and Video & Audio Actions
    case fileCopyPath
    case fileCopyQuotedPath
    case fileCopyName
    case fileCopyParentFolder
    case fileCopyFileURL
    case fileCopyFileSize
    case fileCopySHA256
    case fileCopyFolderTree
    case fileExtractText
    case fileOCRPDF
    case filePDFExtractDOI
    case fileCompressPDF
    case filePDFToPNG
    case fileConvertToMarkdown
    case fileConvertToDOCX
    case fileConvertToHTML
    case fileConvertToJSON
    case fileConvertXLSXToCSV
    case fileCompressZIP
    case fileUnzipArchive
    case fileCombineToPDF
    case fileVideoExtractAudio
    case fileVideoThumbnail
    case fileVideoCompress
    case fileVideoMute
    case fileAudioConvertM4A
    case fileAudioConvertWAV
    case fileAudioInfo
    case fileRevealFinder
    case fileOpenDefaultApp

    // Citation & Reference Actions (100% Offline Academic Engine)
    case citationAPA
    case citationVancouver
    case citationAMA
    case citationIEEE
    case citationHarvard
    case citationChicago
    case citationInText
    case citationPandocKey
    case citationToRIS
    case citationToBibTeX
    case citationToEndNoteXML
    case citationToCSLJSON
    case citationToENW
    case citationReadingNoteMD
    case citationToCSV
    case citationMarkdownTable
    case citationCopyDOIs
    case citationExtractAbstracts
    case citationAuditStats
    case citationOpenArticle
    case citationOpenPDF
    case citationSearchScholar
    case citationMergeRIS
    case citationMergeBibTeX
    case citationMergeCSV
    case citationPRISMAReport

    // Universal Actions (usable on any content type)
    case universalMakeQR
    case universalPinToAir
    case universalPin
    case universalQueue

    public var id: String { rawValue }

    /// Canonical lowercase file extensions produced by pure format-conversion actions.
    /// Used by `RadialActionCapabilityResolver` to block no-op self-conversions
    /// (e.g., converting `.png` → PNG or `.md` → `.md`).
    /// Intentionally empty for lossy re-encoding (`imageCompressJPEG` re-compresses JPEGs to 70%),
    /// multi-file merges (`citationMerge*` deduplicate batches), and non-conversion actions.
    public var targetFileExtensions: Set<String> {
        switch self {
        case .imageConvertPNG: ["png"]
        case .imageConvertAVIF: ["avif"]
        case .imageConvertHEIC: ["heic", "heif"]
        case .imageConvertTIFF: ["tiff", "tif"]
        case .fileConvertToMarkdown: ["md", "markdown"]
        case .fileConvertToDOCX: ["docx"]
        case .fileConvertToHTML: ["html", "htm"]
        case .fileAudioConvertM4A: ["m4a"]
        case .fileAudioConvertWAV: ["wav"]
        case .citationToRIS: ["ris"]
        case .citationToBibTeX: ["bib", "bibtex"]
        case .citationToEndNoteXML: ["xml"]
        case .citationToCSLJSON: ["csljson", "json"]
        case .citationToENW: ["enw"]
        default: []
        }
    }

    /// True when executing this action writes a transformed payload onto `NSPasteboard.general`
    /// that should auto-paste on drop. False for pure side-effect actions (open, reveal, save dialog, pin, queue, stats).
    public var producesClipboardPayload: Bool {
        switch self {
        case .imageSaveAs, .urlOpenBrowser, .textWordCount,
             .fileRevealFinder, .fileOpenDefaultApp,
             .citationOpenArticle, .citationOpenPDF, .citationSearchScholar,
             .universalPinToAir, .universalPin, .universalQueue:
            false
        default:
            true
        }
    }

    /// Compact label displayed directly on the rounded radial slice.
    public var shortLabel: String {
        switch self {
        case .imageResize50: "50% Size"
        case .imageResize25: "25% Size"
        case .imageCompressJPEG: "JPEG 70%"
        case .imageConvertPNG: "PNG"
        case .imageConvertAVIF: "AVIF"
        case .imageConvertHEIC: "HEIC"
        case .imageConvertTIFF: "TIFF"
        case .imageExportPDF: "To PDF"
        case .imageSquareCrop: "Crop 1:1"
        case .imageCopyOCR: "OCR Text"
        case .imageRemoveBackground: "Remove BG"
        case .imageScanQR: "Scan QR"
        case .imageExtractPalette: "Palette"
        case .imageCopyBase64: "Base64 URI"
        case .imageSaveAs: "Save As…"
        case .urlStripTrackers: "Clean URL"
        case .urlMarkdownLink: "MD Link"
        case .urlHTMLLink: "HTML <a>"
        case .urlDecode: "Decode URL"
        case .urlCopyQueryParams: "Query JSON"
        case .urlOpenBrowser: "Open"
        case .urlCopyDomain: "Domain"
        case .codeFormatJSON: "Format JSON"
        case .codeMinifyJSON: "Minify"
        case .codeFormatSQL: "Format SQL"
        case .codeMarkdownFence: "MD Fence"
        case .codeBase64Encode: "Base64 Enc"
        case .codeBase64Decode: "Base64 Dec"
        case .codeEscapeString: "Escape Str"
        case .codeStripComments: "No Comments"
        case .colorHEX: "HEX"
        case .colorOKLCH: "OKLCH"
        case .colorRGB: "RGB"
        case .colorHSL: "HSL"
        case .colorSwiftUI: "SwiftUI"
        case .colorCSS: "CSS Var"
        case .colorTailwind: "Tailwind"
        case .textPlain: "Plain Text"
        case .textUppercase: "UPPER"
        case .textLowercase: "lower"
        case .textTitleCase: "Title Case"
        case .textTrimWhitespace: "Trim"
        case .textSingleLine: "Single Line"
        case .textBulletList: "Bullets"
        case .textSortLines: "Sort Lines"
        case .textRedactPII: "Redact PII"
        case .textCSVToMarkdown: "CSV → MD"
        case .textWordCount: "Stats"
        case .textFixSpelling: "Fix Spelling"
        case .textSaveAsMarkdown: "To .md File"
        case .textSaveAsTxt: "To .txt File"
        case .fileCopyPath: "Copy Path"
        case .fileCopyQuotedPath: "Shell Path"
        case .fileCopyName: "Filename"
        case .fileCopyParentFolder: "Folder Path"
        case .fileCopyFileURL: "file:// URL"
        case .fileCopyFileSize: "File Info"
        case .fileCopySHA256: "SHA-256"
        case .fileCopyFolderTree: "Folder Tree"
        case .fileExtractText: "Read Text"
        case .fileOCRPDF: "OCR PDF"
        case .filePDFExtractDOI: "Extract DOI"
        case .fileCompressPDF: "Compress PDF"
        case .filePDFToPNG: "PDF → PNG"
        case .fileConvertToMarkdown: "To .md File"
        case .fileConvertToDOCX: "To .docx"
        case .fileConvertToHTML: "To .html"
        case .fileConvertToJSON: "To .json"
        case .fileConvertXLSXToCSV: "To .csv"
        case .fileCompressZIP: "Zip Archive"
        case .fileUnzipArchive: "Unzip"
        case .fileCombineToPDF: "Combine PDF"
        case .fileVideoExtractAudio: "Extract Audio"
        case .fileVideoThumbnail: "Video Frame"
        case .fileVideoCompress: "Compress 720p"
        case .fileVideoMute: "Mute Video"
        case .fileAudioConvertM4A: "To .m4a"
        case .fileAudioConvertWAV: "To .wav"
        case .fileAudioInfo: "Audio Info"
        case .fileRevealFinder: "Finder"
        case .fileOpenDefaultApp: "Open File"
        case .citationAPA: "APA 7th"
        case .citationVancouver: "Vancouver"
        case .citationAMA: "AMA 11th"
        case .citationIEEE: "IEEE"
        case .citationHarvard: "Harvard"
        case .citationChicago: "Chicago"
        case .citationInText: "In-Text"
        case .citationPandocKey: "Pandoc Key"
        case .citationToRIS: "To .ris"
        case .citationToBibTeX: "To .bib"
        case .citationToEndNoteXML: "EndNote XML"
        case .citationToCSLJSON: "CSL-JSON"
        case .citationToENW: "To .enw"
        case .citationReadingNoteMD: "Reading Note"
        case .citationToCSV: "To .csv"
        case .citationMarkdownTable: "MD Table"
        case .citationCopyDOIs: "Copy DOIs"
        case .citationExtractAbstracts: "Abstracts"
        case .citationAuditStats: "Audit Stats"
        case .citationOpenArticle: "Open Article"
        case .citationOpenPDF: "Open PDF"
        case .citationSearchScholar: "Scholar"
        case .citationMergeRIS: "Merge → .ris"
        case .citationMergeBibTeX: "Merge → .bib"
        case .citationMergeCSV: "Merge → .csv"
        case .citationPRISMAReport: "PRISMA Stats"
        case .universalMakeQR: "Make QR"
        case .universalPinToAir: "Pin to Air"
        case .universalPin: "Pin Clip"
        case .universalQueue: "Queue"
        }
    }

    /// Descriptive label shown in Settings and center hub subtitle.
    public var detailTitle: String {
        switch self {
        case .imageResize50: "Resize Image to 50%"
        case .imageResize25: "Resize Image to 25%"
        case .imageCompressJPEG: "Compress as JPEG (70%)"
        case .imageConvertPNG: "Convert Image to PNG"
        case .imageConvertAVIF: "Convert Image to AVIF (Web)"
        case .imageConvertHEIC: "Convert Image to HEIC"
        case .imageConvertTIFF: "Convert Image to TIFF"
        case .imageExportPDF: "Export Image as PDF File"
        case .imageSquareCrop: "Center-Crop 1:1 Square"
        case .imageCopyOCR: "Copy Extracted OCR Text"
        case .imageRemoveBackground: "Remove Background (Transparent PNG)"
        case .imageScanQR: "Extract QR Code / Barcode Payload"
        case .imageExtractPalette: "Copy Dominant Color Palette"
        case .imageCopyBase64: "Copy as Base64 Data URI"
        case .imageSaveAs: "Save Image to Disk…"
        case .urlStripTrackers: "Strip URL Tracking Params"
        case .urlMarkdownLink: "Copy as Markdown Link"
        case .urlHTMLLink: "Copy as HTML Anchor Tag"
        case .urlDecode: "Decode Percent-Encoded URL"
        case .urlCopyQueryParams: "Extract Query Params as JSON"
        case .urlOpenBrowser: "Open Link in Browser"
        case .urlCopyDomain: "Copy Domain Hostname Only"
        case .codeFormatJSON: "Pretty-Print JSON"
        case .codeMinifyJSON: "Minify JSON"
        case .codeFormatSQL: "Format SQL Query"
        case .codeMarkdownFence: "Wrap in Language-Tagged Code Block"
        case .codeBase64Encode: "Encode Text as Base64"
        case .codeBase64Decode: "Decode Base64 to UTF-8"
        case .codeEscapeString: "Escape as JSON String Literal"
        case .codeStripComments: "Strip Code Comments"
        case .colorHEX: "Copy Color as HEX"
        case .colorOKLCH: "Copy Color as OKLCH"
        case .colorRGB: "Copy Color as RGB"
        case .colorHSL: "Copy Color as HSL"
        case .colorSwiftUI: "Copy SwiftUI Color(…)"
        case .colorCSS: "Copy CSS Variable"
        case .colorTailwind: "Copy Tailwind Arbitrary Class"
        case .textPlain: "Strip Formatting (Plain Text)"
        case .textUppercase: "Convert to UPPERCASE"
        case .textLowercase: "Convert to lowercase"
        case .textTitleCase: "Convert to Title Case"
        case .textTrimWhitespace: "Trim Extra Whitespace"
        case .textSingleLine: "Join Lines into Single Line"
        case .textBulletList: "Convert Lines to Markdown Bullets"
        case .textSortLines: "Sort & Deduplicate Lines"
        case .textRedactPII: "Redact Emails, Phones & Cards"
        case .textCSVToMarkdown: "Convert CSV to Markdown Table"
        case .textWordCount: "Show Word, Character & Line Count"
        case .textFixSpelling: "Fix Spelling Offline (macOS Spell Checker)"
        case .textSaveAsMarkdown: "Morph Text into a Drop-Ready .md File"
        case .textSaveAsTxt: "Morph Text into a Drop-Ready .txt File"
        case .fileCopyPath: "Copy Full POSIX Path"
        case .fileCopyQuotedPath: "Copy Shell-Escaped Terminal Path"
        case .fileCopyName: "Copy Filename Only"
        case .fileCopyParentFolder: "Copy Parent Folder Path"
        case .fileCopyFileURL: "Copy file:// URI"
        case .fileCopyFileSize: "Copy Filename, Size & Kind"
        case .fileCopySHA256: "Copy SHA-256 Checksum Hash"
        case .fileCopyFolderTree: "Copy Folder Structure Tree (Markdown)"
        case .fileExtractText: "Extract Readable Text from Document / PDF / XLSX"
        case .fileOCRPDF: "Extract Text from Scanned PDF (Vision OCR)"
        case .filePDFExtractDOI: "Extract Article DOI / PMID from PDF"
        case .fileCompressPDF: "Compress PDF File Size Offline"
        case .filePDFToPNG: "Export PDF Pages as PNG Images"
        case .fileConvertToMarkdown: "Convert Document / CSV / XLSX to .md File"
        case .fileConvertToDOCX: "Convert Document to Word (.docx)"
        case .fileConvertToHTML: "Convert Document to Web Page (.html)"
        case .fileConvertToJSON: "Convert CSV / TSV / XLSX to JSON File"
        case .fileConvertXLSXToCSV: "Convert Excel (.xlsx) to CSV File"
        case .fileCompressZIP: "Compress File(s) or Folder to .zip"
        case .fileUnzipArchive: "Extract ZIP Archive to Folder"
        case .fileCombineToPDF: "Merge Images or PDFs into a Single PDF"
        case .fileVideoExtractAudio: "Extract Audio Track (.m4a) from Video"
        case .fileVideoThumbnail: "Extract Poster Frame (PNG) from Video"
        case .fileVideoCompress: "Compress Video to 720p (.mp4)"
        case .fileVideoMute: "Strip Audio Track from Video (.mp4)"
        case .fileAudioConvertM4A: "Convert Audio to AAC (.m4a)"
        case .fileAudioConvertWAV: "Convert Audio to WAV (.wav)"
        case .fileAudioInfo: "Copy Audio Duration, Format & Size"
        case .fileRevealFinder: "Reveal File in Finder"
        case .fileOpenDefaultApp: "Open File with Default App"
        case .citationAPA: "Copy Formatted Citation (APA 7th)"
        case .citationVancouver: "Copy Formatted Citation (Vancouver / ICMJE)"
        case .citationAMA: "Copy Formatted Citation (AMA 11th)"
        case .citationIEEE: "Copy Formatted Citation (IEEE)"
        case .citationHarvard: "Copy Formatted Citation (Harvard)"
        case .citationChicago: "Copy Formatted Citation (Chicago)"
        case .citationInText: "Copy In-Text Citation (Author, Year)"
        case .citationPandocKey: "Copy Pandoc / Quarto CiteKey [@key]"
        case .citationToRIS: "Convert References to RIS (.ris)"
        case .citationToBibTeX: "Convert References to BibTeX (.bib)"
        case .citationToEndNoteXML: "Convert References to EndNote XML (.xml)"
        case .citationToCSLJSON: "Convert References to CSL-JSON (.csljson)"
        case .citationToENW: "Convert References to EndNote Tagged (.enw)"
        case .citationReadingNoteMD: "Generate Obsidian / Markdown Reading Note (.md)"
        case .citationToCSV: "Export Screening Table to Excel CSV (.csv)"
        case .citationMarkdownTable: "Copy References as Markdown Table"
        case .citationCopyDOIs: "Copy Article DOI / PubMed Links"
        case .citationExtractAbstracts: "Copy Titles & Abstracts (Markdown)"
        case .citationAuditStats: "Copy Citation Quality & Completeness Audit"
        case .citationOpenArticle: "Open Article in Browser (DOI / PubMed)"
        case .citationOpenPDF: "Open Free PDF in Browser (PMC / arXiv)"
        case .citationSearchScholar: "Search Article in Google Scholar"
        case .citationMergeRIS: "PRISMA Merge & Deduplicate to .ris"
        case .citationMergeBibTeX: "PRISMA Merge & Deduplicate to .bib"
        case .citationMergeCSV: "PRISMA Merge & Deduplicate to .csv"
        case .citationPRISMAReport: "Copy PRISMA Deduplication Summary"
        case .universalMakeQR: "Generate Offline QR Code (PNG)"
        case .universalPinToAir: "Float Clip Always-on-Top (Pin to Air)"
        case .universalPin: "Pin / Unpin Permanently"
        case .universalQueue: "Add to Paste Sequence"
        }
    }

    public var symbolName: String {
        switch self {
        case .imageResize50: "arrow.down.right.and.arrow.up.left"
        case .imageResize25: "rectangle.compress.vertical"
        case .imageCompressJPEG: "gauge.with.dots.needle.33percent"
        case .imageConvertPNG: "photo.badge.arrow.down"
        case .imageConvertAVIF: "globe.badge.chevron.backward"
        case .imageConvertHEIC: "sparkles.rectangle.stack"
        case .imageConvertTIFF: "doc.richtext"
        case .imageExportPDF: "doc.richtext.fill"
        case .imageSquareCrop: "crop"
        case .imageCopyOCR: "text.viewfinder"
        case .imageRemoveBackground: "person.and.background.dotted"
        case .imageScanQR: "qrcode.viewfinder"
        case .imageExtractPalette: "paintpalette.fill"
        case .imageCopyBase64: "chevron.left.forwardslash.chevron.right"
        case .imageSaveAs: "square.and.arrow.down"
        case .urlStripTrackers: "sparkles"
        case .urlMarkdownLink: "link.badge.plus"
        case .urlHTMLLink: "chevron.left.slash.chevron.right"
        case .urlDecode: "character.book.closed"
        case .urlCopyQueryParams: "curlybraces"
        case .urlOpenBrowser: "safari.fill"
        case .urlCopyDomain: "globe"
        case .codeFormatJSON: "curlybraces"
        case .codeMinifyJSON: "arrow.right.and.line.vertical.and.arrow.left"
        case .codeFormatSQL: "cylinder.split.1x2"
        case .codeMarkdownFence: "chevron.left.forwardslash.chevron.right"
        case .codeBase64Encode: "lock.doc"
        case .codeBase64Decode: "lock.open.display"
        case .codeEscapeString: "text.quote"
        case .codeStripComments: "eraser.line.dashed"
        case .colorHEX: "number"
        case .colorOKLCH: "circle.lefthalf.filled"
        case .colorRGB: "paintpalette"
        case .colorHSL: "dial.medium"
        case .colorSwiftUI: "swift"
        case .colorCSS: "curlybraces.square"
        case .colorTailwind: "wind"
        case .textPlain: "text.alignleft"
        case .textUppercase: "textformat.size.larger"
        case .textLowercase: "textformat.size.smaller"
        case .textTitleCase: "textformat"
        case .textTrimWhitespace: "scissors"
        case .textSingleLine: "text.justify"
        case .textBulletList: "list.bullet"
        case .textSortLines: "arrow.up.arrow.down"
        case .textRedactPII: "eye.slash.fill"
        case .textCSVToMarkdown: "tablecells"
        case .textWordCount: "number.square"
        case .textFixSpelling: "textformat.abc.dottedunderline"
        case .textSaveAsMarkdown: "doc.text.fill"
        case .textSaveAsTxt: "doc.plaintext"
        case .fileCopyPath: "folder"
        case .fileCopyQuotedPath: "terminal"
        case .fileCopyName: "doc.text"
        case .fileCopyParentFolder: "folder.badge.gearshape"
        case .fileCopyFileURL: "link"
        case .fileCopyFileSize: "info.circle"
        case .fileCopySHA256: "checkmark.shield"
        case .fileCopyFolderTree: "list.bullet.indent"
        case .fileExtractText: "doc.text.magnifyingglass"
        case .fileOCRPDF: "text.viewfinder"
        case .filePDFExtractDOI: "link.badge.plus"
        case .fileCompressPDF: "arrow.down.right.and.arrow.up.left"
        case .filePDFToPNG: "photo.on.rectangle.angled"
        case .fileConvertToMarkdown: "doc.badge.arrow.up"
        case .fileConvertToDOCX: "doc.badge.gearshape"
        case .fileConvertToHTML: "chevron.left.slash.chevron.right"
        case .fileConvertToJSON: "curlybraces"
        case .fileConvertXLSXToCSV: "tablecells"
        case .fileCompressZIP: "doc.zipper"
        case .fileUnzipArchive: "archivebox.fill"
        case .fileCombineToPDF: "doc.on.doc.fill"
        case .fileVideoExtractAudio: "waveform"
        case .fileVideoThumbnail: "film.fill"
        case .fileVideoCompress: "arrow.down.right.and.arrow.up.left"
        case .fileVideoMute: "speaker.slash.fill"
        case .fileAudioConvertM4A: "music.note"
        case .fileAudioConvertWAV: "waveform.path"
        case .fileAudioInfo: "info.circle"
        case .fileRevealFinder: "magnifyingglass.circle"
        case .fileOpenDefaultApp: "arrow.up.forward.app"
        case .citationAPA, .citationVancouver, .citationAMA, .citationIEEE,
             .citationHarvard, .citationChicago, .citationInText, .citationPandocKey:
            "quote.opening"
        case .citationToRIS, .citationToBibTeX, .citationToEndNoteXML, .citationToCSLJSON, .citationToENW:
            "arrow.triangle.2.circlepath.doc.on.clipboard"
        case .citationReadingNoteMD: "note.text.badge.plus"
        case .citationToCSV, .citationMarkdownTable: "tablecells"
        case .citationCopyDOIs: "link"
        case .citationExtractAbstracts: "text.alignleft"
        case .citationAuditStats: "checklist"
        case .citationOpenArticle: "safari.fill"
        case .citationOpenPDF: "doc.richtext.fill"
        case .citationSearchScholar: "graduationcap.fill"
        case .citationMergeRIS, .citationMergeBibTeX, .citationMergeCSV: "doc.on.doc.fill"
        case .citationPRISMAReport: "chart.bar.doc.horizontal"
        case .universalMakeQR: "qrcode"
        case .universalPinToAir: "rectangle.on.rectangle.angled"
        case .universalPin: "pin.fill"
        case .universalQueue: "text.line.first.and.arrowtriangle.forward"
        }
    }

    public var tint: RadialSliceTint {
        switch self {
        case .imageResize50, .imageResize25, .urlOpenBrowser, .codeFormatJSON, .codeEscapeString,
             .textUppercase, .fileCopyQuotedPath, .universalMakeQR, .fileCompressZIP, .fileUnzipArchive,
             .fileCompressPDF, .fileVideoCompress, .fileConvertToJSON,
             .citationAPA, .citationOpenArticle, .citationMergeRIS:
            .indigo
        case .imageCompressJPEG, .colorRGB, .textTrimWhitespace, .textSingleLine, .fileCopyPath,
             .urlCopyQueryParams, .fileConvertToHTML, .fileCopyFolderTree,
             .citationToBibTeX, .citationToENW, .citationAMA:
            .orange
        case .imageConvertPNG, .imageSaveAs, .urlMarkdownLink, .codeMarkdownFence, .colorHEX,
             .textPlain, .fileCopyName, .fileOpenDefaultApp, .universalPinToAir, .universalPin, .textSaveAsTxt,
             .fileConvertToDOCX, .filePDFToPNG, .fileAudioConvertWAV,
             .citationToRIS, .citationIEEE, .citationSearchScholar, .citationMergeBibTeX:
            .blue
        case .imageConvertHEIC, .imageRemoveBackground, .imageCopyBase64, .urlCopyDomain, .codeMinifyJSON,
             .codeBase64Encode, .colorOKLCH, .textTitleCase, .textSortLines, .fileCopyParentFolder,
             .universalQueue, .fileVideoExtractAudio, .fileAudioConvertM4A,
             .citationToEndNoteXML, .citationReadingNoteMD, .citationHarvard, .citationPandocKey, .citationPRISMAReport:
            .purple
        case .imageConvertAVIF, .imageConvertTIFF, .imageScanQR, .urlStripTrackers, .urlDecode,
             .codeFormatSQL, .codeBase64Decode, .colorCSS, .colorTailwind, .textLowercase,
             .textBulletList, .fileRevealFinder, .fileCopyFileURL, .textSaveAsMarkdown,
             .fileConvertToMarkdown, .fileConvertXLSXToCSV,
             .citationVancouver, .citationToCSLJSON, .citationToCSV, .citationMarkdownTable, .citationCopyDOIs, .filePDFExtractDOI:
            .teal
        case .imageSquareCrop, .imageExtractPalette, .colorSwiftUI, .colorHSL, .urlHTMLLink,
             .fileVideoThumbnail, .fileOCRPDF,
             .citationOpenPDF, .citationChicago, .citationExtractAbstracts:
            .pink
        case .imageCopyOCR, .textCSVToMarkdown, .textWordCount, .textFixSpelling, .fileCopyFileSize,
             .fileExtractText, .fileAudioInfo, .fileCopySHA256,
             .citationInText, .citationAuditStats, .citationMergeCSV:
            .green
        case .textRedactPII, .codeStripComments, .imageExportPDF, .fileCombineToPDF, .fileVideoMute:
            .red
        }
    }

    /// Clean, strictly semantic Level-2 sub-menu variants fanned out when hovering a parent slice.
    /// Zero unrelated cross-domain nesting and zero duplicate fans across sibling actions.
    public func subActions(for category: RadialWheelCategory?) -> [RadialMorphAction] {
        switch self {
        // Image — strictly separated into Geometry, Format, Vision Read, and Export
        case .imageResize50:
            return [.imageResize50, .imageResize25, .imageSquareCrop]
        case .imageConvertPNG:
            return [.imageConvertPNG, .imageCompressJPEG, .imageConvertAVIF, .imageConvertHEIC, .imageConvertTIFF]
        case .imageCopyOCR:
            return [.imageCopyOCR, .imageScanQR]
        case .imageSaveAs:
            return [.imageSaveAs, .imageExportPDF, .imageCopyBase64]

        // URL — strictly separated into Clean, Markup, and Inspect
        case .urlStripTrackers:
            return [.urlStripTrackers, .urlDecode]
        case .urlMarkdownLink:
            return [.urlMarkdownLink, .urlHTMLLink]
        case .urlCopyDomain:
            return [.urlCopyDomain, .urlCopyQueryParams]

        // Code — strictly separated into JSON, Wrap/Export, and Base64
        case .codeFormatJSON:
            return [.codeFormatJSON, .codeMinifyJSON]
        case .codeMarkdownFence:
            return [.codeMarkdownFence, .codeEscapeString, .textSaveAsMarkdown]
        case .codeBase64Encode:
            return [.codeBase64Encode, .codeBase64Decode]

        // Color — Web CSS group
        case .colorCSS:
            return [.colorCSS, .colorTailwind]

        // Text & Rich Text — strictly separated into Case, Clean & Polish, and File/Markdown Export
        case .textTitleCase:
            return [.textTitleCase, .textUppercase, .textLowercase]
        case .textTrimWhitespace:
            if category == .code {
                return [.textTrimWhitespace, .textSingleLine]
            }
            return [.textTrimWhitespace, .textSingleLine, .textFixSpelling, .textBulletList, .textSortLines]
        case .textSaveAsMarkdown:
            return [.textSaveAsMarkdown, .textSaveAsTxt, .textCSVToMarkdown]

        // File, PDF & Docs, and Video & Audio
        case .fileCopyPath:
            return [.fileCopyPath, .fileCopyQuotedPath, .fileCopyName, .fileCopyParentFolder, .fileCopyFileURL]
        case .fileExtractText:
            if category == .pdfDocs {
                return [.fileExtractText, .fileOCRPDF, .filePDFExtractDOI]
            }
            return [.fileExtractText, .fileConvertToMarkdown, .fileConvertToJSON, .fileConvertXLSXToCSV]
        case .fileConvertToMarkdown:
            if category == .pdfDocs {
                return [.fileConvertToMarkdown, .fileConvertToDOCX, .fileConvertToHTML]
            }
            return []
        case .fileCompressPDF:
            return [.fileCompressPDF, .fileCombineToPDF]
        case .fileVideoExtractAudio:
            if category == .media {
                return [.fileVideoExtractAudio, .fileAudioConvertM4A, .fileAudioConvertWAV, .fileAudioInfo]
            }
            return [.fileVideoExtractAudio, .fileVideoThumbnail]
        case .fileRevealFinder:
            return [.fileRevealFinder, .fileCopyFileSize, .fileCopySHA256]

        // Citations — strictly separated into Styles, File Conversion, Data Extraction, Browser Handoff & PRISMA Merge
        case .citationAPA:
            return [.citationAPA, .citationVancouver, .citationAMA, .citationIEEE, .citationInText]
        case .citationToRIS:
            return [.citationToRIS, .citationToBibTeX, .citationToEndNoteXML, .citationToCSLJSON, .citationReadingNoteMD]
        case .citationToCSV:
            return [.citationToCSV, .citationMarkdownTable, .citationCopyDOIs, .citationExtractAbstracts, .citationAuditStats]
        case .citationOpenArticle:
            return [.citationOpenArticle, .citationOpenPDF, .citationSearchScholar]
        case .citationMergeRIS:
            return [.citationMergeRIS, .citationMergeBibTeX, .citationMergeCSV, .citationPRISMAReport]

        default:
            return []
        }
    }

    /// Backward-compatible overload taking `ClipContentKind?`.
    public func subActions(for kind: ClipContentKind?) -> [RadialMorphAction] {
        subActions(for: kind.map(RadialWheelCategory.from(kind:)))
    }

    /// Default (category-agnostic) Level-2 sub-menu variants.
    public var subActions: [RadialMorphAction] {
        subActions(for: Optional<RadialWheelCategory>.none)
    }

    /// Actions applicable to a specific Shake Wheel category (for the Settings & Studio Action Dock).
    public static func catalog(for category: RadialWheelCategory) -> [RadialMorphAction] {
        let specific: [RadialMorphAction]
        switch category {
        case .image:
            specific = [
                .imageResize50, .imageResize25, .imageCompressJPEG,
                .imageConvertPNG, .imageConvertAVIF, .imageConvertHEIC, .imageConvertTIFF,
                .imageExportPDF, .imageSquareCrop, .imageRemoveBackground, .imageCopyOCR,
                .imageScanQR, .imageExtractPalette, .imageCopyBase64, .imageSaveAs
            ]
        case .url:
            specific = [
                .urlStripTrackers, .urlDecode, .urlMarkdownLink, .urlHTMLLink,
                .urlCopyDomain, .urlCopyQueryParams, .urlOpenBrowser, .universalMakeQR, .textPlain
            ]
        case .code:
            specific = [
                .codeFormatJSON, .codeMinifyJSON, .codeFormatSQL, .codeMarkdownFence,
                .codeBase64Encode, .codeBase64Decode, .codeEscapeString, .codeStripComments,
                .textTrimWhitespace, .textSingleLine, .textSaveAsMarkdown, .textSaveAsTxt,
                .textWordCount, .textPlain, .textRedactPII, .universalMakeQR
            ]
        case .color:
            specific = [
                .colorHEX, .colorOKLCH, .colorRGB, .colorHSL,
                .colorSwiftUI, .colorCSS, .colorTailwind
            ]
        case .plainText:
            specific = [
                .textPlain, .textTitleCase, .textUppercase, .textLowercase,
                .textTrimWhitespace, .textSingleLine, .textFixSpelling, .textBulletList,
                .textSortLines, .textSaveAsMarkdown, .textSaveAsTxt, .textCSVToMarkdown,
                .textRedactPII, .textWordCount, .universalMakeQR
            ]
        case .pdfDocs:
            specific = [
                .fileExtractText, .fileOCRPDF, .filePDFExtractDOI, .fileCompressPDF, .filePDFToPNG, .fileCombineToPDF,
                .fileConvertToMarkdown, .fileConvertToDOCX, .fileConvertToHTML,
                .fileCopyPath, .fileCopyQuotedPath, .fileCopyName, .fileCopyParentFolder,
                .fileCopyFileURL, .fileCopyFileSize, .fileCopySHA256,
                .fileCompressZIP, .fileRevealFinder, .fileOpenDefaultApp
            ]
        case .media:
            specific = [
                .fileVideoExtractAudio, .fileVideoThumbnail, .fileVideoCompress, .fileVideoMute,
                .fileAudioConvertM4A, .fileAudioConvertWAV, .fileAudioInfo,
                .fileCopyPath, .fileCopyQuotedPath, .fileCopyName, .fileCopyParentFolder,
                .fileCopyFileURL, .fileCopyFileSize, .fileCopySHA256,
                .fileCompressZIP, .fileRevealFinder, .fileOpenDefaultApp
            ]
        case .citation:
            specific = [
                .citationAPA, .citationVancouver, .citationAMA, .citationIEEE,
                .citationHarvard, .citationChicago, .citationInText, .citationPandocKey,
                .citationToRIS, .citationToBibTeX, .citationToEndNoteXML, .citationToCSLJSON,
                .citationToENW, .citationReadingNoteMD,
                .citationToCSV, .citationMarkdownTable, .citationCopyDOIs,
                .citationExtractAbstracts, .citationAuditStats,
                .citationOpenArticle, .citationOpenPDF, .citationSearchScholar,
                .citationMergeRIS, .citationMergeBibTeX, .citationMergeCSV, .citationPRISMAReport,
                .fileCopyPath, .fileCopyQuotedPath, .fileCopyName, .fileCopyParentFolder,
                .fileCopyFileURL, .fileRevealFinder, .fileOpenDefaultApp
            ]
        case .file:
            specific = [
                .fileCopyPath, .fileCopyQuotedPath, .fileCopyName,
                .fileCopyParentFolder, .fileCopyFileURL, .fileCopyFileSize,
                .fileCopySHA256, .fileCopyFolderTree,
                .fileExtractText, .fileConvertToMarkdown, .fileConvertToJSON, .fileConvertXLSXToCSV,
                .fileCompressZIP, .fileUnzipArchive, .fileCombineToPDF,
                .fileRevealFinder, .fileOpenDefaultApp
            ]
        }
        return specific + [.universalPinToAir, .universalPin, .universalQueue]
    }

    /// Backward-compatible overload taking `ClipContentKind`.
    public static func catalog(for kind: ClipContentKind) -> [RadialMorphAction] {
        catalog(for: RadialWheelCategory.from(kind: kind))
    }
}
