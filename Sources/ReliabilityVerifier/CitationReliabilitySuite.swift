import Foundation
import CoreModels
import ContentIntelligence

/// Suite 15: Citations Shake Wheel Category — Zero-False-Positive Detector,
/// Multi-Format Parsing & Round-Trip Export, Offline Styles, Browser Handoff URLs,
/// PRISMA 3-Stage Deduplication, PDF->DOI Bridge & v4->v5 Config Migration.
@MainActor
func runCitationReliabilitySuite(check: (Bool, String) -> Void) throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pastearc-verifier-citations-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // MARK: - 15A: Zero-False-Positive File & Clipboard Detection

    let risContent = """
    TY  - JOUR
    TI  - Offline Bibliographic Workflows for Systematic Reviews
    AU  - Smith, Jane A.
    AU  - Doe, John B.
    JO  - Journal of Medical Informatics
    PY  - 2026
    VL  - 42
    IS  - 3
    SP  - 118
    EP  - 126
    DO  - 10.1000/jmi.2026.042
    AN  - 39876543
    AB  - A systematic evaluation of offline citation management workflows.
    KW  - Systematic Review
    KW  - PRISMA
    ER  - 
    """

    let bibContent = """
    @article{smith2026offline,
      author = {Smith, Jane A. and Doe, John B.},
      title = {{Offline Bibliographic Workflows for Systematic Reviews}},
      journal = {Journal of Medical Informatics},
      year = {2026},
      volume = {42},
      number = {3},
      pages = {118--126},
      doi = {10.1000/jmi.2026.042},
      pmid = {39876543},
      abstract = {A systematic evaluation of offline citation management workflows.}
    }
    """

    let nbibContent = """
    PMID- 39876543
    OWN - NLM
    TI  - Offline Bibliographic Workflows for Systematic Reviews.
    AB  - A systematic evaluation of offline citation management workflows.
    FAU - Smith, Jane A
    FAU - Doe, John B
    DP  - 2026 Mar
    JT  - Journal of Medical Informatics
    VI  - 42
    IP  - 3
    PG  - 118-126
    LID - 10.1000/jmi.2026.042 [doi]
    PMC - PMC11223344
    """

    let endNoteXMLContent = """
    <?xml version="1.0" encoding="UTF-8"?>
    <xml><records><record>
      <contributors><authors><author>Lee, Sarah K.</author></authors></contributors>
      <titles><title>Clinical Trial Randomization Methods</title><secondary-title>Lancet Digital Health</secondary-title></titles>
      <dates><year>2025</year></dates>
      <volume>7</volume><number>2</number><pages>80-92</pages>
      <electronic-resource-num>10.1016/ldh.2025.007</electronic-resource-num>
      <accession-num>38765432</accession-num>
      <abstract>Evaluating stratified block randomization in multicenter trials.</abstract>
    </record></records></xml>
    """

    let cslJSONContent = """
    [
      {
        "id": "patel2024meta",
        "type": "article-journal",
        "title": "Meta-Analysis of Diagnostic Accuracy Studies",
        "container-title": "BMJ Evidence-Based Medicine",
        "author": [{"family": "Patel", "given": "Rajan"}],
        "issued": {"date-parts": [[2024]]},
        "volume": "29",
        "issue": "4",
        "page": "210-218",
        "DOI": "10.1136/bmjebm-2024-112233"
      }
    ]
    """

    let risURL = tempDir.appendingPathComponent("scopus.ris")
    let bibURL = tempDir.appendingPathComponent("scholar.bib")
    let nbibURL = tempDir.appendingPathComponent("pubmed.nbib")
    let enXMLURL = tempDir.appendingPathComponent("endnote.xml")
    let cslURL = tempDir.appendingPathComponent("zotero.json")
    let medlineTxtURL = tempDir.appendingPathComponent("pubmed-export.txt")

    // Ordinary non-citation files (MUST NOT trigger false positives)
    let pkgJSONURL = tempDir.appendingPathComponent("package.json")
    let configXMLURL = tempDir.appendingPathComponent("config.xml")
    let notesTxtURL = tempDir.appendingPathComponent("meeting-notes.txt")

    try risContent.write(to: risURL, atomically: true, encoding: .utf8)
    try bibContent.write(to: bibURL, atomically: true, encoding: .utf8)
    try nbibContent.write(to: nbibURL, atomically: true, encoding: .utf8)
    try endNoteXMLContent.write(to: enXMLURL, atomically: true, encoding: .utf8)
    try cslJSONContent.write(to: cslURL, atomically: true, encoding: .utf8)
    try nbibContent.write(to: medlineTxtURL, atomically: true, encoding: .utf8)

    try "{\"name\":\"pastearc\",\"version\":\"1.0.0\",\"type\":\"module\",\"scripts\":{\"build\":\"swift build\"}}"
        .write(to: pkgJSONURL, atomically: true, encoding: .utf8)
    try "<?xml version=\"1.0\"?><configuration><window width=\"1200\" height=\"800\"/><theme>dark</theme></configuration>"
        .write(to: configXMLURL, atomically: true, encoding: .utf8)
    try "Meeting notes for Friday:\n- Review UI animations\n- Check performance metrics\n- Ship v1.0\n"
        .write(to: notesTxtURL, atomically: true, encoding: .utf8)

    check(CitationFormatDetector.detectFormat(for: risURL) == .ris, "CitationDetector: detects .ris")
    check(CitationFormatDetector.detectFormat(for: bibURL) == .bibtex, "CitationDetector: detects .bib")
    check(CitationFormatDetector.detectFormat(for: nbibURL) == .pubmedNBIB, "CitationDetector: detects .nbib")
    check(CitationFormatDetector.detectFormat(for: enXMLURL) == .endNoteXML, "CitationDetector: detects EndNote .xml via 4KB header sniff")
    check(CitationFormatDetector.detectFormat(for: cslURL) == .cslJSON, "CitationDetector: detects CSL-JSON .json via schema sniff")
    check(CitationFormatDetector.detectFormat(for: medlineTxtURL) == .pubmedNBIB, "CitationDetector: detects PubMed MEDLINE inside .txt")

    // Zero-false-positive negative checks
    check(!CitationFormatDetector.isCitationFile(pkgJSONURL), "CitationDetector Zero-FP: regular package.json is NOT a citation")
    check(!CitationFormatDetector.isCitationFile(configXMLURL), "CitationDetector Zero-FP: regular config.xml is NOT a citation")
    check(!CitationFormatDetector.isCitationFile(notesTxtURL), "CitationDetector Zero-FP: regular meeting-notes.txt is NOT a citation")

    check(RadialFileSubType.classify(fileURLStrings: [risURL.absoluteString]) == .citationSingle, "CitationRouting: single .ris classifies as .citationSingle")
    check(RadialFileSubType.classify(fileURLStrings: [risURL.absoluteString, bibURL.absoluteString]) == .citationBatch, "CitationRouting: multi-file citations classify as .citationBatch")
    check(RadialFileSubType.classify(fileURLStrings: [pkgJSONURL.absoluteString]) == .documentText, "CitationRouting Zero-FP: package.json stays .documentText")

    let bibClip = ClipItem(contentHash: "cit-bib-txt", kind: .plainText, plainTextPreview: bibContent)
    let normalProseClip = ClipItem(contentHash: "prose-1", kind: .plainText, plainTextPreview: "Hello world, this is a regular paragraph about macOS.")
    check(RadialWheelCategory.from(item: bibClip) == .citation, "CitationRouting: copied BibTeX clipboard text elevates to .citation wheel")
    check(RadialWheelCategory.from(item: normalProseClip) == .plainText, "CitationRouting Zero-FP: regular prose stays .plainText")

    // MARK: - 15B: Multi-Format Parsing & Round-Trip Export Fidelity

    let parsedRIS = CitationEngine.parse(url: risURL)
    let parsedBib = CitationEngine.parse(url: bibURL)
    let parsedNBIB = CitationEngine.parse(url: nbibURL)
    let parsedENXML = CitationEngine.parse(url: enXMLURL)
    let parsedCSL = CitationEngine.parse(url: cslURL)

    check(parsedRIS.count == 1 && parsedRIS[0].normalizedDOI == "10.1000/jmi.2026.042" && parsedRIS[0].authors.count == 2, "CitationParser: RIS parses title, 2 authors & DOI")
    check(parsedBib.count == 1 && parsedBib[0].year == "2026" && parsedBib[0].normalizedPMID == "39876543", "CitationParser: BibTeX parses year & PMID")
    check(parsedNBIB.count == 1 && parsedNBIB[0].normalizedPMCID == "PMC11223344", "CitationParser: PubMed NBIB parses PMCID")
    check(parsedENXML.count == 1 && parsedENXML[0].authors.first?.family == "Lee", "CitationParser: EndNote XML parses author & DOI")
    check(parsedCSL.count == 1 && parsedCSL[0].authors.first?.family == "Patel" && parsedCSL[0].year == "2024", "CitationParser: CSL-JSON parses author, year & DOI")

    // Round-trip verification across 5 bibliographic exchange formats
    for (format, inputFormat, label) in [
        (CitationExportFormat.ris, CitationInputFormat.ris, "RIS"),
        (CitationExportFormat.bibtex, CitationInputFormat.bibtex, "BibTeX"),
        (CitationExportFormat.endNoteXML, CitationInputFormat.endNoteXML, "EndNoteXML"),
        (CitationExportFormat.cslJSON, CitationInputFormat.cslJSON, "CSL-JSON"),
        (CitationExportFormat.enw, CitationInputFormat.endNoteTagged, "ENW")
    ] {
        let exported = CitationEngine.export(parsedRIS, format: format)
        let reparsed = CitationEngine.parse(text: exported, format: inputFormat)
        check(
            reparsed.count == 1
                && reparsed[0].year == "2026"
                && reparsed[0].normalizedDOI == "10.1000/jmi.2026.042"
                && reparsed[0].authors.first?.family == "Smith",
            "CitationRoundTrip [\(label)]: preserves author, year & DOI cleanly"
        )
    }

    // MARK: - 15C: Offline Citation Styles, Tables, Reading Notes & Audit

    let apa = CitationEngine.format(parsedRIS, style: .apa7)
    let vancouver = CitationEngine.format(parsedRIS, style: .vancouver)
    let ieee = CitationEngine.format(parsedRIS, style: .ieee)
    let inText = CitationEngine.format(parsedRIS, style: .inText)
    let pandoc = CitationEngine.format(parsedRIS, style: .pandocKey)

    check(apa.contains("Smith, J. A., & Doe, J. B. (2026).") && apa.contains("10.1000/jmi.2026.042"), "CitationStyle: APA 7th formats authors, year & DOI")
    check(vancouver.contains("Smith JA, Doe JB.") && vancouver.contains("2026;42(3):118-126."), "CitationStyle: Vancouver formats medical-science style accurately")
    check(ieee.hasPrefix("[1] J. A. Smith and J. B. Doe,"), "CitationStyle: IEEE formats numbered citation")
    check(inText == "(Smith & Doe, 2026)", "CitationStyle: In-Text produces (Smith & Doe, 2026)")
    check(pandoc.hasPrefix("[@") && pandoc.hasSuffix("]"), "CitationStyle: Pandoc produces [@citekey]")

    let csvOut = CitationEngine.export(parsedRIS, format: .csv)
    let mdTable = CitationEngine.export(parsedRIS, format: .markdownTable)
    let readingNote = CitationEngine.export(parsedRIS, format: .readingNoteMD)
    check(csvOut.hasPrefix("\u{FEFF}CiteKey,Authors,Year,Title") && csvOut.contains("10.1000/jmi.2026.042"), "CitationExport: CSV includes UTF-8 BOM & full columns")
    check(mdTable.contains("| # | Authors | Year | Title | Journal | DOI / Link |") && mdTable.contains("Smith et al."), "CitationExport: Markdown table formats cleanly")
    check(readingNote.hasPrefix("---\ncitekey:") && readingNote.contains("## Abstract") && readingNote.contains("## Key Findings"), "CitationExport: Reading Note MD includes YAML frontmatter & sections")

    let audit = CitationEngine.audit(parsedRIS)
    check(audit.recordCount == 1 && audit.missingDOICount == 0 && audit.missingAbstractCount == 0 && audit.earliestYear == 2026, "CitationAudit: computes accurate completeness stats")

    // MARK: - 15D: Offline Browser Handoff URLs & PDF -> DOI Extractor

    let articleURL = CitationEngine.articleURL(for: parsedNBIB[0])
    let directPDF = CitationEngine.directPDFURL(for: parsedNBIB[0])
    let scholarURL = CitationEngine.googleScholarURL(for: parsedNBIB[0])
    check(articleURL?.host == "doi.org" && articleURL?.path == "/10.1000/jmi.2026.042", "BrowserHandoff: articleURL resolves DOI to doi.org")
    check(directPDF?.host == "pmc.ncbi.nlm.nih.gov" && (directPDF?.path.hasPrefix("/articles/PMC11223344/pdf") ?? false), "BrowserHandoff: directPDFURL resolves PMCID to PMC OA PDF")
    check(scholarURL?.host == "scholar.google.com" && (scholarURL?.query?.contains("Smith") ?? false), "BrowserHandoff: googleScholarURL builds percent-encoded Scholar query")
    check(CitationEngine.directPDFURL(for: parsedRIS[0]) == nil, "BrowserHandoff: directPDFURL returns nil when no OA PDF is encoded")

    let pdfExtracted = CitationEngine.extractDOIOrPMID(fromText: "Published online 2026. DOI: 10.1056/NEJMoa2600123. PMID: 40123456. PMCID: PMC9988776.")
    check(pdfExtracted.doi == "10.1056/NEJMoa2600123" && pdfExtracted.pmid == "40123456" && pdfExtracted.pmcid == "PMC9988776", "PDFBridge: extracts DOI, PMID & PMCID from PDF text")

    // MARK: - 15E: PRISMA 3-Stage Merge & Deduplication

    // risURL + bibURL + nbibURL all share the same study (DOI + PMID duplicate), while enXMLURL & cslURL are 2 distinct studies -> 5 total, 2 duplicates removed, 3 unique
    let mergeResult = CitationEngine.mergeAndDeduplicate(urls: [risURL, bibURL, nbibURL, enXMLURL, cslURL])
    check(mergeResult.totalInputCount == 5, "PRISMA Merge: totalInputCount == 5")
    check(mergeResult.duplicatesRemoved == 2, "PRISMA Merge: removes 2 cross-database duplicates (got \(mergeResult.duplicatesRemoved))")
    check(mergeResult.uniqueRecords.count == 3, "PRISMA Merge: 3 unique records remain (got \(mergeResult.uniqueRecords.count))")
    check(mergeResult.prismaSummary.contains("Duplicates Removed: 2") && mergeResult.prismaSummary.contains("Unique Records Remaining: 3"), "PRISMA Merge: generates accurate PRISMA summary")

    // MARK: - 15F: Contextual Resolution, Capability Guards & v4 -> v5 Migration

    let config = RadialWheelConfiguration()
    let batchClip = ClipItem(
        contentHash: "cit-batch",
        kind: .file,
        plainTextPreview: "scopus.ris, scholar.bib",
        fileURLStrings: [risURL.absoluteString, bibURL.absoluteString]
    )
    let batchSlices = config.resolvedSlices(for: batchClip)
    check(batchSlices.contains(.citationMergeRIS) && !batchSlices.contains(.citationOpenArticle), "CitationContext: .citationBatch swaps Open Article -> Merge RIS")

    let clipboardSlices = config.resolvedSlices(for: bibClip)
    check(clipboardSlices.contains(.citationCopyDOIs) && !clipboardSlices.contains(.fileCopyPath), "CitationContext: clipboard citation text swaps Copy Path -> Copy DOIs")

    let pdfClip = ClipItem(contentHash: "pdf-doi", kind: .file, plainTextPreview: "paper.pdf", fileURLStrings: ["file:///tmp/paper.pdf"])
    let docxClip = ClipItem(contentHash: "docx-no-doi", kind: .file, plainTextPreview: "draft.docx", fileURLStrings: ["file:///tmp/draft.docx"])
    check(RadialActionCapabilityResolver.isEligible(.filePDFExtractDOI, for: pdfClip), "PDFBridge Capability: filePDFExtractDOI eligible on .pdf")
    check(!RadialActionCapabilityResolver.isEligible(.filePDFExtractDOI, for: docxClip), "PDFBridge Capability: filePDFExtractDOI rejected on .docx")

    // Verify v4 -> v5 migration preserves existing custom categories while seeding .citation
    if let testDefaults = UserDefaults(suiteName: "pastearc.verifier.citation.migration.\(UUID().uuidString)") {
        var v4Config = RadialWheelConfiguration()
        v4Config.slicesByKind.removeValue(forKey: RadialWheelCategory.citation.rawValue)
        let customImageSlices: [RadialMorphAction] = [.imageCopyOCR, .imageRemoveBackground, .imageConvertPNG, .imageResize50, .imageSaveAs, .universalPin]
        v4Config.slicesByKind[RadialWheelCategory.image.rawValue] = customImageSlices
        if let v4Data = try? JSONEncoder().encode(v4Config) {
            testDefaults.set(v4Data, forKey: "PasteArc.radialWheelConfiguration.v4")
        }
        let migrated = RadialWheelConfiguration.load(from: testDefaults)
        check(migrated.slices(for: RadialWheelCategory.image) == customImageSlices, "ConfigMigration v4->v5: preserves user's custom .image slices intact")
        check(migrated.slices(for: RadialWheelCategory.citation) == RadialWheelConfiguration.defaultSlices(for: .citation), "ConfigMigration v4->v5: seeds default .citation slices cleanly")
    } else {
        check(false, "ConfigMigration v4->v5: failed to create isolated UserDefaults suite")
    }

    print("✅ Suite 15 (Citations — Zero-FP Detector, 5-Format Round-Trip, Offline Styles, Browser Handoff, PRISMA Dedup, PDF->DOI & v4->v5 Migration): PASS")
}
