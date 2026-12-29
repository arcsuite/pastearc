import Foundation

/// Explicit eligibility outcome for running a `RadialMorphAction` on a specific `ClipItem`.
public enum RadialActionEligibility: Equatable, Sendable {
    case eligible
    case ineligible(reason: String)

    public var isEligible: Bool {
        if case .eligible = self { return true }
        return false
    }

    public var reason: String? {
        if case .ineligible(let reason) = self { return reason }
        return nil
    }
}

/// Single Authoritative Governing Contract for Shake Wheel Action Eligibility.
/// Evaluates whether any of the 83 `RadialMorphAction`s can genuinely succeed on a given `ClipItem`
/// based on its runtime kind, file sub-type, extension, cloud-stub status, and content structure.
/// Used uniformly by Level-1 `resolvedSlices`, Level-2 `resolvedSubSlices`, and Studio customizations
/// so inapplicable actions are never surfaced on the wheel.
public enum RadialActionCapabilityResolver {
    private static let qrMaxUTF8Bytes = 2_953

    /// Returns true if `action` can validly run on `item`.
    public static func isEligible(_ action: RadialMorphAction, for item: ClipItem) -> Bool {
        eligibility(of: action, for: item).isEligible
    }

    /// Detects macOS iCloud Drive / cloud-provider dataless placeholder stub files (e.g. `.Report.pdf.icloud`).
    public static func isCloudPlaceholderStub(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.hasPrefix(".") && url.pathExtension.lowercased() == "icloud" {
            return true
        }
        if let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
           let status = values.ubiquitousItemDownloadingStatus,
           status == .notDownloaded {
            return true
        }
        return false
    }

    /// Evaluates full capability eligibility for `(action, item)`.
    public static func eligibility(of action: RadialMorphAction, for item: ClipItem) -> RadialActionEligibility {
        let urls = item.fileURLStrings.compactMap { URL(string: $0) }
        let fileSubType = RadialFileSubType.classify(fileURLStrings: item.fileURLStrings)
        let isImageCapable = (item.kind == .image) || (item.kind == .file && fileSubType == .imageSingle)
        let hasFileURLs = !urls.isEmpty
        let trimmedText = item.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines)

        // Unified declarative self-conversion guard: never offer a pure format conversion
        // when all source files are already in the target format (e.g., .png -> PNG, .md -> .md).
        let targetExtensions = action.targetFileExtensions
        if !targetExtensions.isEmpty, hasFileURLs,
           urls.allSatisfy({ targetExtensions.contains($0.pathExtension.lowercased()) }) {
            return .ineligible(reason: "Already in target format")
        }

        switch action {
        // MARK: - Universal Actions
        case .universalPin, .universalQueue, .universalPinToAir:
            return .eligible

        case .universalMakeQR:
            guard item.kind != .image && item.kind != .file else {
                return .ineligible(reason: "QR requires text or URL")
            }
            guard !trimmedText.isEmpty else {
                return .ineligible(reason: "Nothing to encode as QR")
            }
            guard trimmedText.utf8.count <= qrMaxUTF8Bytes else {
                return .ineligible(reason: "Too long for QR code")
            }
            return .eligible

        // MARK: - Image Actions
        case .imageResize50, .imageResize25, .imageCompressJPEG,
             .imageConvertPNG, .imageConvertAVIF, .imageConvertHEIC, .imageConvertTIFF,
             .imageExportPDF, .imageSquareCrop, .imageCopyOCR,
             .imageRemoveBackground, .imageScanQR, .imageExtractPalette,
             .imageCopyBase64, .imageSaveAs:
            guard isImageCapable else {
                return .ineligible(reason: "Requires an image")
            }
            if let first = urls.first, isCloudPlaceholderStub(first) {
                return .ineligible(reason: "Download image from iCloud first")
            }
            return .eligible

        // MARK: - URL Actions
        case .urlStripTrackers, .urlMarkdownLink, .urlHTMLLink,
             .urlDecode, .urlCopyQueryParams, .urlOpenBrowser, .urlCopyDomain:
            guard item.kind == .url || looksLikeURL(trimmedText) else {
                return .ineligible(reason: "Requires a valid URL")
            }
            return .eligible

        // MARK: - Code Actions
        case .codeFormatJSON, .codeMinifyJSON:
            guard item.kind != .image && item.kind != .file, looksLikeJSON(trimmedText) else {
                return .ineligible(reason: "Not valid JSON")
            }
            return .eligible

        case .codeFormatSQL:
            guard item.kind != .image && item.kind != .file, looksLikeSQL(trimmedText) else {
                return .ineligible(reason: "Not a SQL query")
            }
            return .eligible

        case .codeBase64Decode:
            guard item.kind != .image && item.kind != .file, looksLikeBase64(trimmedText) else {
                return .ineligible(reason: "Not valid Base64")
            }
            return .eligible

        case .codeMarkdownFence, .codeBase64Encode, .codeEscapeString, .codeStripComments:
            guard item.kind != .image && item.kind != .file, !trimmedText.isEmpty else {
                return .ineligible(reason: "Requires text or code")
            }
            return .eligible

        // MARK: - Color Actions
        case .colorHEX, .colorOKLCH, .colorRGB, .colorHSL,
             .colorSwiftUI, .colorCSS, .colorTailwind:
            guard item.kind == .color || looksLikeColor(trimmedText) else {
                return .ineligible(reason: "Requires a color value")
            }
            return .eligible

        // MARK: - Text & Rich Text Actions
        case .textCSVToMarkdown:
            if item.kind == .richText {
                return .eligible
            }
            guard item.kind != .image && item.kind != .file, looksLikeDelimitedTable(trimmedText) else {
                return .ineligible(reason: "Requires CSV, TSV, or rich table")
            }
            return .eligible

        case .textPlain:
            guard item.kind == .richText else {
                return .ineligible(reason: "Already plain text")
            }
            guard !trimmedText.isEmpty else {
                return .ineligible(reason: "Requires text content")
            }
            return .eligible

        case .textUppercase, .textLowercase, .textTitleCase,
             .textTrimWhitespace, .textSingleLine, .textBulletList, .textSortLines,
             .textRedactPII, .textWordCount, .textFixSpelling,
             .textSaveAsMarkdown, .textSaveAsTxt:
            guard item.kind != .image && item.kind != .file, !trimmedText.isEmpty else {
                return .ineligible(reason: "Requires text content")
            }
            return .eligible

        // MARK: - File Metadata & Navigation Actions (work even on cloud stubs / folders)
        case .fileCopyPath, .fileCopyQuotedPath, .fileCopyName,
             .fileCopyParentFolder, .fileCopyFileURL, .fileCopyFileSize,
             .fileRevealFinder, .fileOpenDefaultApp:
            guard hasFileURLs else {
                return .ineligible(reason: "Requires a file or folder")
            }
            return .eligible

        // MARK: - Content-Dependent File / PDF / Media Actions
        case .fileCopySHA256:
            guard hasFileURLs else { return .ineligible(reason: "Requires a file") }
            guard fileSubType != .folder else { return .ineligible(reason: "SHA-256 requires a regular file") }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download file from iCloud first")
            }
            return .eligible

        case .fileCopyFolderTree:
            guard hasFileURLs, fileSubType == .folder else {
                return .ineligible(reason: "Requires a folder")
            }
            return .eligible

        case .fileExtractText, .fileConvertToMarkdown:
            guard hasFileURLs, fileSubType.supportsTextExtraction else {
                return .ineligible(reason: "Unsupported file type for text extraction")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download file from iCloud first")
            }
            return .eligible

        case .fileOCRPDF, .filePDFExtractDOI, .fileCompressPDF, .filePDFToPNG:
            guard hasFileURLs, fileSubType == .pdf else {
                return .ineligible(reason: "Requires a single PDF file")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download PDF from iCloud first")
            }
            return .eligible

        case .fileConvertToDOCX, .fileConvertToHTML:
            guard hasFileURLs, (fileSubType == .documentText || fileSubType == .pdf) else {
                return .ineligible(reason: "Requires a document or PDF")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download document from iCloud first")
            }
            return .eligible

        case .fileConvertToJSON:
            guard hasFileURLs, fileSubType == .spreadsheetTabular else {
                return .ineligible(reason: "Requires CSV, TSV, or XLSX")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download spreadsheet from iCloud first")
            }
            return .eligible

        case .fileConvertXLSXToCSV:
            guard hasFileURLs, urls.first?.pathExtension.lowercased() == "xlsx" else {
                return .ineligible(reason: "Requires an .xlsx spreadsheet")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download spreadsheet from iCloud first")
            }
            return .eligible

        case .fileCompressZIP:
            guard hasFileURLs else { return .ineligible(reason: "Requires a file or folder") }
            guard fileSubType != .archive else { return .ineligible(reason: "Already an archive") }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download file from iCloud first")
            }
            return .eligible

        case .fileUnzipArchive:
            guard hasFileURLs, fileSubType == .archive else {
                return .ineligible(reason: "Requires a ZIP or TAR archive")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download archive from iCloud first")
            }
            return .eligible

        case .fileCombineToPDF:
            guard hasFileURLs, (fileSubType == .pdfBatch || fileSubType == .imageBatch) else {
                return .ineligible(reason: "Requires multiple PDFs or images")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download files from iCloud first")
            }
            return .eligible

        case .fileVideoExtractAudio, .fileVideoThumbnail, .fileVideoCompress, .fileVideoMute:
            guard hasFileURLs, fileSubType == .video else {
                return .ineligible(reason: "Requires a video file")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download video from iCloud first")
            }
            return .eligible

        case .fileAudioConvertM4A, .fileAudioConvertWAV, .fileAudioInfo:
            guard hasFileURLs, fileSubType == .audio else {
                return .ineligible(reason: "Requires an audio file")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download audio from iCloud first")
            }
            return .eligible

        // MARK: - Citation & Reference Actions
        case .citationAPA, .citationVancouver, .citationAMA, .citationIEEE,
             .citationHarvard, .citationChicago, .citationInText, .citationPandocKey,
             .citationToRIS, .citationToBibTeX, .citationToEndNoteXML, .citationToCSLJSON,
             .citationToENW, .citationReadingNoteMD,
             .citationToCSV, .citationMarkdownTable, .citationCopyDOIs,
             .citationExtractAbstracts, .citationAuditStats:
            let isCitationFile = hasFileURLs && (fileSubType == .citationSingle || fileSubType == .citationBatch)
            let isCitationText = !hasFileURLs && item.kind != .image && CitationFormatDetector.looksLikeCitationClipboardText(trimmedText)
            guard isCitationFile || isCitationText else {
                return .ineligible(reason: "Requires a citation file or bibliographic snippet")
            }
            if isCitationFile, urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download citation file from iCloud first")
            }
            return .eligible

        case .citationOpenArticle, .citationOpenPDF, .citationSearchScholar:
            let isSingleCitationFile = hasFileURLs && fileSubType == .citationSingle
            let isCitationText = !hasFileURLs && item.kind != .image && CitationFormatDetector.looksLikeCitationClipboardText(trimmedText)
            guard isSingleCitationFile || isCitationText else {
                return .ineligible(reason: "Requires a single citation file or snippet")
            }
            if isSingleCitationFile, urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download citation file from iCloud first")
            }
            return .eligible

        case .citationMergeRIS, .citationMergeBibTeX, .citationMergeCSV, .citationPRISMAReport:
            guard hasFileURLs, fileSubType == .citationBatch else {
                return .ineligible(reason: "Requires multiple citation files")
            }
            if urls.contains(where: isCloudPlaceholderStub) {
                return .ineligible(reason: "Download citation files from iCloud first")
            }
            return .eligible
        }
    }

    // MARK: - Lightweight Pure Heuristics (Zero UI / AppKit Dependencies)

    static func looksLikeJSON(_ text: String) -> Bool {
        guard (text.hasPrefix("{") && text.hasSuffix("}")) || (text.hasPrefix("[") && text.hasSuffix("]")) else {
            return false
        }
        guard let data = text.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    static func looksLikeSQL(_ text: String) -> Bool {
        let upper = text.uppercased()
        let keywords = ["SELECT ", "INSERT INTO ", "UPDATE ", "DELETE FROM ", "CREATE TABLE ", "ALTER TABLE ", "DROP TABLE ", "WITH "]
        return keywords.contains { upper.contains($0) }
    }

    private static func looksLikeURL(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("ftp://") {
            return true
        }
        return !text.contains(" ") && text.contains(".") && text.count >= 4 && text.count <= 2048
    }

    private static func looksLikeColor(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.hasPrefix("#") && (lower.count == 4 || lower.count == 5 || lower.count == 7 || lower.count == 9) {
            return true
        }
        return lower.hasPrefix("rgb(") || lower.hasPrefix("rgba(")
            || lower.hasPrefix("hsl(") || lower.hasPrefix("hsla(")
            || lower.hasPrefix("oklch(")
    }

    private static func looksLikeBase64(_ text: String) -> Bool {
        let compact = text.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        guard compact.count >= 4, compact.count % 4 == 0 else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=-_")
        return compact.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func looksLikeDelimitedTable(_ text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2 else { return false }
        return lines[0].contains(",") || lines[0].contains("\t")
    }
}
