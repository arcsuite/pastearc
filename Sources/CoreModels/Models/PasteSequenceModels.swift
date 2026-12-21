import CoreGraphics
import Foundation

/// Delimiter inserted or typed automatically between items in a Paste Sequence.
public enum SequenceDelimiter: String, CaseIterable, Identifiable, Codable, Sendable {
    case none
    case tab
    case enter
    case blankLine
    case space
    case comma
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "None"
        case .tab: "Tab ⇥"
        case .enter: "Enter ↵"
        case .blankLine: "Blank Line"
        case .space: "Space"
        case .comma: "Comma"
        case .custom: "Custom…"
        }
    }

    public func shortBadge(customString: String = " | ") -> String {
        switch self {
        case .none: return "—"
        case .tab: return "⇥ Tab"
        case .enter: return "↵ Enter"
        case .blankLine: return "↵↵"
        case .space: return "␣"
        case .comma: return ","
        case .custom:
            let trimmed = customString.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Custom" : String(trimmed.prefix(6))
        }
    }

    public var shortBadge: String {
        shortBadge(customString: " | ")
    }

    public func stringSeparator(customString: String = " | ") -> String {
        switch self {
        case .none: ""
        case .tab: "\t"
        case .enter: "\n"
        case .blankLine: "\n\n"
        case .space: " "
        case .comma: ", "
        case .custom: customString
        }
    }

    public var stringSeparator: String {
        stringSeparator(customString: " | ")
    }

    /// Keystroke sequence to fire between steps when pasting live into multi-field forms.
    public var keystrokeCodes: [CGKeyCode] {
        switch self {
        case .none, .comma, .custom: []
        case .tab: [0x30]           // kVK_Tab
        case .enter: [0x24]         // kVK_Return
        case .blankLine: [0x24, 0x24]
        case .space: [0x31]         // kVK_Space
        }
    }
}

/// Non-clipboard control action that can be placed directly between Paste Sequence steps.
public enum SequenceActionStep: String, CaseIterable, Identifiable, Codable, Sendable {
    case tab
    case doubleTab
    case enter
    case downArrow
    case delay300ms

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tab: "Press Tab ⇥"
        case .doubleTab: "Press Tab × 2"
        case .enter: "Press Enter ↵"
        case .downArrow: "Down Arrow ↓"
        case .delay300ms: "Pause 300ms"
        }
    }

    public var shortLabel: String {
        switch self {
        case .tab: "Tab ⇥"
        case .doubleTab: "Tab ×2"
        case .enter: "Enter ↵"
        case .downArrow: "Down ↓"
        case .delay300ms: "Wait 0.3s"
        }
    }

    public var symbolName: String {
        switch self {
        case .tab, .doubleTab: "arrow.right.to.line"
        case .enter: "return"
        case .downArrow: "arrow.down"
        case .delay300ms: "clock"
        }
    }

    public var keystrokeCodes: [CGKeyCode] {
        switch self {
        case .tab: [0x30]
        case .doubleTab: [0x30, 0x30]
        case .enter: [0x24]
        case .downArrow: [0x7D] // kVK_DownArrow
        case .delay300ms: []
        }
    }

    public var delayMilliseconds: Int {
        switch self {
        case .delay300ms: 300
        default: 0
        }
    }
}

/// Discriminated payload for a single step inside a Paste Sequence.
public enum SequenceStepKind: Codable, Equatable, Sendable {
    case clip(ClipItem)
    case action(SequenceActionStep)
}

/// A single step inside a Paste Sequence — either a Clip (with optional label, inline override,
/// per-step transform, plain-text toggle, and per-gap delimiter override) or a Control Action.
public struct SequenceStep: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var kind: SequenceStepKind
    public var customLabel: String?
    public var overrideText: String?
    public var transformRawValue: String?
    public var forcePlainText: Bool
    public var gapDelimiterOverride: SequenceDelimiter?

    public init(
        id: UUID = UUID(),
        clip: ClipItem,
        customLabel: String? = nil,
        overrideText: String? = nil,
        transformRawValue: String? = nil,
        forcePlainText: Bool = false,
        gapDelimiterOverride: SequenceDelimiter? = nil
    ) {
        self.id = id
        self.kind = .clip(clip)
        self.customLabel = customLabel
        self.overrideText = overrideText
        self.transformRawValue = transformRawValue
        self.forcePlainText = forcePlainText
        self.gapDelimiterOverride = gapDelimiterOverride
    }

    public init(
        id: UUID = UUID(),
        action: SequenceActionStep,
        customLabel: String? = nil
    ) {
        self.id = id
        self.kind = .action(action)
        self.customLabel = customLabel
        self.overrideText = nil
        self.transformRawValue = nil
        self.forcePlainText = false
        self.gapDelimiterOverride = nil
    }

    public var clipItem: ClipItem? {
        if case .clip(let item) = kind { return item }
        return nil
    }

    public var actionStep: SequenceActionStep? {
        if case .action(let act) = kind { return act }
        return nil
    }

    public var displayPreview: String {
        if let label = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        switch kind {
        case .clip(let item):
            let raw = overrideText ?? item.title ?? item.plainTextPreview
            return raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        case .action(let action):
            return action.shortLabel
        }
    }

    public var effectiveText: String? {
        switch kind {
        case .clip(let item):
            return overrideText ?? item.plainTextPreview
        case .action:
            return nil
        }
    }
}

public enum SequenceOrderMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case fifo
    case lifo

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fifo: "Queue (1→N)"
        case .lifo: "Reverse (N→1)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .fifo: "1→N"
        case .lifo: "N→1"
        }
    }
}

public enum SequencePace: String, CaseIterable, Identifiable, Codable, Sendable {
    case fast
    case balanced
    case safe

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fast: "Fast (45ms)"
        case .balanced: "Balanced (95ms)"
        case .safe: "Safe (180ms)"
        }
    }

    public var stepDelayMs: Int {
        switch self {
        case .fast: 45
        case .balanced: 95
        case .safe: 180
        }
    }
}

public enum SequenceHUDPosition: String, CaseIterable, Identifiable, Codable, Sendable {
    case topCenter
    case bottomCenter
    case topRight
    case topLeft
    case bottomRight

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .topCenter: "Top Center"
        case .bottomCenter: "Bottom Center"
        case .topRight: "Top Right"
        case .topLeft: "Top Left"
        case .bottomRight: "Bottom Right"
        }
    }
}

public enum SequenceHUDDensity: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard
    case compact

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: "Standard HUD"
        case .compact: "Compact Pill"
        }
    }
}

public enum SequenceBundleFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case numberedList
    case bulletList
    case markdownTable
    case jsonArray

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .numberedList: "Numbered List (1. 2. 3.)"
        case .bulletList: "Bullet List (•)"
        case .markdownTable: "Markdown Table"
        case .jsonArray: "JSON Array"
        }
    }
}

/// Reusable saved Paste Sequence preset ("Recipe" or "Form-Fill Template") persisted locally offline.
public struct SavedSequencePreset: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var symbolName: String
    public var steps: [SequenceStep]
    public var delimiter: SequenceDelimiter
    public var customDelimiter: String
    public var removeAfterPaste: Bool
    public var alwaysPlainText: Bool
    public var orderMode: SequenceOrderMode
    public var isFormFillTemplate: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        symbolName: String = "list.number",
        steps: [SequenceStep],
        delimiter: SequenceDelimiter = .tab,
        customDelimiter: String = " | ",
        removeAfterPaste: Bool = false,
        alwaysPlainText: Bool = false,
        orderMode: SequenceOrderMode = .fifo,
        isFormFillTemplate: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.steps = steps
        self.delimiter = delimiter
        self.customDelimiter = customDelimiter
        self.removeAfterPaste = removeAfterPaste
        self.alwaysPlainText = alwaysPlainText
        self.orderMode = orderMode
        self.isFormFillTemplate = isFormFillTemplate
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, symbolName, steps, delimiter, customDelimiter
        case removeAfterPaste, alwaysPlainText, orderMode, isFormFillTemplate, createdAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName) ?? "list.number"
        steps = try c.decode([SequenceStep].self, forKey: .steps)
        delimiter = try c.decodeIfPresent(SequenceDelimiter.self, forKey: .delimiter) ?? .tab
        customDelimiter = try c.decodeIfPresent(String.self, forKey: .customDelimiter) ?? " | "
        removeAfterPaste = try c.decodeIfPresent(Bool.self, forKey: .removeAfterPaste) ?? false
        alwaysPlainText = try c.decodeIfPresent(Bool.self, forKey: .alwaysPlainText) ?? false
        orderMode = try c.decodeIfPresent(SequenceOrderMode.self, forKey: .orderMode) ?? .fifo
        isFormFillTemplate = try c.decodeIfPresent(Bool.self, forKey: .isFormFillTemplate) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

/// Editable labeled field row used when authoring a Reusable Form-Fill Sequence.
public struct FormFillFieldDraft: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var label: String
    public var value: String

    public init(id: UUID = UUID(), label: String = "", value: String = "") {
        self.id = id
        self.label = label
        self.value = value
    }
}

/// Built-in starter blueprints that pre-populate labeled rows in the Form-Fill Sequence creator.
public enum FormFillStarterBlueprint: String, CaseIterable, Identifiable, Sendable {
    case contactRegistration
    case dailyReport

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .contactRegistration: "Registration / Contact"
        case .dailyReport: "Daily Status"
        }
    }

    public var defaultPresetName: String {
        switch self {
        case .contactRegistration: "My Registration Form"
        case .dailyReport: "Daily Status Report"
        }
    }

    public var symbolName: String {
        switch self {
        case .contactRegistration: "person.text.rectangle"
        case .dailyReport: "checklist"
        }
    }

    public var defaultDelimiter: SequenceDelimiter {
        switch self {
        case .contactRegistration: .tab
        case .dailyReport: .enter
        }
    }

    public var starterFields: [FormFillFieldDraft] {
        switch self {
        case .contactRegistration:
            return [
                FormFillFieldDraft(label: "Full Name", value: ""),
                FormFillFieldDraft(label: "Email", value: ""),
                FormFillFieldDraft(label: "Phone", value: ""),
                FormFillFieldDraft(label: "Address", value: "")
            ]
        case .dailyReport:
            return [
                FormFillFieldDraft(label: "Completed", value: ""),
                FormFillFieldDraft(label: "In Progress", value: ""),
                FormFillFieldDraft(label: "Blockers", value: "")
            ]
        }
    }
}

public struct SequencePresetArchive: Codable, Sendable {
    public let version: Int
    public let exportedAt: Date
    public let presets: [SavedSequencePreset]

    public init(presets: [SavedSequencePreset], version: Int = 1, exportedAt: Date = Date()) {
        self.version = version
        self.exportedAt = exportedAt
        self.presets = presets
    }
}

/// Pure, deterministic splitter that turns multi-line text, CSV/TSV matrices, or delimited lists into Paste Sequence steps.
public enum SequenceSmartSplitter {
    public static func split(text: String, sourceAppName: String? = nil) -> [SequenceStep] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let lines = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // 1. Matrix detection (TSV or CSV with >= 2 rows & >= 2 columns) -> cell-by-cell with Tab + Enter at row end!
        if lines.count >= 2 {
            let tabCounts = lines.map { $0.components(separatedBy: "\t").count }
            if let firstCols = tabCounts.first, firstCols >= 2, tabCounts.allSatisfy({ $0 == firstCols }) {
                return buildMatrixSteps(lines: lines, separator: "\t", sourceAppName: sourceAppName)
            }
            let commaCounts = lines.map { $0.components(separatedBy: ",").count }
            if let firstCols = commaCounts.first, firstCols >= 2, commaCounts.allSatisfy({ $0 == firstCols }) {
                return buildMatrixSteps(lines: lines, separator: ",", sourceAppName: sourceAppName)
            }
            // 2. Multi-line plain list -> one step per line
            return lines.enumerated().map { idx, line in
                makeTextStep(line, index: idx, sourceAppName: sourceAppName, gapOverride: nil)
            }
        }

        // 3. Single-line delimited list (tab, semicolon, or comma with >= 2 tokens)
        for sep in ["\t", ";", ","] {
            let parts = trimmed
                .components(separatedBy: sep)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if parts.count >= 2 {
                return parts.enumerated().map { idx, part in
                    makeTextStep(part, index: idx, sourceAppName: sourceAppName, gapOverride: nil)
                }
            }
        }

        return [makeTextStep(trimmed, index: 0, sourceAppName: sourceAppName, gapOverride: nil)]
    }

    private static func buildMatrixSteps(lines: [String], separator: String, sourceAppName: String?) -> [SequenceStep] {
        var result: [SequenceStep] = []
        var counter = 0
        for (rowIdx, line) in lines.enumerated() {
            let cells = line.components(separatedBy: separator).map { $0.trimmingCharacters(in: .whitespaces) }
            for (colIdx, cell) in cells.enumerated() {
                let isLastCol = (colIdx == cells.count - 1)
                let isLastRow = (rowIdx == lines.count - 1)
                let gapOverride: SequenceDelimiter? = isLastCol ? (isLastRow ? nil : .enter) : .tab
                result.append(makeTextStep(cell, index: counter, sourceAppName: sourceAppName, gapOverride: gapOverride))
                counter += 1
            }
        }
        return result
    }

    private static func makeTextStep(
        _ value: String,
        index: Int,
        sourceAppName: String?,
        gapOverride: SequenceDelimiter?
    ) -> SequenceStep {
        let clip = ClipItem(
            contentHash: "seq-split-\(index)-\(UUID().uuidString.prefix(8))",
            kind: .plainText,
            plainTextPreview: value,
            sourceAppName: sourceAppName ?? "Smart Split",
            payloadByteSize: value.utf8.count
        )
        return SequenceStep(clip: clip, gapDelimiterOverride: gapOverride)
    }
}

/// Formats an entire Paste Sequence into a single structured clipboard bundle.
public enum SequenceBundleFormatter {
    public static func format(texts: [String], format: SequenceBundleFormat) -> String {
        let cleaned = texts.map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return "" }
        switch format {
        case .numberedList:
            return cleaned.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        case .bulletList:
            return cleaned.map { "• \($0)" }.joined(separator: "\n")
        case .markdownTable:
            var rows = ["| # | Item |", "| --- | --- |"]
            for (idx, text) in cleaned.enumerated() {
                let escaped = text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
                rows.append("| \(idx + 1) | \(escaped) |")
            }
            return rows.joined(separator: "\n")
        case .jsonArray:
            if let data = try? JSONEncoder().encode(cleaned),
               let json = String(data: data, encoding: .utf8) {
                return json
            }
            return "[]"
        }
    }
}
