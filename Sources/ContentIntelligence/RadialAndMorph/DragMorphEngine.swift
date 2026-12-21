import Foundation
import CoreModels

/// Morph-on-Drag transformation rules triggered when holding Option (⌥) or Shift (⇧) while dragging a clip.
public enum DragMorphModifier: Sendable, Equatable {
    case none
    case optionSmartMorph
    case shiftPlainText
}

public enum DragMorphEngine {
    /// Transforms text payload on the fly during Drag & Drop based on held modifier keys.
    public static func morphedText(
        for item: ClipItem,
        modifier: DragMorphModifier,
        analyzer: any ContentAnalyzing = DefaultContentAnalyzer()
    ) -> String {
        switch modifier {
        case .none:
            return item.plainTextPreview
        case .shiftPlainText:
            return analyzer.apply(.trimWhitespace, to: item.plainTextPreview)
        case .optionSmartMorph:
            let report = analyzer.inspect(item.plainTextPreview)
            if report.cleanedURL != nil {
                return analyzer.apply(.stripURLTrackers, to: item.plainTextPreview)
            }
            if report.isTabular {
                return analyzer.apply(.tabularToMarkdown, to: item.plainTextPreview)
            }
            if report.detectedLanguage == .json {
                return analyzer.apply(.prettyPrintJSON, to: item.plainTextPreview)
            }
            if report.detectedLanguage == .sql {
                return analyzer.apply(.formatSQL, to: item.plainTextPreview)
            }
            if let color = report.detectedColor {
                return color.oklchString
            }
            return analyzer.apply(.trimWhitespace, to: item.plainTextPreview)
        }
    }
}
