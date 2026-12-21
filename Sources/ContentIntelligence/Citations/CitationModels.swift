import Foundation
import CoreModels

/// Normalized author representation across all bibliographic formats.
public struct CitationAuthor: Sendable, Equatable, Codable, Hashable {
    public var family: String
    public var given: String

    public init(family: String, given: String = "") {
        self.family = family.trimmingCharacters(in: .whitespacesAndNewlines)
        self.given = given.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses common author strings: "Smith, John A." or "John A. Smith" or "Smith JA".
    public static func parse(_ raw: String) -> CitationAuthor? {
        let cleaned = raw
            .replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if let commaIdx = cleaned.firstIndex(of: ",") {
            let family = String(cleaned[..<commaIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let given = String(cleaned[cleaned.index(after: commaIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !family.isEmpty {
                return CitationAuthor(family: family, given: given)
            }
        }

        let parts = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard parts.count >= 2 else {
            return CitationAuthor(family: cleaned, given: "")
        }

        if let last = parts.last,
           last.count >= 1, last.count <= 3,
           last.allSatisfy({ $0.isASCII && $0.isUppercase }) {
            let family = parts.dropLast().joined(separator: " ")
            return CitationAuthor(family: family, given: last)
        }

        let family = parts.last ?? cleaned
        let given = parts.dropLast().joined(separator: " ")
        return CitationAuthor(family: family, given: given)
    }

    public var compactInitials: String {
        let tokens = given
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
        if tokens.count == 1, let only = tokens.first, only.count <= 3, only.allSatisfy({ $0.isUppercase }) {
            return String(only)
        }
        return tokens.compactMap { $0.first.map { String($0).uppercased() } }.joined()
    }

    public var dottedInitials: String {
        let chars = Array(compactInitials)
        guard !chars.isEmpty else { return "" }
        return chars.map { "\($0)." }.joined(separator: " ")
    }

    public var familyCommaGiven: String {
        given.isEmpty ? family : "\(family), \(given)"
    }
}

/// Unified, format-agnostic bibliographic record used across all parsers, exporters, formatters, and deduplicators.
public struct CitationRecord: Sendable, Equatable, Codable {
    public var type: String
    public var citeKey: String
    public var authors: [CitationAuthor]
    public var title: String
    public var journal: String
    public var year: String
    public var volume: String
    public var issue: String
    public var pages: String
    public var doi: String
    public var pmid: String
    public var pmcid: String
    public var arxivID: String
    public var url: String
    public var abstract: String
    public var keywords: [String]
    public var publisher: String
    public var sourceFileName: String?

    public init(
        type: String = "article-journal",
        citeKey: String = "",
        authors: [CitationAuthor] = [],
        title: String = "",
        journal: String = "",
        year: String = "",
        volume: String = "",
        issue: String = "",
        pages: String = "",
        doi: String = "",
        pmid: String = "",
        pmcid: String = "",
        arxivID: String = "",
        url: String = "",
        abstract: String = "",
        keywords: [String] = [],
        publisher: String = "",
        sourceFileName: String? = nil
    ) {
        self.type = type
        self.citeKey = citeKey
        self.authors = authors
        self.title = title
        self.journal = journal
        self.year = year
        self.volume = volume
        self.issue = issue
        self.pages = pages
        self.doi = doi
        self.pmid = pmid
        self.pmcid = pmcid
        self.arxivID = arxivID
        self.url = url
        self.abstract = abstract
        self.keywords = keywords
        self.publisher = publisher
        self.sourceFileName = sourceFileName
    }

    public var resolvedCiteKey: String {
        if !citeKey.isEmpty { return citeKey }
        let rawSurname = authors.first?.family ?? "ref"
        let surname = rawSurname.filter { $0.isASCII && $0.isLetter }.lowercased()
        let yr = year.filter { $0.isNumber }.prefix(4)
        let stopWords: Set<String> = ["the", "a", "an", "of", "in", "on", "for", "and", "to", "with", "from", "by", "study", "analysis"]
        let titleWord = title
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .first(where: { $0.count >= 4 && !stopWords.contains($0) }) ?? "work"
        let prefix = surname.isEmpty ? "ref" : surname
        let yearPart = yr.isEmpty ? "nd" : String(yr)
        return "\(prefix)\(yearPart)\(titleWord)"
    }

    public var normalizedDOI: String {
        var cleaned = doi.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["https://doi.org/", "http://doi.org/", "https://dx.doi.org/", "http://dx.doi.org/", "doi:", "DOI:"]
        for prefix in prefixes where cleaned.lowercased().hasPrefix(prefix.lowercased()) {
            cleaned = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ".,;()[]<>"))
    }

    public var normalizedPMID: String {
        pmid.filter { $0.isNumber }
    }

    public var normalizedPMCID: String {
        let upper = pmcid.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.isEmpty else { return "" }
        if upper.hasPrefix("PMC") {
            let digits = upper.dropFirst(3).filter { $0.isNumber }
            return digits.isEmpty ? "" : "PMC\(digits)"
        }
        let digits = upper.filter { $0.isNumber }
        return digits.isEmpty ? "" : "PMC\(digits)"
    }

    public var isMeaningful: Bool {
        !title.isEmpty || !normalizedDOI.isEmpty || !normalizedPMID.isEmpty || !authors.isEmpty
    }
}

/// Offline citation formatting styles.
public enum CitationStyle: String, CaseIterable, Codable, Sendable {
    case apa7
    case vancouver
    case ama
    case ieee
    case harvard
    case chicago
    case inText
    case pandocKey

    public var displayName: String {
        switch self {
        case .apa7: "APA 7th"
        case .vancouver: "Vancouver"
        case .ama: "AMA 11th"
        case .ieee: "IEEE"
        case .harvard: "Harvard"
        case .chicago: "Chicago"
        case .inText: "In-Text"
        case .pandocKey: "Pandoc [@key]"
        }
    }
}

/// Offline bibliographic file export formats.
public enum CitationExportFormat: String, CaseIterable, Codable, Sendable {
    case ris
    case bibtex
    case endNoteXML
    case cslJSON
    case enw
    case csv
    case markdownTable
    case readingNoteMD

    public var fileExtension: String {
        switch self {
        case .ris: "ris"
        case .bibtex: "bib"
        case .endNoteXML: "xml"
        case .cslJSON: "csljson"
        case .enw: "enw"
        case .csv: "csv"
        case .markdownTable: "md"
        case .readingNoteMD: "md"
        }
    }
}

/// Result of multi-file PRISMA-aware merge & deduplication.
public struct CitationMergeResult: Sendable, Equatable {
    public let uniqueRecords: [CitationRecord]
    public let totalInputCount: Int
    public let duplicatesRemoved: Int
    public let perSourceCounts: [(sourceName: String, count: Int)]

    public static func == (lhs: CitationMergeResult, rhs: CitationMergeResult) -> Bool {
        lhs.uniqueRecords == rhs.uniqueRecords
            && lhs.totalInputCount == rhs.totalInputCount
            && lhs.duplicatesRemoved == rhs.duplicatesRemoved
            && lhs.perSourceCounts.count == rhs.perSourceCounts.count
    }

    public var prismaSummary: String {
        let sourceBreakdown = perSourceCounts
            .map { "\($0.sourceName): \($0.count)" }
            .joined(separator: ", ")
        var lines: [String] = [
            "PRISMA Deduplication Summary",
            "Total Records Identified: \(totalInputCount)"
        ]
        if !sourceBreakdown.isEmpty {
            lines.append("Sources: \(sourceBreakdown)")
        }
        lines.append("Duplicates Removed: \(duplicatesRemoved)")
        lines.append("Unique Records Remaining: \(uniqueRecords.count)")
        return lines.joined(separator: "\n")
    }
}

/// Quality & completeness audit of a citation file or batch.
public struct CitationAuditReport: Sendable, Equatable {
    public let recordCount: Int
    public let earliestYear: Int?
    public let latestYear: Int?
    public let missingDOICount: Int
    public let missingAbstractCount: Int
    public let missingAuthorCount: Int
    public let internalDuplicateCount: Int

    public var summaryText: String {
        var parts: [String] = ["References: \(recordCount)"]
        if let minY = earliestYear, let maxY = latestYear {
            parts.append(minY == maxY ? "Year: \(minY)" : "Years: \(minY)–\(maxY)")
        }
        parts.append("With DOI: \(recordCount - missingDOICount)/\(recordCount)")
        parts.append("With Abstract: \(recordCount - missingAbstractCount)/\(recordCount)")
        if missingAuthorCount > 0 {
            parts.append("Missing Author: \(missingAuthorCount)")
        }
        if internalDuplicateCount > 0 {
            parts.append("Internal Duplicates: \(internalDuplicateCount)")
        }
        return parts.joined(separator: " · ")
    }
}
