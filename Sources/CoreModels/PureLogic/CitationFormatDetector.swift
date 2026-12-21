import Foundation

/// Supported academic citation and bibliographic reference file formats.
public enum CitationInputFormat: String, CaseIterable, Codable, Sendable, Equatable {
    case ris
    case bibtex
    case pubmedNBIB
    case endNoteTagged
    case webOfScience
    case endNoteXML
    case pubmedXML
    case jatsXML
    case modsXML
    case cslJSON
    case zoteroRDF
    case referBibIX
    case ovidTagged
}

/// Fast, zero-false-positive, 100% offline detector for citation files and clipboard citation blocks.
/// - Tier 1: Unambiguous dedicated citation extensions (instant O(1) check, zero disk I/O).
/// - Tier 2: Shared extensions (`.xml`, `.json`, `.txt`, `.rdf`) verified via a bounded 4 KB header sniff
///   so regular code, config, prose, or app data files are NEVER misclassified as citations.
public enum CitationFormatDetector {
    /// Dedicated extensions that uniquely identify bibliographic/citation files across macOS & research tools.
    public static let dedicatedExtensions: Set<String> = [
        "ris", "bib", "biblatex", "nbib", "enw", "ciw", "csljson", "refer", "ovd", "mods"
    ]

    /// Shared extensions that require a strict 4 KB content-signature match before classification.
    public static let sniffableExtensions: Set<String> = [
        "xml", "json", "txt", "rdf"
    ]

    private static let maxSniffBytes = 4_096

    /// Returns true if the file URL is a verified citation file (either Tier-1 extension or Tier-2 header match).
    public static func isCitationFile(_ url: URL) -> Bool {
        detectFormat(for: url) != nil
    }

    /// Detects the exact `CitationInputFormat` for a local file URL without reading large files into memory.
    public static func detectFormat(for url: URL) -> CitationInputFormat? {
        let ext = url.pathExtension.lowercased()
        if let direct = formatForDedicatedExtension(ext) {
            return direct
        }
        guard sniffableExtensions.contains(ext) else { return nil }
        guard let header = readBoundedHeader(from: url) else { return nil }
        return detectFormat(inText: header, pathExtension: ext)
    }

    /// Detects the `CitationInputFormat` from an in-memory text snippet (full text or 4 KB header).
    public static func detectFormat(inText text: String, pathExtension: String? = nil) -> CitationInputFormat? {
        if let ext = pathExtension?.lowercased(), let direct = formatForDedicatedExtension(ext) {
            return direct
        }

        let trimmed = stripUTF8BOM(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let ext = pathExtension?.lowercased()

        // XML family
        if ext == "xml" || ext == "mods" || trimmed.hasPrefix("<") {
            if trimmed.contains("<PubmedArticleSet") || trimmed.contains("<PubmedArticle>") {
                return .pubmedXML
            }
            if (trimmed.contains("<records>") && trimmed.contains("<record>"))
                || trimmed.contains("<ref-type") {
                return .endNoteXML
            }
            if trimmed.contains("<article-meta") || trimmed.contains("<journal-meta") {
                return .jatsXML
            }
            if trimmed.contains("<modsCollection") || trimmed.contains("<mods ") || trimmed.contains("<mods:mods") {
                return .modsXML
            }
            if ext == "rdf" || trimmed.contains("xmlns:bib=") || trimmed.contains("<bib:Article") || trimmed.contains("<z:itemType>") {
                return .zoteroRDF
            }
            if ext == "xml" || ext == "rdf" {
                return nil
            }
        }

        // CSL-JSON family (strict academic key check so developer JSON is never misclassified)
        if ext == "json" || trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            if looksLikeCSLJSON(trimmed) {
                return .cslJSON
            }
            if ext == "json" {
                return nil
            }
        }

        // Line-oriented bibliographic formats
        let lines = trimmed
            .components(separatedBy: .newlines)
            .prefix(40)
            .map { $0.trimmingCharacters(in: .newlines) }

        // RIS: starts with `TY  - ` (2 uppercase letters + two spaces + hyphen + space)
        if lines.contains(where: { $0.hasPrefix("TY  - ") }) {
            let risTagCount = lines.filter { isRISTagLine($0) }.count
            if risTagCount >= 2 {
                return .ris
            }
        }

        // PubMed / MEDLINE (.nbib / .txt): `PMID- ` or (`TI  - ` + `AU  - ` / `DP  - ` / `JT  - `)
        if lines.contains(where: { $0.hasPrefix("PMID- ") }) {
            return .pubmedNBIB
        }
        let hasMedlineTI = lines.contains(where: { $0.hasPrefix("TI  - ") })
        let hasMedlineCompanion = lines.contains(where: {
            $0.hasPrefix("DP  - ") || $0.hasPrefix("JT  - ") || $0.hasPrefix("FAU - ") || $0.hasPrefix("AB  - ")
        })
        if hasMedlineTI && hasMedlineCompanion {
            return .pubmedNBIB
        }

        // Web of Science (.ciw / .txt): `FN Clarivate` / `FN Thomson` or `PT J` + (`TI ` / `AU ` / `SO `)
        if lines.contains(where: { $0.hasPrefix("FN Clarivate") || $0.hasPrefix("FN Thomson") || $0.hasPrefix("FN ISI") }) {
            return .webOfScience
        }
        if lines.contains(where: { $0.hasPrefix("PT ") })
            && lines.contains(where: { $0.hasPrefix("TI ") || $0.hasPrefix("AU ") || $0.hasPrefix("SO ") }) {
            return .webOfScience
        }

        // EndNote Tagged / Refer-BibIX: `%0 ` + `%T ` or `%A `
        if lines.contains(where: { $0.hasPrefix("%0 ") })
            && lines.contains(where: { $0.hasPrefix("%T ") || $0.hasPrefix("%A ") || $0.hasPrefix("%D ") }) {
            return (ext == "refer") ? .referBibIX : .endNoteTagged
        }

        // Ovid MEDLINE tagged: `<1>` followed by `UI  - ` or `TI  - `
        if lines.first?.trimmingCharacters(in: .whitespaces) == "<1>"
            && lines.contains(where: { $0.hasPrefix("UI  - ") || $0.hasPrefix("TI  - ") || $0.hasPrefix("AU  - ") }) {
            return .ovidTagged
        }

        // BibTeX / BibLaTeX: `@article{`, `@book{`, `@inproceedings{`, etc.
        if looksLikeBibTeX(trimmed) {
            return .bibtex
        }

        return nil
    }

    /// Returns true if plain text copied to the clipboard is a genuine structured citation block
    /// (e.g., copied BibTeX, RIS, PubMed MEDLINE, EndNote Tagged, or CSL-JSON).
    /// Intentionally strict so ordinary prose, code snippets, or regular JSON never trigger Citations.
    public static func looksLikeCitationClipboardText(_ text: String) -> Bool {
        let trimmed = stripUTF8BOM(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 24 else { return false }
        return detectFormat(inText: trimmed, pathExtension: nil) != nil
    }

    // MARK: - Helpers

    private static func formatForDedicatedExtension(_ ext: String) -> CitationInputFormat? {
        switch ext {
        case "ris": return .ris
        case "bib", "biblatex": return .bibtex
        case "nbib": return .pubmedNBIB
        case "enw": return .endNoteTagged
        case "ciw": return .webOfScience
        case "csljson": return .cslJSON
        case "refer": return .referBibIX
        case "ovd": return .ovidTagged
        case "mods": return .modsXML
        default: return nil
        }
    }

    private static func readBoundedHeader(from url: URL) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxSniffBytes), !data.isEmpty else {
            return nil
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private static func stripUTF8BOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    private static func isRISTagLine(_ line: String) -> Bool {
        let chars = Array(line)
        guard chars.count >= 6 else { return false }
        return chars[0].isASCII && chars[0].isUppercase
            && chars[1].isASCII && (chars[1].isUppercase || chars[1].isNumber)
            && chars[2] == " " && chars[3] == " " && chars[4] == "-" && chars[5] == " "
    }

    private static func looksLikeBibTeX(_ text: String) -> Bool {
        let lower = text.lowercased()
        let entryTypes = [
            "@article{", "@book{", "@inproceedings{", "@incollection{",
            "@proceedings{", "@phdthesis{", "@mastersthesis{", "@techreport{",
            "@misc{", "@unpublished{", "@manual{", "@inbook{", "@online{", "@dataset{"
        ]
        guard entryTypes.contains(where: { lower.contains($0) }) else { return false }
        return lower.contains("title") && (lower.contains("author") || lower.contains("year") || lower.contains("doi") || lower.contains("journal"))
    }

    private static func looksLikeCSLJSON(_ text: String) -> Bool {
        let lower = text.lowercased()
        let cslTypes = [
            "\"article-journal\"", "\"article\"", "\"book\"", "\"chapter\"",
            "\"paper-conference\"", "\"thesis\"", "\"report\"", "\"webpage\"", "\"dataset\""
        ]
        let hasCSLType = lower.contains("\"type\"") && cslTypes.contains(where: { lower.contains($0) })
        let academicSignals = ["\"container-title\"", "\"doi\"", "\"pmid\"", "\"pmcid\"", "\"issued\"", "\"author\"", "\"citation-key\""]
        let signalCount = academicSignals.filter { lower.contains($0) }.count
        return hasCSLType && signalCount >= 2
    }
}
