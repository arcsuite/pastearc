import Foundation
import CoreModels

/// Pure, 100% offline Swift 6 parsers for all supported bibliographic & citation formats.
enum CitationParsers {

    static func parseRIS(_ text: String) -> [CitationRecord] {
        var records: [CitationRecord] = []
        var current = CitationRecord()
        var startPage = ""
        var endPage = ""
        var lastTag = ""

        func flush() {
            if !startPage.isEmpty {
                current.pages = endPage.isEmpty ? startPage : "\(startPage)-\(endPage)"
            }
            if current.isMeaningful {
                records.append(current)
            }
            current = CitationRecord()
            startPage = ""
            endPage = ""
            lastTag = ""
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.count >= 6 {
                let chars = Array(line)
                if chars[0].isASCII && chars[0].isUppercase
                    && chars[1].isASCII && (chars[1].isUppercase || chars[1].isNumber)
                    && chars[2] == " " && chars[3] == " " && chars[4] == "-" {
                    let tag = String(chars[0...1])
                    let value = line.count > 6 ? String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces) : ""
                    lastTag = tag
                    switch tag {
                    case "TY":
                        if current.isMeaningful { flush() }
                        current.type = cslType(fromRIS: value)
                    case "ER":
                        flush()
                    case "TI", "T1":
                        if current.title.isEmpty { current.title = value }
                    case "AU", "A1":
                        if let author = CitationAuthor.parse(value) { current.authors.append(author) }
                    case "JO", "JF", "T2", "JA":
                        if current.journal.isEmpty || tag == "JF" { current.journal = value }
                    case "PY", "Y1":
                        if current.year.isEmpty { current.year = extractYear(from: value) }
                    case "VL":
                        current.volume = value
                    case "IS":
                        current.issue = value
                    case "SP":
                        startPage = value
                    case "EP":
                        endPage = value
                    case "DO":
                        current.doi = value
                    case "AN":
                        if value.allSatisfy({ $0.isNumber }) { current.pmid = value }
                    case "UR", "L2":
                        if current.url.isEmpty { current.url = value }
                    case "AB", "N2":
                        current.abstract = current.abstract.isEmpty ? value : "\(current.abstract) \(value)"
                    case "KW":
                        if !value.isEmpty { current.keywords.append(value) }
                    case "PB":
                        current.publisher = value
                    default:
                        break
                    }
                    continue
                }
            }
            let cont = line.trimmingCharacters(in: .whitespaces)
            if !cont.isEmpty {
                if lastTag == "AB" || lastTag == "N2" {
                    current.abstract += " \(cont)"
                } else if lastTag == "TI" || lastTag == "T1" {
                    current.title += " \(cont)"
                }
            }
        }
        flush()
        return records
    }

    static func parsePubMedMEDLINE(_ text: String) -> [CitationRecord] {
        var records: [CitationRecord] = []
        var current = CitationRecord(type: "article-journal")
        var fullAuthors: [CitationAuthor] = []
        var shortAuthors: [CitationAuthor] = []
        var lastTag = ""

        func flush() {
            current.authors = fullAuthors.isEmpty ? shortAuthors : fullAuthors
            if current.isMeaningful {
                records.append(current)
            }
            current = CitationRecord(type: "article-journal")
            fullAuthors = []
            shortAuthors = []
            lastTag = ""
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if current.isMeaningful { flush() }
                continue
            }
            if line.hasPrefix("      ") {
                let cont = line.trimmingCharacters(in: .whitespaces)
                switch lastTag {
                case "TI": current.title += " \(cont)"
                case "AB": current.abstract += " \(cont)"
                case "JT": current.journal += " \(cont)"
                default: break
                }
                continue
            }
            guard let dashRange = line.range(of: "- ") else { continue }
            let tag = String(line[..<dashRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let value = String(line[dashRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            lastTag = tag

            switch tag {
            case "PMID", "UI":
                if !current.pmid.isEmpty && current.isMeaningful { flush() }
                current.pmid = value.filter { $0.isNumber }
            case "PMC":
                current.pmcid = value
            case "TI":
                current.title = current.title.isEmpty ? value : "\(current.title) \(value)"
            case "FAU":
                if let a = CitationAuthor.parse(value) { fullAuthors.append(a) }
            case "AU":
                if let a = CitationAuthor.parse(value) { shortAuthors.append(a) }
            case "JT":
                current.journal = value
            case "TA":
                if current.journal.isEmpty { current.journal = value }
            case "DP":
                if current.year.isEmpty { current.year = extractYear(from: value) }
            case "VI":
                current.volume = value
            case "IP":
                current.issue = value
            case "PG":
                current.pages = value
            case "AB":
                current.abstract = current.abstract.isEmpty ? value : "\(current.abstract) \(value)"
            case "OT", "MH":
                let cleanKW = value.replacingOccurrences(of: "*", with: "")
                if !cleanKW.isEmpty { current.keywords.append(cleanKW) }
            case "LID", "AID":
                if value.lowercased().contains("[doi]") {
                    current.doi = value.replacingOccurrences(of: "[doi]", with: "", options: .caseInsensitive)
                        .trimmingCharacters(in: .whitespaces)
                }
            default:
                break
            }
        }
        flush()
        return records
    }

    static func parseEndNoteTagged(_ text: String) -> [CitationRecord] {
        var records: [CitationRecord] = []
        var current = CitationRecord()
        var lastTag = ""

        func flush() {
            if current.isMeaningful { records.append(current) }
            current = CitationRecord()
            lastTag = ""
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if current.isMeaningful { flush() }
                continue
            }
            if line.hasPrefix("%"), line.count >= 3 {
                let idx = line.index(line.startIndex, offsetBy: 1)
                let tag = String(line[idx])
                let value = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                lastTag = tag
                switch tag {
                case "0":
                    if current.isMeaningful { flush() }
                    current.type = value.lowercased().contains("book") ? "book" : "article-journal"
                case "T": current.title = value
                case "A":
                    if let a = CitationAuthor.parse(value) { current.authors.append(a) }
                case "J", "B":
                    if current.journal.isEmpty { current.journal = value }
                case "D": current.year = extractYear(from: value)
                case "V": current.volume = value
                case "N": current.issue = value
                case "P": current.pages = value
                case "R": current.doi = value
                case "M":
                    if value.allSatisfy({ $0.isNumber }) { current.pmid = value }
                case "U": current.url = value
                case "X": current.abstract = current.abstract.isEmpty ? value : "\(current.abstract) \(value)"
                case "K":
                    let kws = value.components(separatedBy: CharacterSet(charactersIn: ";,")).map { $0.trimmingCharacters(in: .whitespaces) }
                    current.keywords.append(contentsOf: kws.filter { !$0.isEmpty })
                case "I": current.publisher = value
                default: break
                }
            } else if lastTag == "X" {
                current.abstract += " \(line.trimmingCharacters(in: .whitespaces))"
            } else if lastTag == "T" {
                current.title += " \(line.trimmingCharacters(in: .whitespaces))"
            }
        }
        flush()
        return records
    }

    static func parseWebOfScience(_ text: String) -> [CitationRecord] {
        var records: [CitationRecord] = []
        var current = CitationRecord(type: "article-journal")
        var fullAuthors: [CitationAuthor] = []
        var shortAuthors: [CitationAuthor] = []
        var startPage = ""
        var endPage = ""
        var lastTag = ""

        func flush() {
            current.authors = fullAuthors.isEmpty ? shortAuthors : fullAuthors
            if !startPage.isEmpty {
                current.pages = endPage.isEmpty ? startPage : "\(startPage)-\(endPage)"
            }
            if current.isMeaningful { records.append(current) }
            current = CitationRecord(type: "article-journal")
            fullAuthors = []
            shortAuthors = []
            startPage = ""
            endPage = ""
            lastTag = ""
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line == "ER" || line.hasPrefix("ER ") {
                flush()
                continue
            }
            if line.hasPrefix("   ") {
                let cont = line.trimmingCharacters(in: .whitespaces)
                switch lastTag {
                case "AF": if let a = CitationAuthor.parse(cont) { fullAuthors.append(a) }
                case "AU": if let a = CitationAuthor.parse(cont) { shortAuthors.append(a) }
                case "TI": current.title += " \(cont)"
                case "AB": current.abstract += " \(cont)"
                case "SO": current.journal += " \(cont)"
                default: break
                }
                continue
            }
            guard line.count >= 3 else { continue }
            let chars = Array(line)
            guard chars[0].isUppercase && chars[1].isUppercase && chars[2] == " " else { continue }
            let tag = String(chars[0...1])
            let value = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            lastTag = tag
            switch tag {
            case "AF": if let a = CitationAuthor.parse(value) { fullAuthors.append(a) }
            case "AU": if let a = CitationAuthor.parse(value) { shortAuthors.append(a) }
            case "TI": current.title = value
            case "SO": current.journal = value
            case "PY": current.year = extractYear(from: value)
            case "VL": current.volume = value
            case "IS": current.issue = value
            case "BP": startPage = value
            case "EP": endPage = value
            case "DI": current.doi = value
            case "PM": current.pmid = value.filter { $0.isNumber }
            case "AB": current.abstract = value
            case "DE":
                current.keywords.append(contentsOf: value.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            default: break
            }
        }
        flush()
        return records
    }

    static func parseBibTeX(_ text: String) -> [CitationRecord] {
        var records: [CitationRecord] = []
        let chars = Array(text)
        var i = 0
        let n = chars.count

        while i < n {
            guard chars[i] == "@" else { i += 1; continue }
            i += 1
            let typeStart = i
            while i < n && chars[i].isLetter { i += 1 }
            let entryType = String(chars[typeStart..<i]).lowercased()
            while i < n && chars[i].isWhitespace { i += 1 }
            guard i < n, (chars[i] == "{" || chars[i] == "(") else { continue }
            let openChar = chars[i]
            let closeChar: Character = (openChar == "{") ? "}" : ")"
            i += 1

            var depth = 1
            let bodyStart = i
            while i < n && depth > 0 {
                if chars[i] == openChar { depth += 1 }
                else if chars[i] == closeChar { depth -= 1 }
                i += 1
            }
            let bodyEnd = max(bodyStart, i - 1)
            if entryType == "comment" || entryType == "preamble" || entryType == "string" {
                continue
            }
            let body = String(chars[bodyStart..<bodyEnd])
            if let record = parseBibTeXEntryBody(entryType: entryType, body: body) {
                records.append(record)
            }
        }
        return records
    }

    private static func parseBibTeXEntryBody(entryType: String, body: String) -> CitationRecord? {
        guard let firstComma = body.firstIndex(of: ",") else { return nil }
        let citeKey = String(body[..<firstComma]).trimmingCharacters(in: .whitespacesAndNewlines)
        let fieldsStr = String(body[body.index(after: firstComma)...])

        var fields: [String: String] = [:]
        let chars = Array(fieldsStr)
        var i = 0
        let n = chars.count

        while i < n {
            while i < n && (chars[i].isWhitespace || chars[i] == ",") { i += 1 }
            let keyStart = i
            while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_" || chars[i] == "-") { i += 1 }
            let key = String(chars[keyStart..<i]).lowercased()
            while i < n && chars[i].isWhitespace { i += 1 }
            guard i < n && chars[i] == "=" else {
                while i < n && chars[i] != "," { i += 1 }
                continue
            }
            i += 1
            while i < n && chars[i].isWhitespace { i += 1 }
            guard i < n else { break }

            let value: String
            if chars[i] == "{" {
                i += 1
                var depth = 1
                let valStart = i
                while i < n && depth > 0 {
                    if chars[i] == "{" { depth += 1 }
                    else if chars[i] == "}" { depth -= 1 }
                    i += 1
                }
                value = String(chars[valStart..<max(valStart, i - 1)])
            } else if chars[i] == "\"" {
                i += 1
                let valStart = i
                while i < n {
                    if chars[i] == "\"" && (i == valStart || chars[i - 1] != "\\") { break }
                    i += 1
                }
                value = String(chars[valStart..<i])
                if i < n { i += 1 }
            } else {
                let valStart = i
                while i < n && chars[i] != "," && chars[i] != "\n" && chars[i] != "\r" { i += 1 }
                value = String(chars[valStart..<i])
            }

            if !key.isEmpty {
                fields[key] = cleanBibValue(value)
            }
        }

        var record = CitationRecord(type: cslType(fromBib: entryType), citeKey: citeKey)
        if let rawAuthors = fields["author"] {
            record.authors = rawAuthors.components(separatedBy: " and ").compactMap { CitationAuthor.parse($0) }
        }
        record.title = fields["title"] ?? ""
        record.journal = fields["journal"] ?? fields["journaltitle"] ?? fields["booktitle"] ?? ""
        record.year = extractYear(from: fields["year"] ?? fields["date"] ?? "")
        record.volume = fields["volume"] ?? ""
        record.issue = fields["number"] ?? fields["issue"] ?? ""
        record.pages = (fields["pages"] ?? "").replacingOccurrences(of: "--", with: "-")
        record.doi = fields["doi"] ?? ""
        record.pmid = (fields["pmid"] ?? "").filter { $0.isNumber }
        record.pmcid = fields["pmcid"] ?? ""
        record.arxivID = fields["eprint"] ?? ""
        record.url = fields["url"] ?? ""
        record.abstract = fields["abstract"] ?? ""
        record.publisher = fields["publisher"] ?? ""
        if let kw = fields["keywords"] {
            record.keywords = kw.components(separatedBy: CharacterSet(charactersIn: ",;"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return record.isMeaningful ? record : nil
    }

    static func parseCSLJSON(_ text: String) -> [CitationRecord] {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }
        let objects: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            objects = arr
        } else if let dict = json as? [String: Any] {
            objects = [dict]
        } else {
            return []
        }

        return objects.compactMap { obj in
            var r = CitationRecord()
            r.type = (obj["type"] as? String) ?? "article-journal"
            r.citeKey = (obj["id"] as? String) ?? (obj["citation-key"] as? String) ?? ""
            r.title = (obj["title"] as? String) ?? ""
            r.journal = (obj["container-title"] as? String) ?? ""
            r.volume = stringifyJSONValue(obj["volume"])
            r.issue = stringifyJSONValue(obj["issue"])
            r.pages = (obj["page"] as? String) ?? ""
            r.doi = (obj["DOI"] as? String) ?? (obj["doi"] as? String) ?? ""
            r.pmid = stringifyJSONValue(obj["PMID"] ?? obj["pmid"])
            r.pmcid = (obj["PMCID"] as? String) ?? (obj["pmcid"] as? String) ?? ""
            r.url = (obj["URL"] as? String) ?? (obj["url"] as? String) ?? ""
            r.abstract = (obj["abstract"] as? String) ?? ""
            r.publisher = (obj["publisher"] as? String) ?? ""

            if let issued = obj["issued"] as? [String: Any],
               let parts = issued["date-parts"] as? [[Any]],
               let firstYear = parts.first?.first {
                r.year = extractYear(from: stringifyJSONValue(firstYear))
            }
            if let authorArr = obj["author"] as? [[String: Any]] {
                r.authors = authorArr.compactMap { a in
                    if let family = a["family"] as? String, !family.isEmpty {
                        return CitationAuthor(family: family, given: (a["given"] as? String) ?? "")
                    }
                    if let literal = a["literal"] as? String {
                        return CitationAuthor.parse(literal)
                    }
                    return nil
                }
            }
            return r.isMeaningful ? r : nil
        }
    }

    static func parseEndNoteXML(_ text: String) -> [CitationRecord] {
        extractXMLBlocks(named: "record", in: text).compactMap { block in
            var r = CitationRecord()
            r.title = firstXMLTagContent("title", in: block) ?? ""
            r.journal = firstXMLTagContent("full-title", in: block)
                ?? firstXMLTagContent("secondary-title", in: block)
                ?? ""
            r.year = extractYear(from: firstXMLTagContent("year", in: block) ?? "")
            r.volume = firstXMLTagContent("volume", in: block) ?? ""
            r.issue = firstXMLTagContent("number", in: block) ?? ""
            r.pages = firstXMLTagContent("pages", in: block) ?? ""
            r.doi = firstXMLTagContent("electronic-resource-num", in: block) ?? ""
            r.pmid = (firstXMLTagContent("accession-num", in: block) ?? "").filter { $0.isNumber }
            r.abstract = firstXMLTagContent("abstract", in: block) ?? ""
            r.url = firstXMLTagContent("url", in: block) ?? ""
            r.authors = allXMLTagContents("author", in: block).compactMap { CitationAuthor.parse($0) }
            r.keywords = allXMLTagContents("keyword", in: block)
            return r.isMeaningful ? r : nil
        }
    }

    static func parsePubMedXML(_ text: String) -> [CitationRecord] {
        extractXMLBlocks(named: "PubmedArticle", in: text).compactMap { block in
            var r = CitationRecord(type: "article-journal")
            r.pmid = (firstXMLTagContent("PMID", in: block) ?? "").filter { $0.isNumber }
            r.title = firstXMLTagContent("ArticleTitle", in: block) ?? ""
            r.journal = firstXMLTagContent("Title", in: block)
                ?? firstXMLTagContent("ISOAbbreviation", in: block)
                ?? ""
            r.year = extractYear(from: firstXMLTagContent("Year", in: block) ?? "")
            r.volume = firstXMLTagContent("Volume", in: block) ?? ""
            r.issue = firstXMLTagContent("Issue", in: block) ?? ""
            r.pages = firstXMLTagContent("MedlinePgn", in: block) ?? ""
            r.abstract = allXMLTagContents("AbstractText", in: block).joined(separator: " ")

            r.authors = extractXMLBlocks(named: "Author", in: block).compactMap { ab in
                guard let last = firstXMLTagContent("LastName", in: ab), !last.isEmpty else { return nil }
                let fore = firstXMLTagContent("ForeName", in: ab) ?? firstXMLTagContent("Initials", in: ab) ?? ""
                return CitationAuthor(family: last, given: fore)
            }
            if let doiMatch = block.range(of: #"<ArticleId\s+IdType="doi"[^>]*>([^<]+)</ArticleId>"#, options: .regularExpression) {
                r.doi = stripXMLTags(String(block[doiMatch]))
            }
            if let pmcMatch = block.range(of: #"<ArticleId\s+IdType="pmc"[^>]*>([^<]+)</ArticleId>"#, options: .regularExpression) {
                r.pmcid = stripXMLTags(String(block[pmcMatch]))
            }
            return r.isMeaningful ? r : nil
        }
    }

    static func parseJATSXML(_ text: String) -> [CitationRecord] {
        var r = CitationRecord(type: "article-journal")
        r.title = firstXMLTagContent("article-title", in: text) ?? ""
        r.journal = firstXMLTagContent("journal-title", in: text) ?? ""
        r.year = extractYear(from: firstXMLTagContent("year", in: text) ?? "")
        r.volume = firstXMLTagContent("volume", in: text) ?? ""
        r.issue = firstXMLTagContent("issue", in: text) ?? ""
        let fpage = firstXMLTagContent("fpage", in: text) ?? ""
        let lpage = firstXMLTagContent("lpage", in: text) ?? ""
        r.pages = lpage.isEmpty ? fpage : "\(fpage)-\(lpage)"
        r.abstract = firstXMLTagContent("abstract", in: text) ?? ""
        if let doiMatch = text.range(of: #"<article-id\s+pub-id-type="doi"[^>]*>([^<]+)</article-id>"#, options: .regularExpression) {
            r.doi = stripXMLTags(String(text[doiMatch]))
        }
        if let pmidMatch = text.range(of: #"<article-id\s+pub-id-type="pmid"[^>]*>([^<]+)</article-id>"#, options: .regularExpression) {
            r.pmid = stripXMLTags(String(text[pmidMatch])).filter { $0.isNumber }
        }
        r.authors = extractXMLBlocks(named: "contrib", in: text).compactMap { cb in
            guard let sur = firstXMLTagContent("surname", in: cb), !sur.isEmpty else { return nil }
            let given = firstXMLTagContent("given-names", in: cb) ?? ""
            return CitationAuthor(family: sur, given: given)
        }
        return r.isMeaningful ? [r] : []
    }

    static func parseMODSXML(_ text: String) -> [CitationRecord] {
        let blocks = extractXMLBlocks(named: "mods", in: text)
        let targets = blocks.isEmpty ? [text] : blocks
        return targets.compactMap { block in
            var r = CitationRecord()
            r.title = firstXMLTagContent("title", in: block) ?? ""
            r.year = extractYear(from: firstXMLTagContent("dateIssued", in: block) ?? "")
            r.abstract = firstXMLTagContent("abstract", in: block) ?? ""
            if let doi = CitationEngine.extractDOIOrPMID(fromText: block).doi { r.doi = doi }
            return r.isMeaningful ? r : nil
        }
    }

    static func parseZoteroRDF(_ text: String) -> [CitationRecord] {
        var r = CitationRecord()
        r.title = firstXMLTagContent("dc:title", in: text) ?? ""
        r.year = extractYear(from: firstXMLTagContent("dc:date", in: text) ?? "")
        r.abstract = firstXMLTagContent("dcterms:abstract", in: text) ?? ""
        if let doi = CitationEngine.extractDOIOrPMID(fromText: text).doi { r.doi = doi }
        return r.isMeaningful ? [r] : []
    }

    // MARK: - Helpers

    private static func extractYear(from text: String) -> String {
        if let range = text.range(of: #"\b(18|19|20|21)\d{2}\b"#, options: .regularExpression) {
            return String(text[range])
        }
        return ""
    }

    private static func cleanBibValue(_ raw: String) -> String {
        raw.replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .replacingOccurrences(of: "\\&", with: "&")
            .replacingOccurrences(of: "\\%", with: "%")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func cslType(fromRIS ris: String) -> String {
        switch ris.uppercased() {
        case "JOUR", "EJOUR", "JFULL": "article-journal"
        case "BOOK", "EBOOK": "book"
        case "CHAP", "ECHAP": "chapter"
        case "CONF", "CPAPER": "paper-conference"
        case "THES": "thesis"
        case "RPRT": "report"
        default: "article-journal"
        }
    }

    private static func cslType(fromBib bib: String) -> String {
        switch bib {
        case "book": "book"
        case "incollection", "inbook": "chapter"
        case "inproceedings", "conference": "paper-conference"
        case "phdthesis", "mastersthesis": "thesis"
        case "techreport": "report"
        default: "article-journal"
        }
    }

    private static func stringifyJSONValue(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    private static func extractXMLBlocks(named tag: String, in text: String) -> [String] {
        let pattern = "<\(tag)(?:\\s[^>]*)?>[\\s\\S]*?</\(tag)>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        return matches.map { nsText.substring(with: $0.range) }
    }

    private static func firstXMLTagContent(_ tag: String, in text: String) -> String? {
        allXMLTagContents(tag, in: text).first
    }

    private static func allXMLTagContents(_ tag: String, in text: String) -> [String] {
        let escaped = NSRegularExpression.escapedPattern(for: tag)
        let pattern = "<\(escaped)(?:\\s[^>]*)?>([\\s\\S]*?)</\(escaped)>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        return matches.compactMap { match in
            guard match.numberOfRanges >= 2 else { return nil }
            let inner = nsText.substring(with: match.range(at: 1))
            let cleaned = decodeXMLEntities(stripXMLTags(inner)).trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        }
    }

    private static func stripXMLTags(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }

    private static func decodeXMLEntities(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
