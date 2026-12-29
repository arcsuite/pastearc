import Foundation

/// Offline, zero-dependency `.xlsx` table extractor using macOS `/usr/bin/unzip` + `Foundation.XMLParser`.
/// Parses `xl/sharedStrings.xml` and `xl/worksheets/sheet1.xml` into clean rows, Markdown tables, or plain TSV text.
public enum XLSXTableExtractor {
    private static let maxFileSizeBytes = 15_000_000
    private static let maxUncompressedEntryBytes = 16_000_000
    private static let maxColumns = 64

    /// Extracts rows from the first worksheet (`xl/worksheets/sheet1.xml`) of an `.xlsx` workbook.
    public static func extractRows(from url: URL, maxRows: Int = 500) -> [[String]]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxFileSizeBytes {
            return nil
        }

        guard let sheetData = readZipEntry(archiveURL: url, entryPath: "xl/worksheets/sheet1.xml"),
              !sheetData.isEmpty else {
            return nil
        }

        let sharedStrings: [String]
        if let sstData = readZipEntry(archiveURL: url, entryPath: "xl/sharedStrings.xml"), !sstData.isEmpty {
            let sstParser = SharedStringsParser()
            let xml = XMLParser(data: sstData)
            xml.delegate = sstParser
            xml.parse()
            sharedStrings = sstParser.strings
        } else {
            sharedStrings = []
        }

        let sheetParser = WorksheetParser(sharedStrings: sharedStrings, maxRows: maxRows, maxColumns: maxColumns)
        let xml = XMLParser(data: sheetData)
        xml.delegate = sheetParser
        xml.parse()

        let nonEmpty = sheetParser.rows.filter { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return nonEmpty.isEmpty ? nil : nonEmpty
    }

    /// Formats the first worksheet of an `.xlsx` file as a GitHub-flavored Markdown table.
    public static func extractMarkdownTable(from url: URL, maxRows: Int = 500) -> String? {
        guard let rows = extractRows(from: url, maxRows: maxRows), !rows.isEmpty else { return nil }
        let colCount = min(maxColumns, rows.map(\.count).max() ?? 0)
        guard colCount > 0 else { return nil }

        func normalizeRow(_ row: [String]) -> String {
            var cells: [String] = []
            cells.reserveCapacity(colCount)
            for idx in 0..<colCount {
                let raw = idx < row.count ? row[idx] : ""
                let escaped = raw
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "|", with: "\\|")
                    .trimmingCharacters(in: .whitespaces)
                cells.append(escaped)
            }
            return "| " + cells.joined(separator: " | ") + " |"
        }

        var lines: [String] = []
        lines.reserveCapacity(rows.count + 1)
        lines.append(normalizeRow(rows[0]))
        lines.append("| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |")
        for row in rows.dropFirst() {
            lines.append(normalizeRow(row))
        }
        return lines.joined(separator: "\n")
    }

    /// Formats the first worksheet of an `.xlsx` file as clean tab-separated plain text.
    public static func extractPlainText(from url: URL, maxRows: Int = 500) -> String? {
        guard let rows = extractRows(from: url, maxRows: maxRows), !rows.isEmpty else { return nil }
        return rows
            .map { row in
                row.map {
                    $0.replacingOccurrences(of: "\t", with: " ")
                        .replacingOccurrences(of: "\r\n", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                }.joined(separator: "\t")
            }
            .joined(separator: "\n")
    }

    private static func readZipEntry(archiveURL: URL, entryPath: String) -> Data? {
        let safeArchivePath = archiveURL.standardizedFileURL.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", safeArchivePath, entryPath]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            var data = Data()
            let reader = outPipe.fileHandleForReading
            while true {
                let chunk = try reader.read(upToCount: 65_536) ?? Data()
                if chunk.isEmpty { break }
                data.append(chunk)
                if data.count > maxUncompressedEntryBytes {
                    process.terminate()
                    process.waitUntilExit()
                    return nil
                }
            }
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        } catch {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            return nil
        }
    }

    private final class SharedStringsParser: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var inSI = false
        private var inT = false
        private var currentSI = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if elementName == "si" {
                inSI = true
                currentSI = ""
            } else if inSI && elementName == "t" {
                inT = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inSI && inT {
                currentSI.append(string)
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "t" {
                inT = false
            } else if elementName == "si" {
                strings.append(currentSI)
                inSI = false
            }
        }
    }

    private final class WorksheetParser: NSObject, XMLParserDelegate {
        let sharedStrings: [String]
        let maxRows: Int
        let maxColumns: Int
        var rows: [[String]] = []

        private var inRow = false
        private var currentRow: [String] = []
        private var currentCellType: String = ""
        private var currentCellColIndex: Int?
        private var captureText = false
        private var currentCellBuffer = ""

        init(sharedStrings: [String], maxRows: Int, maxColumns: Int) {
            self.sharedStrings = sharedStrings
            self.maxRows = maxRows
            self.maxColumns = maxColumns
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if elementName == "row" {
                if rows.count >= maxRows {
                    parser.abortParsing()
                    return
                }
                inRow = true
                currentRow = []
            } else if inRow && elementName == "c" {
                currentCellType = attributeDict["t"] ?? ""
                currentCellColIndex = attributeDict["r"].flatMap(Self.columnIndex(fromCellRef:))
                currentCellBuffer = ""
                captureText = false
            } else if inRow && (elementName == "v" || elementName == "t") {
                captureText = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if captureText {
                currentCellBuffer.append(string)
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "v" || elementName == "t" {
                captureText = false
            } else if inRow && elementName == "c" {
                let resolvedValue: String
                if currentCellType == "s", let idx = Int(currentCellBuffer.trimmingCharacters(in: .whitespacesAndNewlines)),
                   sharedStrings.indices.contains(idx) {
                    resolvedValue = sharedStrings[idx]
                } else {
                    resolvedValue = currentCellBuffer
                }

                let targetCol = currentCellColIndex ?? currentRow.count
                if targetCol < maxColumns {
                    while currentRow.count < targetCol {
                        currentRow.append("")
                    }
                    if targetCol == currentRow.count {
                        currentRow.append(resolvedValue)
                    } else {
                        currentRow[targetCol] = resolvedValue
                    }
                }
                currentCellColIndex = nil
                currentCellType = ""
                currentCellBuffer = ""
            } else if elementName == "row" {
                if !currentRow.isEmpty {
                    rows.append(currentRow)
                }
                inRow = false
            }
        }

        private static func columnIndex(fromCellRef ref: String) -> Int? {
            var col = 0
            var foundLetter = false
            for scalar in ref.unicodeScalars {
                if scalar.value >= 65 && scalar.value <= 90 { // A-Z
                    col = col * 26 + Int(scalar.value - 64)
                    foundLetter = true
                } else if scalar.value >= 97 && scalar.value <= 122 { // a-z
                    col = col * 26 + Int(scalar.value - 96)
                    foundLetter = true
                } else {
                    break
                }
            }
            return foundLetter ? max(0, col - 1) : nil
        }
    }
}
