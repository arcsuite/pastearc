import Foundation
import CoreModels

/// Pure, 100% offline Swift 6 bibliographic engine for PasteArc's Citations Shake Wheel category.
/// Zero external dependencies, zero network I/O, zero AppKit coupling.
public enum CitationEngine {

    // MARK: - Unified Parsing Entry Points

    public static func parse(url: URL) -> [CitationRecord] {
        guard let format = CitationFormatDetector.detectFormat(for: url) else { return [] }
        guard let text = readTextFile(url) else { return [] }
        return parse(text: text, format: format, sourceFileName: url.lastPathComponent)
    }

    public static func parse(
        text: String,
        format: CitationInputFormat? = nil,
        sourceFileName: String? = nil
    ) -> [CitationRecord] {
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        guard let resolvedFormat = format ?? CitationFormatDetector.detectFormat(inText: cleaned) else {
            return []
        }

        let rawRecords: [CitationRecord]
        switch resolvedFormat {
        case .ris: rawRecords = CitationParsers.parseRIS(cleaned)
        case .bibtex: rawRecords = CitationParsers.parseBibTeX(cleaned)
        case .pubmedNBIB, .ovidTagged: rawRecords = CitationParsers.parsePubMedMEDLINE(cleaned)
        case .endNoteTagged, .referBibIX: rawRecords = CitationParsers.parseEndNoteTagged(cleaned)
        case .webOfScience: rawRecords = CitationParsers.parseWebOfScience(cleaned)
        case .endNoteXML: rawRecords = CitationParsers.parseEndNoteXML(cleaned)
        case .pubmedXML: rawRecords = CitationParsers.parsePubMedXML(cleaned)
        case .jatsXML: rawRecords = CitationParsers.parseJATSXML(cleaned)
        case .modsXML: rawRecords = CitationParsers.parseMODSXML(cleaned)
        case .cslJSON: rawRecords = CitationParsers.parseCSLJSON(cleaned)
        case .zoteroRDF: rawRecords = CitationParsers.parseZoteroRDF(cleaned)
        }

        return rawRecords.compactMap { record in
            var normalized = record
            normalized.sourceFileName = sourceFileName
            normalized.title = collapseWhitespace(normalized.title)
            normalized.journal = collapseWhitespace(normalized.journal)
            normalized.abstract = collapseWhitespace(normalized.abstract)
            if normalized.doi.isEmpty, let extracted = extractDOIOrPMID(fromText: normalized.url).doi {
                normalized.doi = extracted
            }
            return normalized.isMeaningful ? normalized : nil
        }
    }

    // MARK: - PRISMA Merge & 3-Stage Deduplication

    public static func mergeAndDeduplicate(urls: [URL]) -> CitationMergeResult {
        var sets: [(sourceName: String, records: [CitationRecord])] = []
        for url in urls {
            let parsed = parse(url: url)
            sets.append((sourceName: url.lastPathComponent, records: parsed))
        }
        return mergeAndDeduplicate(recordSets: sets)
    }

    public static func mergeAndDeduplicate(
        recordSets: [(sourceName: String, records: [CitationRecord])]
    ) -> CitationMergeResult {
        var seenDOIs = Set<String>()
        var seenPMIDs = Set<String>()
        var seenTitleYear = Set<String>()
        var unique: [CitationRecord] = []
        var total = 0
        var duplicates = 0
        var perSource: [(sourceName: String, count: Int)] = []

        for set in recordSets {
            perSource.append((sourceName: set.sourceName, count: set.records.count))
            for record in set.records {
                total += 1
                let doiKey = record.normalizedDOI.lowercased()
                let pmidKey = record.normalizedPMID
                let titleKey = normalizedTitleYearKey(title: record.title, year: record.year)

                var isDup = false
                if !doiKey.isEmpty, seenDOIs.contains(doiKey) {
                    isDup = true
                } else if !pmidKey.isEmpty, seenPMIDs.contains(pmidKey) {
                    isDup = true
                } else if !titleKey.isEmpty, seenTitleYear.contains(titleKey) {
                    isDup = true
                }

                if isDup {
                    duplicates += 1
                    continue
                }

                if !doiKey.isEmpty { seenDOIs.insert(doiKey) }
                if !pmidKey.isEmpty { seenPMIDs.insert(pmidKey) }
                if !titleKey.isEmpty { seenTitleYear.insert(titleKey) }
                unique.append(record)
            }
        }

        return CitationMergeResult(
            uniqueRecords: unique,
            totalInputCount: total,
            duplicatesRemoved: duplicates,
            perSourceCounts: perSource
        )
    }

    // MARK: - Quality & Completeness Audit

    public static func audit(_ records: [CitationRecord]) -> CitationAuditReport {
        let years = records
            .compactMap { Int($0.year.filter { $0.isNumber }.prefix(4)) }
            .filter { $0 >= 1800 && $0 <= 2100 }
        let missingDOI = records.filter { $0.normalizedDOI.isEmpty }.count
        let missingAbstract = records.filter { $0.abstract.isEmpty }.count
        let missingAuthor = records.filter { $0.authors.isEmpty }.count
        let merged = mergeAndDeduplicate(recordSets: [("self", records)])
        return CitationAuditReport(
            recordCount: records.count,
            earliestYear: years.min(),
            latestYear: years.max(),
            missingDOICount: missingDOI,
            missingAbstractCount: missingAbstract,
            missingAuthorCount: missingAuthor,
            internalDuplicateCount: merged.duplicatesRemoved
        )
    }

    // MARK: - Offline Browser Handoff URL Builders (Zero Network Requests by PasteArc)

    public static func articleURL(for record: CitationRecord) -> URL? {
        let doi = record.normalizedDOI
        if !doi.isEmpty, let u = buildHTTPSURL(host: "doi.org", path: "/\(doi)") {
            return u
        }
        let pmid = record.normalizedPMID
        if !pmid.isEmpty, let u = buildHTTPSURL(host: "pubmed.ncbi.nlm.nih.gov", path: "/\(pmid)/") {
            return u
        }
        let pmcid = record.normalizedPMCID
        if !pmcid.isEmpty, let u = buildHTTPSURL(host: "pmc.ncbi.nlm.nih.gov", path: "/articles/\(pmcid)/") {
            return u
        }
        let arxiv = record.arxivID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !arxiv.isEmpty, let u = buildHTTPSURL(host: "arxiv.org", path: "/abs/\(arxiv)") {
            return u
        }
        let rawURL = record.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawURL.lowercased().hasPrefix("http://") || rawURL.lowercased().hasPrefix("https://") {
            return URL(string: rawURL)
        }
        return googleScholarURL(for: record)
    }

    public static func directPDFURL(for record: CitationRecord) -> URL? {
        let pmcid = record.normalizedPMCID
        if !pmcid.isEmpty, let u = buildHTTPSURL(host: "pmc.ncbi.nlm.nih.gov", path: "/articles/\(pmcid)/pdf/") {
            return u
        }
        let arxiv = record.arxivID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !arxiv.isEmpty, let u = buildHTTPSURL(host: "arxiv.org", path: "/pdf/\(arxiv).pdf") {
            return u
        }
        let rawURL = record.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawURL.lowercased().hasSuffix(".pdf"), let u = URL(string: rawURL) {
            return u
        }
        return nil
    }

    public static func googleScholarURL(for record: CitationRecord) -> URL? {
        var terms: [String] = []
        if !record.title.isEmpty { terms.append("\"\(record.title)\"") }
        if let firstAuthor = record.authors.first?.family, !firstAuthor.isEmpty {
            terms.append(firstAuthor)
        }
        let query = terms.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "scholar.google.com"
        comps.path = "/scholar"
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        return comps.url
    }

    public static func extractDOIOrPMID(fromText text: String) -> (doi: String?, pmid: String?, pmcid: String?) {
        var foundDOI: String?
        var foundPMID: String?
        var foundPMCID: String?

        if let doiRange = text.range(of: #"10\.\d{4,9}/[^\s\"'<>\]\)]+"#, options: .regularExpression) {
            foundDOI = String(text[doiRange]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;()[]<>"))
        }
        if let pmidRange = text.range(of: #"(?i)\bPMID\s*[:#-]?\s*(\d{6,9})\b"#, options: .regularExpression) {
            let digits = String(text[pmidRange]).filter { $0.isNumber }
            if !digits.isEmpty { foundPMID = digits }
        }
        if let pmcRange = text.range(of: #"(?i)\bPMC\d{5,9}\b"#, options: .regularExpression) {
            foundPMCID = String(text[pmcRange]).uppercased()
        }
        return (foundDOI, foundPMID, foundPMCID)
    }

    // MARK: - Metadata Extractors

    public static func extractDOIs(_ records: [CitationRecord]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for record in records {
            let doi = record.normalizedDOI
            if !doi.isEmpty, seen.insert(doi.lowercased()).inserted {
                if let url = buildHTTPSURL(host: "doi.org", path: "/\(doi)") {
                    result.append(url.absoluteString)
                }
            } else if doi.isEmpty {
                let pmid = record.normalizedPMID
                if !pmid.isEmpty, seen.insert("pmid:\(pmid)").inserted,
                   let url = buildHTTPSURL(host: "pubmed.ncbi.nlm.nih.gov", path: "/\(pmid)/") {
                    result.append(url.absoluteString)
                }
            }
        }
        return result
    }

    public static func extractAbstracts(_ records: [CitationRecord]) -> String {
        let blocks: [String] = records.compactMap { record in
            guard !record.abstract.isEmpty else { return nil }
            let header = record.title.isEmpty ? record.resolvedCiteKey : record.title
            let meta = [record.authors.first?.family, record.year, record.journal]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            return meta.isEmpty
                ? "## \(header)\n\n\(record.abstract)"
                : "## \(header)\n*\(meta)*\n\n\(record.abstract)"
        }
        return blocks.joined(separator: "\n\n---\n\n")
    }

    // MARK: - Offline Citation Formatting

    public static func format(_ records: [CitationRecord], style: CitationStyle) -> String {
        switch style {
        case .inText:
            return records.map { formatInText($0) }.joined(separator: "; ")
        case .pandocKey:
            return "[" + records.map { "@\($0.resolvedCiteKey)" }.joined(separator: "; ") + "]"
        default:
            return records.enumerated().map { idx, record in
                formatSingle(record, style: style, index: idx + 1)
            }.joined(separator: "\n\n")
        }
    }

    private static func formatInText(_ r: CitationRecord) -> String {
        let yr = r.year.isEmpty ? "n.d." : r.year
        let authors = r.authors
        if authors.isEmpty {
            let shortTitle = r.title.split(separator: " ").prefix(3).joined(separator: " ")
            return "(\(shortTitle.isEmpty ? r.resolvedCiteKey : shortTitle), \(yr))"
        }
        if authors.count == 1 { return "(\(authors[0].family), \(yr))" }
        if authors.count == 2 { return "(\(authors[0].family) & \(authors[1].family), \(yr))" }
        return "(\(authors[0].family) et al., \(yr))"
    }

    private static func formatSingle(_ r: CitationRecord, style: CitationStyle, index: Int) -> String {
        let doiSuffix: String = {
            guard !r.normalizedDOI.isEmpty, let u = buildHTTPSURL(host: "doi.org", path: "/\(r.normalizedDOI)") else { return "" }
            return " \(u.absoluteString)"
        }()
        let titleClean = r.title.trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        switch style {
        case .apa7:
            let authorStr = formatAuthorsAPA(r.authors)
            let yearStr = r.year.isEmpty ? "(n.d.)." : "(\(r.year))."
            var loc = r.journal
            if !r.volume.isEmpty {
                loc += loc.isEmpty ? r.volume : ", \(r.volume)"
                if !r.issue.isEmpty { loc += "(\(r.issue))" }
            }
            if !r.pages.isEmpty { loc += loc.isEmpty ? r.pages : ", \(r.pages)" }
            if !loc.isEmpty { loc += "." }
            return [authorStr, yearStr, titleClean.isEmpty ? "" : "\(titleClean).", loc]
                .filter { !$0.isEmpty }
                .joined(separator: " ") + doiSuffix

        case .vancouver:
            let authorStr = formatAuthorsVancouver(r.authors)
            var bib = r.journal
            if !r.year.isEmpty { bib += bib.isEmpty ? r.year : ". \(r.year)" }
            if !r.volume.isEmpty {
                bib += ";\(r.volume)"
                if !r.issue.isEmpty { bib += "(\(r.issue))" }
            }
            if !r.pages.isEmpty { bib += ":\(r.pages)" }
            if !bib.isEmpty { bib += "." }
            let doiVan = r.normalizedDOI.isEmpty ? "" : " doi:\(r.normalizedDOI)"
            return [authorStr.isEmpty ? "" : "\(authorStr).", titleClean.isEmpty ? "" : "\(titleClean).", bib]
                .filter { !$0.isEmpty }
                .joined(separator: " ") + doiVan

        case .ama:
            let authorStr = formatAuthorsVancouver(r.authors, maxBeforeEtAl: 6, shownWhenEtAl: 3)
            var bib = r.journal
            if !r.year.isEmpty { bib += bib.isEmpty ? r.year : ". \(r.year)" }
            if !r.volume.isEmpty {
                bib += ";\(r.volume)"
                if !r.issue.isEmpty { bib += "(\(r.issue))" }
            }
            if !r.pages.isEmpty { bib += ":\(r.pages)" }
            if !bib.isEmpty { bib += "." }
            let doiAMA = r.normalizedDOI.isEmpty ? "" : " doi:\(r.normalizedDOI)"
            return [authorStr.isEmpty ? "" : "\(authorStr).", titleClean.isEmpty ? "" : "\(titleClean).", bib]
                .filter { !$0.isEmpty }
                .joined(separator: " ") + doiAMA

        case .ieee:
            let authorStr = formatAuthorsIEEE(r.authors)
            var parts: [String] = []
            if !authorStr.isEmpty { parts.append(authorStr + ",") }
            if !titleClean.isEmpty { parts.append("\"\(titleClean),\"") }
            if !r.journal.isEmpty { parts.append(r.journal + ",") }
            if !r.volume.isEmpty { parts.append("vol. \(r.volume),") }
            if !r.issue.isEmpty { parts.append("no. \(r.issue),") }
            if !r.pages.isEmpty { parts.append("pp. \(r.pages),") }
            if !r.year.isEmpty { parts.append("\(r.year).") }
            let doiIEEE = r.normalizedDOI.isEmpty ? "" : " doi: \(r.normalizedDOI)."
            return "[\(index)] " + parts.joined(separator: " ") + doiIEEE

        case .harvard:
            let authorStr = formatAuthorsAPA(r.authors, ampersand: "and")
            let yearStr = r.year.isEmpty ? "(n.d.)" : "(\(r.year))"
            var loc = r.journal
            if !r.volume.isEmpty {
                loc += loc.isEmpty ? r.volume : ", \(r.volume)"
                if !r.issue.isEmpty { loc += "(\(r.issue))" }
            }
            if !r.pages.isEmpty { loc += ", pp. \(r.pages)" }
            if !loc.isEmpty { loc += "." }
            return [authorStr, yearStr, titleClean.isEmpty ? "" : "'\(titleClean)',", loc]
                .filter { !$0.isEmpty }
                .joined(separator: " ") + doiSuffix

        case .chicago:
            let authorStr = formatAuthorsChicago(r.authors)
            let yearStr = r.year.isEmpty ? "n.d." : "\(r.year)."
            var loc = r.journal
            if !r.volume.isEmpty {
                loc += " \(r.volume)"
                if !r.issue.isEmpty { loc += ", no. \(r.issue)" }
            }
            if !r.pages.isEmpty { loc += ": \(r.pages)" }
            if !loc.isEmpty { loc += "." }
            return [authorStr, yearStr, titleClean.isEmpty ? "" : "\"\(titleClean).\"", loc]
                .filter { !$0.isEmpty }
                .joined(separator: " ") + doiSuffix

        case .inText: return formatInText(r)
        case .pandocKey: return "[@\(r.resolvedCiteKey)]"
        }
    }

    private static func formatAuthorsAPA(_ authors: [CitationAuthor], ampersand: String = "&") -> String {
        guard !authors.isEmpty else { return "" }
        let formatted = authors.map { a in
            a.dottedInitials.isEmpty ? a.family : "\(a.family), \(a.dottedInitials)"
        }
        if formatted.count == 1 { return formatted[0] }
        if formatted.count == 2 { return "\(formatted[0]), \(ampersand) \(formatted[1])" }
        if formatted.count <= 20 {
            return formatted.dropLast().joined(separator: ", ") + ", \(ampersand) " + (formatted.last ?? "")
        }
        return formatted.prefix(19).joined(separator: ", ") + ", ... " + (formatted.last ?? "")
    }

    private static func formatAuthorsVancouver(
        _ authors: [CitationAuthor],
        maxBeforeEtAl: Int = 6,
        shownWhenEtAl: Int = 6
    ) -> String {
        guard !authors.isEmpty else { return "" }
        let formatted = authors.map { a in
            a.compactInitials.isEmpty ? a.family : "\(a.family) \(a.compactInitials)"
        }
        if formatted.count > maxBeforeEtAl {
            return formatted.prefix(shownWhenEtAl).joined(separator: ", ") + ", et al"
        }
        return formatted.joined(separator: ", ")
    }

    private static func formatAuthorsIEEE(_ authors: [CitationAuthor]) -> String {
        guard !authors.isEmpty else { return "" }
        let formatted = authors.map { a in
            a.dottedInitials.isEmpty ? a.family : "\(a.dottedInitials) \(a.family)"
        }
        if formatted.count > 6 { return "\(formatted[0]) et al." }
        if formatted.count == 1 { return formatted[0] }
        if formatted.count == 2 { return "\(formatted[0]) and \(formatted[1])" }
        return formatted.dropLast().joined(separator: ", ") + ", and " + (formatted.last ?? "")
    }

    private static func formatAuthorsChicago(_ authors: [CitationAuthor]) -> String {
        guard !authors.isEmpty else { return "" }
        let first = authors[0].familyCommaGiven
        if authors.count == 1 { return "\(first)." }
        let rest = authors.dropFirst().map { $0.given.isEmpty ? $0.family : "\($0.given) \($0.family)" }
        if authors.count == 2 { return "\(first), and \(rest[0])." }
        return "\(first), " + rest.dropLast().joined(separator: ", ") + ", and \(rest.last ?? "")."
    }

    // MARK: - Offline Exporters

    public static func export(_ records: [CitationRecord], format: CitationExportFormat) -> String {
        switch format {
        case .ris: return exportRIS(records)
        case .bibtex: return exportBibTeX(records)
        case .endNoteXML: return exportEndNoteXML(records)
        case .cslJSON: return exportCSLJSON(records)
        case .enw: return exportENW(records)
        case .csv: return exportCSV(records)
        case .markdownTable: return exportMarkdownTable(records)
        case .readingNoteMD: return exportReadingNoteMD(records)
        }
    }

    private static func exportRIS(_ records: [CitationRecord]) -> String {
        records.map { r in
            var lines: [String] = ["TY  - \(risType(for: r.type))"]
            if !r.title.isEmpty { lines.append("TI  - \(r.title)") }
            for a in r.authors { lines.append("AU  - \(a.familyCommaGiven)") }
            if !r.journal.isEmpty { lines.append("JO  - \(r.journal)") }
            if !r.year.isEmpty { lines.append("PY  - \(r.year)") }
            if !r.volume.isEmpty { lines.append("VL  - \(r.volume)") }
            if !r.issue.isEmpty { lines.append("IS  - \(r.issue)") }
            if !r.pages.isEmpty {
                let split = splitPages(r.pages)
                lines.append("SP  - \(split.start)")
                if let end = split.end { lines.append("EP  - \(end)") }
            }
            if !r.normalizedDOI.isEmpty { lines.append("DO  - \(r.normalizedDOI)") }
            if !r.normalizedPMID.isEmpty { lines.append("AN  - \(r.normalizedPMID)") }
            if !r.url.isEmpty { lines.append("UR  - \(r.url)") }
            if !r.abstract.isEmpty { lines.append("AB  - \(r.abstract)") }
            for kw in r.keywords where !kw.isEmpty { lines.append("KW  - \(kw)") }
            if !r.publisher.isEmpty { lines.append("PB  - \(r.publisher)") }
            lines.append("ER  - ")
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    private static func exportBibTeX(_ records: [CitationRecord]) -> String {
        var usedKeys = Set<String>()
        return records.map { r in
            var key = r.resolvedCiteKey
            if usedKeys.contains(key) {
                var suffix = 2
                while usedKeys.contains("\(key)_\(suffix)") { suffix += 1 }
                key = "\(key)_\(suffix)"
            }
            usedKeys.insert(key)

            let bibType = bibType(for: r.type)
            var fields: [(String, String)] = []
            if !r.authors.isEmpty {
                fields.append(("author", r.authors.map { $0.familyCommaGiven }.joined(separator: " and ")))
            }
            if !r.title.isEmpty { fields.append(("title", "{\(r.title)}")) }
            if !r.journal.isEmpty {
                fields.append((bibType == "inproceedings" ? "booktitle" : "journal", r.journal))
            }
            if !r.year.isEmpty { fields.append(("year", r.year)) }
            if !r.volume.isEmpty { fields.append(("volume", r.volume)) }
            if !r.issue.isEmpty { fields.append(("number", r.issue)) }
            if !r.pages.isEmpty { fields.append(("pages", r.pages)) }
            if !r.normalizedDOI.isEmpty { fields.append(("doi", r.normalizedDOI)) }
            if !r.normalizedPMID.isEmpty { fields.append(("pmid", r.normalizedPMID)) }
            if !r.url.isEmpty { fields.append(("url", r.url)) }
            if !r.abstract.isEmpty { fields.append(("abstract", r.abstract)) }
            if !r.keywords.isEmpty { fields.append(("keywords", r.keywords.joined(separator: ", "))) }

            let body = fields.map { "  \($0.0) = {\($0.1)}" }.joined(separator: ",\n")
            return "@\(bibType){\(key),\n\(body)\n}"
        }.joined(separator: "\n\n") + "\n"
    }

    private static func exportEndNoteXML(_ records: [CitationRecord]) -> String {
        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<xml>",
            "  <records>"
        ]
        for (idx, r) in records.enumerated() {
            let refType = endNoteXMLType(for: r.type)
            lines.append("    <record>")
            lines.append("      <rec-number>\(idx + 1)</rec-number>")
            lines.append("      <ref-type name=\"\(refType.name)\">\(refType.code)</ref-type>")
            if !r.authors.isEmpty {
                lines.append("      <contributors><authors>")
                for a in r.authors { lines.append("        <author>\(escapeXML(a.familyCommaGiven))</author>") }
                lines.append("      </authors></contributors>")
            }
            lines.append("      <titles>")
            if !r.title.isEmpty { lines.append("        <title>\(escapeXML(r.title))</title>") }
            if !r.journal.isEmpty { lines.append("        <secondary-title>\(escapeXML(r.journal))</secondary-title>") }
            lines.append("      </titles>")
            if !r.journal.isEmpty {
                lines.append("      <periodical><full-title>\(escapeXML(r.journal))</full-title></periodical>")
            }
            if !r.pages.isEmpty { lines.append("      <pages>\(escapeXML(r.pages))</pages>") }
            if !r.volume.isEmpty { lines.append("      <volume>\(escapeXML(r.volume))</volume>") }
            if !r.issue.isEmpty { lines.append("      <number>\(escapeXML(r.issue))</number>") }
            if !r.year.isEmpty { lines.append("      <dates><year>\(escapeXML(r.year))</year></dates>") }
            if !r.normalizedDOI.isEmpty { lines.append("      <electronic-resource-num>\(escapeXML(r.normalizedDOI))</electronic-resource-num>") }
            if !r.normalizedPMID.isEmpty { lines.append("      <accession-num>\(escapeXML(r.normalizedPMID))</accession-num>") }
            if !r.abstract.isEmpty { lines.append("      <abstract>\(escapeXML(r.abstract))</abstract>") }
            if !r.keywords.isEmpty {
                lines.append("      <keywords>")
                for kw in r.keywords { lines.append("        <keyword>\(escapeXML(kw))</keyword>") }
                lines.append("      </keywords>")
            }
            if !r.url.isEmpty {
                lines.append("      <urls><related-urls><url>\(escapeXML(r.url))</url></related-urls></urls>")
            }
            lines.append("    </record>")
        }
        lines.append("  </records>")
        lines.append("</xml>")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func exportCSLJSON(_ records: [CitationRecord]) -> String {
        let items: [[String: Any]] = records.map { r in
            var obj: [String: Any] = ["id": r.resolvedCiteKey, "type": r.type]
            if !r.title.isEmpty { obj["title"] = r.title }
            if !r.journal.isEmpty { obj["container-title"] = r.journal }
            if !r.authors.isEmpty {
                obj["author"] = r.authors.map { a -> [String: String] in
                    var d: [String: String] = ["family": a.family]
                    if !a.given.isEmpty { d["given"] = a.given }
                    return d
                }
            }
            if let yr = Int(r.year.filter { $0.isNumber }.prefix(4)) {
                obj["issued"] = ["date-parts": [[yr]]]
            }
            if !r.volume.isEmpty { obj["volume"] = r.volume }
            if !r.issue.isEmpty { obj["issue"] = r.issue }
            if !r.pages.isEmpty { obj["page"] = r.pages }
            if !r.normalizedDOI.isEmpty { obj["DOI"] = r.normalizedDOI }
            if !r.normalizedPMID.isEmpty { obj["PMID"] = r.normalizedPMID }
            if !r.normalizedPMCID.isEmpty { obj["PMCID"] = r.normalizedPMCID }
            if !r.url.isEmpty { obj["URL"] = r.url }
            if !r.abstract.isEmpty { obj["abstract"] = r.abstract }
            return obj
        }
        guard let data = try? JSONSerialization.data(withJSONObject: items, options: [.prettyPrinted, .sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return "[]\n"
        }
        return json + "\n"
    }

    private static func exportENW(_ records: [CitationRecord]) -> String {
        records.map { r in
            var lines: [String] = ["%0 \(endNoteXMLType(for: r.type).name)"]
            if !r.title.isEmpty { lines.append("%T \(r.title)") }
            for a in r.authors { lines.append("%A \(a.familyCommaGiven)") }
            if !r.journal.isEmpty { lines.append("%J \(r.journal)") }
            if !r.year.isEmpty { lines.append("%D \(r.year)") }
            if !r.volume.isEmpty { lines.append("%V \(r.volume)") }
            if !r.issue.isEmpty { lines.append("%N \(r.issue)") }
            if !r.pages.isEmpty { lines.append("%P \(r.pages)") }
            if !r.normalizedDOI.isEmpty { lines.append("%R \(r.normalizedDOI)") }
            if !r.normalizedPMID.isEmpty { lines.append("%M \(r.normalizedPMID)") }
            if !r.url.isEmpty { lines.append("%U \(r.url)") }
            if !r.abstract.isEmpty { lines.append("%X \(r.abstract)") }
            for kw in r.keywords { lines.append("%K \(kw)") }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    private static func exportCSV(_ records: [CitationRecord]) -> String {
        var lines: [String] = [
            "\u{FEFF}CiteKey,Authors,Year,Title,Journal,Volume,Issue,Pages,DOI,PMID,PMCID,URL,Abstract"
        ]
        for r in records {
            let authorList = r.authors.map { $0.familyCommaGiven }.joined(separator: "; ")
            let cols = [
                r.resolvedCiteKey, authorList, r.year, r.title, r.journal,
                r.volume, r.issue, r.pages, r.normalizedDOI, r.normalizedPMID,
                r.normalizedPMCID, r.url, r.abstract
            ]
            lines.append(cols.map { escapeCSV($0) }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func exportMarkdownTable(_ records: [CitationRecord]) -> String {
        var lines: [String] = [
            "| # | Authors | Year | Title | Journal | DOI / Link |",
            "|---:|---|---:|---|---|---|"
        ]
        for (idx, r) in records.enumerated() {
            let auth: String
            if r.authors.isEmpty { auth = "—" }
            else if r.authors.count == 1 { auth = r.authors[0].family }
            else { auth = "\(r.authors[0].family) et al." }
            let linkCell: String
            if !r.normalizedDOI.isEmpty, let u = buildHTTPSURL(host: "doi.org", path: "/\(r.normalizedDOI)") {
                linkCell = "[\(r.normalizedDOI)](\(u.absoluteString))"
            } else if !r.normalizedPMID.isEmpty, let u = buildHTTPSURL(host: "pubmed.ncbi.nlm.nih.gov", path: "/\(r.normalizedPMID)/") {
                linkCell = "[PMID \(r.normalizedPMID)](\(u.absoluteString))"
            } else if !r.url.isEmpty {
                linkCell = "[Link](\(r.url))"
            } else {
                linkCell = "—"
            }
            lines.append("| \(idx + 1) | \(escapeMDCell(auth)) | \(r.year.isEmpty ? "—" : r.year) | \(escapeMDCell(r.title)) | \(escapeMDCell(r.journal)) | \(linkCell) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func exportReadingNoteMD(_ records: [CitationRecord]) -> String {
        records.map { r in
            let authorYAML = r.authors.map { "\"\($0.familyCommaGiven.replacingOccurrences(of: "\"", with: "\\\""))\"" }.joined(separator: ", ")
            let tagYAML = (["literature-note"] + r.keywords.prefix(6).map {
                $0.lowercased().replacingOccurrences(of: " ", with: "-")
            }).map { "\"\($0.replacingOccurrences(of: "\"", with: "\\\""))\"" }.joined(separator: ", ")

            var lines: [String] = [
                "---",
                "citekey: \(r.resolvedCiteKey)",
                "title: \"\(r.title.replacingOccurrences(of: "\"", with: "\\\""))\"",
                "authors: [\(authorYAML)]",
                "year: \(r.year.isEmpty ? "\"\"" : r.year)",
                "journal: \"\(r.journal.replacingOccurrences(of: "\"", with: "\\\""))\""
            ]
            if !r.normalizedDOI.isEmpty { lines.append("doi: \"\(r.normalizedDOI)\"") }
            if !r.normalizedPMID.isEmpty { lines.append("pmid: \"\(r.normalizedPMID)\"") }
            if !r.normalizedPMCID.isEmpty { lines.append("pmcid: \"\(r.normalizedPMCID)\"") }
            if let link = articleURL(for: r)?.absoluteString { lines.append("url: \"\(link)\"") }
            lines.append("tags: [\(tagYAML)]")
            lines.append("---")
            lines.append("")
            lines.append("# \(r.title.isEmpty ? r.resolvedCiteKey : r.title)")
            lines.append("")
            lines.append("**Citation (APA 7th):** \(formatSingle(r, style: .apa7, index: 1))")
            if let pdf = directPDFURL(for: r)?.absoluteString {
                lines.append("**Direct Open-Access PDF:** [Open PDF](\(pdf))")
            }
            lines.append("")
            if !r.abstract.isEmpty {
                lines.append("## Abstract")
                lines.append(r.abstract)
                lines.append("")
            }
            lines.append("## Key Findings")
            lines.append("- ")
            lines.append("")
            lines.append("## Methods & Limitations")
            lines.append("- ")
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    // MARK: - Internal Utilities

    private static func buildHTTPSURL(host: String, path: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = host
        comps.path = path
        return comps.url
    }

    private static func readTextFile(_ url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, encoding: .utf16))
            ?? (try? String(contentsOf: url, encoding: .isoLatin1))
    }

    private static func collapseWhitespace(_ str: String) -> String {
        str.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func normalizedTitleYearKey(title: String, year: String) -> String {
        let norm = title.lowercased().filter { $0.isLetter || $0.isNumber }
        guard norm.count >= 12 else { return "" }
        return "\(norm)|\(year.prefix(4))"
    }

    private static func splitPages(_ pages: String) -> (start: String, end: String?) {
        let cleaned = pages.replacingOccurrences(of: "--", with: "-").replacingOccurrences(of: "–", with: "-")
        let parts = cleaned.split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first else { return (pages, nil) }
        return (first, parts.count > 1 ? parts[1] : nil)
    }

    private static func risType(for csl: String) -> String {
        switch csl {
        case "book": "BOOK"
        case "chapter": "CHAP"
        case "paper-conference": "CONF"
        case "thesis": "THES"
        case "report": "RPRT"
        default: "JOUR"
        }
    }

    private static func bibType(for csl: String) -> String {
        switch csl {
        case "book": "book"
        case "chapter": "incollection"
        case "paper-conference": "inproceedings"
        case "thesis": "phdthesis"
        case "report": "techreport"
        default: "article"
        }
    }

    private static func endNoteXMLType(for csl: String) -> (name: String, code: Int) {
        switch csl {
        case "book": ("Book", 6)
        case "chapter": ("Book Section", 5)
        case "paper-conference": ("Conference Paper", 47)
        case "thesis": ("Thesis", 32)
        case "report": ("Report", 27)
        default: ("Journal Article", 17)
        }
    }

    private static func escapeCSV(_ raw: String) -> String {
        if raw.contains(",") || raw.contains("\"") || raw.contains("\n") || raw.contains("\r") {
            return "\"\(raw.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return raw
    }

    private static func escapeMDCell(_ raw: String) -> String {
        raw.replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func escapeXML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
