import AppKit
import Foundation
import PDFKit
import AppCore
import CoreModels
import ContentIntelligence
import PasteDispatch

extension RadialMorphOrchestrator {
    // MARK: - Citations Shake Wheel Execution (100% Offline)

    func executeCitationActionAsync(
        _ action: RadialMorphAction,
        on item: ClipItem
    ) async -> RadialMorphExecutionResult {
        // PRISMA Multi-File Merge & Deduplication
        switch action {
        case .citationMergeRIS:
            return await mergeCitationsAndExportAsync(for: item, format: .ris, badgePrefix: "RIS")
        case .citationMergeBibTeX:
            return await mergeCitationsAndExportAsync(for: item, format: .bibtex, badgePrefix: "BibTeX")
        case .citationMergeCSV:
            return await mergeCitationsAndExportAsync(for: item, format: .csv, badgePrefix: "CSV")
        case .citationPRISMAReport:
            return await generatePRISMAReportAsync(for: item)
        default:
            break
        }

        // Single-file, multi-file, or clipboard citation text loading
        let loaded = await loadCitationRecordsAsync(for: item)
        guard !loaded.records.isEmpty else {
            showTransientFeedback("No readable citation records found")
            return RadialMorphExecutionResult(
                succeeded: false,
                producesClipboardPayload: false,
                previewSnippet: "No citations parsed"
            )
        }

        let records = loaded.records
        let stem = loaded.stem

        switch action {
        // MARK: - Formatting Styles (Clipboard Text)
        case .citationAPA:
            return formatCitationsToClipboard(records, style: .apa7, sourceItem: item)
        case .citationVancouver:
            return formatCitationsToClipboard(records, style: .vancouver, sourceItem: item)
        case .citationAMA:
            return formatCitationsToClipboard(records, style: .ama, sourceItem: item)
        case .citationIEEE:
            return formatCitationsToClipboard(records, style: .ieee, sourceItem: item)
        case .citationHarvard:
            return formatCitationsToClipboard(records, style: .harvard, sourceItem: item)
        case .citationChicago:
            return formatCitationsToClipboard(records, style: .chicago, sourceItem: item)
        case .citationInText:
            return formatCitationsToClipboard(records, style: .inText, sourceItem: item)
        case .citationPandocKey:
            return formatCitationsToClipboard(records, style: .pandocKey, sourceItem: item)

        // MARK: - Format Conversion & Drop-Ready Exports
        case .citationToRIS:
            return await exportCitationsToDropFileAsync(records, format: .ris, stem: stem, badgePrefix: "RIS", sourceItem: item)
        case .citationToBibTeX:
            return await exportCitationsToDropFileAsync(records, format: .bibtex, stem: stem, badgePrefix: "BibTeX", sourceItem: item)
        case .citationToEndNoteXML:
            return await exportCitationsToDropFileAsync(records, format: .endNoteXML, stem: "\(stem)-EndNote", badgePrefix: "EndNote XML", sourceItem: item)
        case .citationToCSLJSON:
            return await exportCitationsToDropFileAsync(records, format: .cslJSON, stem: stem, badgePrefix: "CSL-JSON", sourceItem: item)
        case .citationToENW:
            return await exportCitationsToDropFileAsync(records, format: .enw, stem: stem, badgePrefix: "ENW", sourceItem: item)
        case .citationReadingNoteMD:
            return await exportCitationsToDropFileAsync(records, format: .readingNoteMD, stem: "\(stem)-Note", badgePrefix: "Reading Note", sourceItem: item)
        case .citationToCSV:
            return await exportCitationsToDropFileAsync(records, format: .csv, stem: stem, badgePrefix: "CSV", sourceItem: item)
        case .citationMarkdownTable:
            let md = CitationEngine.export(records, format: .markdownTable)
            copyCustomText(md, label: "Copied Markdown Table (\(records.count) refs)")
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: "MD · \(records.count) refs",
                previewSnippet: Self.compactSnippet(md, fallback: "Markdown Table"),
                chainedItem: Self.makeTextResult(md, sourceItem: item, fallbackTitle: "Markdown Table").chainedItem,
                payloadOverride: .text(md)
            )

        // MARK: - Metadata Extraction & Quality Audit
        case .citationCopyDOIs:
            let dois = CitationEngine.extractDOIs(records)
            guard !dois.isEmpty else {
                showTransientFeedback("No DOI or PMID identifiers found")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No DOIs found")
            }
            let output = dois.joined(separator: "\n")
            copyCustomText(output, label: dois.count == 1 ? "Copied DOI Link" : "Copied \(dois.count) DOI / PMID Links")
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: "\(dois.count) IDs",
                previewSnippet: Self.compactSnippet(output, fallback: "DOI Links"),
                chainedItem: Self.makeTextResult(output, sourceItem: item, fallbackTitle: "DOI Links").chainedItem,
                payloadOverride: .text(output)
            )

        case .citationExtractAbstracts:
            let abstracts = CitationEngine.extractAbstracts(records)
            guard !abstracts.isEmpty else {
                showTransientFeedback("No abstracts present in citation data")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No abstracts")
            }
            let countWithAbs = records.filter { !$0.abstract.isEmpty }.count
            copyCustomText(abstracts, label: "Copied \(countWithAbs) Abstract\(countWithAbs == 1 ? "" : "s")")
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: "\(countWithAbs) abstracts",
                previewSnippet: Self.compactSnippet(abstracts, fallback: "Abstracts"),
                chainedItem: Self.makeTextResult(abstracts, sourceItem: item, fallbackTitle: "Abstracts").chainedItem,
                payloadOverride: .text(abstracts)
            )

        case .citationAuditStats:
            let report = CitationEngine.audit(records)
            let summary = report.summaryText
            copyCustomText(summary, label: summary)
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: "\(report.recordCount) refs",
                previewSnippet: Self.compactSnippet(summary, fallback: "Citation Stats"),
                chainedItem: Self.makeTextResult(summary, sourceItem: item, fallbackTitle: "Citation Stats").chainedItem,
                payloadOverride: .text(summary)
            )

        // MARK: - Offline Browser Handoff (Zero Network Requests by PasteArc)
        case .citationOpenArticle:
            let urls = records.prefix(5).compactMap { CitationEngine.articleURL(for: $0) }
            guard !urls.isEmpty else {
                showTransientFeedback("No DOI, PMID, or article link available")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No article link")
            }
            for url in urls {
                NSWorkspace.shared.open(url)
            }
            let cappedNote = records.count > 5 ? " (first 5)" : ""
            showTransientFeedback(urls.count == 1 ? "Opened Article in Browser" : "Opened \(urls.count) Articles in Browser\(cappedNote)")
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: false,
                previewSnippet: urls.count == 1 ? "Opened Article" : "Opened \(urls.count) Articles"
            )

        case .citationOpenPDF:
            let directPDFs = records.prefix(5).compactMap { CitationEngine.directPDFURL(for: $0) }
            if !directPDFs.isEmpty {
                for url in directPDFs {
                    NSWorkspace.shared.open(url)
                }
                showTransientFeedback(directPDFs.count == 1 ? "Opened Open-Access PDF in Browser" : "Opened \(directPDFs.count) Open-Access PDFs")
                return RadialMorphExecutionResult(
                    succeeded: true,
                    producesClipboardPayload: false,
                    previewSnippet: directPDFs.count == 1 ? "Opened PDF" : "Opened \(directPDFs.count) PDFs"
                )
            }
            // Graceful fallback to article landing page when no direct OA PDF URL is encoded
            let fallbackArticles = records.prefix(3).compactMap { CitationEngine.articleURL(for: $0) }
            guard !fallbackArticles.isEmpty else {
                showTransientFeedback("No PDF or article link available")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No PDF link")
            }
            for url in fallbackArticles {
                NSWorkspace.shared.open(url)
            }
            showTransientFeedback("No direct OA PDF — opened article page")
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: false,
                previewSnippet: "Opened Article Page"
            )

        case .citationSearchScholar:
            let scholarURLs = records.prefix(5).compactMap { CitationEngine.googleScholarURL(for: $0) }
            guard !scholarURLs.isEmpty else {
                showTransientFeedback("Not enough title/author metadata for Scholar search")
                return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No Scholar query")
            }
            for url in scholarURLs {
                NSWorkspace.shared.open(url)
            }
            showTransientFeedback(scholarURLs.count == 1 ? "Opened Google Scholar Search" : "Opened \(scholarURLs.count) Scholar Searches")
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: false,
                previewSnippet: "Opened Scholar"
            )

        default:
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Action unsupported")
        }
    }

    // MARK: - PDF -> DOI / PMID Bridge (100% Offline)

    func extractDOIFromPDFAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = urls.first, first.pathExtension.lowercased() == "pdf" else {
            showTransientFeedback("Extract DOI requires a PDF file")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Not a PDF")
        }

        let extracted: (doi: String?, pmid: String?, pmcid: String?) = await Task.detached(priority: .userInitiated) {
            guard let doc = PDFDocument(url: first) else { return (nil, nil, nil) }
            let pagesToScan = min(doc.pageCount, 3)
            var sampleText = ""
            for idx in 0..<pagesToScan {
                if let pageStr = doc.page(at: idx)?.string {
                    sampleText += pageStr + "\n"
                }
            }
            if let attr = doc.documentAttributes {
                for val in attr.values {
                    if let s = val as? String {
                        sampleText += s + "\n"
                    }
                }
            }
            return CitationEngine.extractDOIOrPMID(fromText: sampleText)
        }.value

        if let doi = extracted.doi, let url = Self.buildResolverURL(host: "doi.org", path: "/\(doi)") {
            copyCustomText(url.absoluteString, label: "Copied DOI: \(doi)")
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: "DOI",
                previewSnippet: doi,
                chainedItem: Self.makeTextResult(url.absoluteString, sourceItem: item, fallbackTitle: "DOI").chainedItem,
                payloadOverride: .text(url.absoluteString)
            )
        }
        if let pmid = extracted.pmid, let url = Self.buildResolverURL(host: "pubmed.ncbi.nlm.nih.gov", path: "/\(pmid)/") {
            copyCustomText(url.absoluteString, label: "Copied PMID: \(pmid)")
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: "PMID",
                previewSnippet: "PMID \(pmid)",
                chainedItem: Self.makeTextResult(url.absoluteString, sourceItem: item, fallbackTitle: "PMID").chainedItem,
                payloadOverride: .text(url.absoluteString)
            )
        }
        if let pmcid = extracted.pmcid, let url = Self.buildResolverURL(host: "pmc.ncbi.nlm.nih.gov", path: "/articles/\(pmcid)/") {
            copyCustomText(url.absoluteString, label: "Copied PMCID: \(pmcid)")
            return RadialMorphExecutionResult(
                succeeded: true,
                producesClipboardPayload: true,
                deltaSummary: "PMCID",
                previewSnippet: pmcid,
                chainedItem: Self.makeTextResult(url.absoluteString, sourceItem: item, fallbackTitle: "PMCID").chainedItem,
                payloadOverride: .text(url.absoluteString)
            )
        }

        showTransientFeedback("No DOI or PMID found in PDF")
        return RadialMorphExecutionResult(
            succeeded: false,
            producesClipboardPayload: false,
            previewSnippet: "No DOI/PMID found"
        )
    }

    // MARK: - Private Helpers

    private func loadCitationRecordsAsync(for item: ClipItem) async -> (records: [CitationRecord], stem: String) {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty {
            let fallbackStem = Self.sanitizedFilenameStem(
                from: urls.first?.deletingPathExtension().lastPathComponent ?? "Citations",
                fallback: "Citations"
            )
            let parsed: [CitationRecord] = await Task.detached(priority: .userInitiated) {
                var all: [CitationRecord] = []
                for url in urls {
                    all.append(contentsOf: CitationEngine.parse(url: url))
                }
                return all
            }.value
            return (parsed, fallbackStem)
        }

        var rawText = item.plainTextPreview
        if let blobRef = item.blobReference, let blobStore,
           let blobData = try? await blobStore.load(reference: blobRef),
           let fullText = String(data: blobData, encoding: .utf8),
           fullText.count > rawText.count {
            rawText = fullText
        }
        let textToParse = rawText
        let parsed: [CitationRecord] = await Task.detached(priority: .userInitiated) {
            CitationEngine.parse(text: textToParse)
        }.value
        let stem = Self.sanitizedFilenameStem(
            from: parsed.first?.resolvedCiteKey ?? item.title ?? "Citation",
            fallback: "Citation"
        )
        return (parsed, stem)
    }

    private func formatCitationsToClipboard(
        _ records: [CitationRecord],
        style: CitationStyle,
        sourceItem: ClipItem
    ) -> RadialMorphExecutionResult {
        let formatted = CitationEngine.format(records, style: style)
        let refBadge = records.count == 1 ? style.displayName : "\(style.displayName) · \(records.count) refs"
        copyCustomText(formatted, label: "Copied \(refBadge)")
        let base = Self.makeTextResult(formatted, sourceItem: sourceItem, fallbackTitle: style.displayName)
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: refBadge,
            previewSnippet: base.previewSnippet,
            chainedItem: base.chainedItem,
            payloadOverride: base.payloadOverride
        )
    }

    private func exportCitationsToDropFileAsync(
        _ records: [CitationRecord],
        format: CitationExportFormat,
        stem: String,
        badgePrefix: String,
        sourceItem: ClipItem
    ) async -> RadialMorphExecutionResult {
        Self.pruneStaleTempFiles()
        let result = await Task.detached(priority: .userInitiated) { () -> (url: URL, byteSize: Int)? in
            let content = CitationEngine.export(records, format: format)
            let outDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)) != nil else {
                return nil
            }
            let outURL = outDir.appendingPathComponent("\(stem).\(format.fileExtension)")
            guard let data = content.data(using: .utf8),
                  (try? data.write(to: outURL, options: [.atomic])) != nil else {
                return nil
            }
            return (outURL, data.count)
        }.value

        guard let result else {
            showTransientFeedback("Could not export \(badgePrefix) file")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Export failed")
        }

        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(result.byteSize), countStyle: .file)
        return makeFileURLResult(
            url: result.url,
            byteSize: result.byteSize,
            deltaSummary: "\(badgePrefix) · \(records.count) refs",
            feedback: "Converted \(records.count) ref\(records.count == 1 ? "" : "s") → \(result.url.lastPathComponent) (\(sizeStr))",
            sourceItem: sourceItem
        )
    }

    private func mergeCitationsAndExportAsync(
        for item: ClipItem,
        format: CitationExportFormat,
        badgePrefix: String
    ) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            showTransientFeedback("No citation files available to merge")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Files unavailable")
        }
        Self.pruneStaleTempFiles()
        let merged = await Task.detached(priority: .userInitiated) { () -> (merge: CitationMergeResult, url: URL, byteSize: Int)? in
            let merge = CitationEngine.mergeAndDeduplicate(urls: urls)
            guard !merge.uniqueRecords.isEmpty else { return nil }
            let content = CitationEngine.export(merge.uniqueRecords, format: format)
            let outDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PasteArc-Export-\(UUID().uuidString.prefix(8))", isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)) != nil else {
                return nil
            }
            let outURL = outDir.appendingPathComponent("Merged-Citations.\(format.fileExtension)")
            guard let data = content.data(using: .utf8),
                  (try? data.write(to: outURL, options: [.atomic])) != nil else {
                return nil
            }
            return (merge, outURL, data.count)
        }.value

        guard let merged else {
            showTransientFeedback("No readable citation records in selected files")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Merge failed")
        }

        let uniqueCount = merged.merge.uniqueRecords.count
        let dupCount = merged.merge.duplicatesRemoved
        let badge = "\(uniqueCount) unique (−\(dupCount) dup)"
        return makeFileURLResult(
            url: merged.url,
            byteSize: merged.byteSize,
            deltaSummary: badge,
            feedback: "Merged \(urls.count) files → \(uniqueCount) unique \(badgePrefix) (−\(dupCount) duplicates)",
            sourceItem: item
        )
    }

    private func generatePRISMAReportAsync(for item: ClipItem) async -> RadialMorphExecutionResult {
        let urls = resolvedFileURLs(for: item).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            showTransientFeedback("PRISMA Report requires citation files")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "Files unavailable")
        }
        let merge = await Task.detached(priority: .userInitiated) {
            CitationEngine.mergeAndDeduplicate(urls: urls)
        }.value
        guard merge.totalInputCount > 0 else {
            showTransientFeedback("No citation records found in selected files")
            return RadialMorphExecutionResult(succeeded: false, producesClipboardPayload: false, previewSnippet: "No citations")
        }
        let summary = merge.prismaSummary
        copyCustomText(summary, label: "PRISMA: \(merge.uniqueRecords.count) unique (−\(merge.duplicatesRemoved) dup)")
        let base = Self.makeTextResult(summary, sourceItem: item, fallbackTitle: "PRISMA Report")
        return RadialMorphExecutionResult(
            succeeded: true,
            producesClipboardPayload: true,
            deltaSummary: "\(merge.uniqueRecords.count) unique",
            previewSnippet: base.previewSnippet,
            chainedItem: base.chainedItem,
            payloadOverride: base.payloadOverride
        )
    }

    private static func buildResolverURL(host: String, path: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = host
        comps.path = path
        return comps.url
    }
}
