import Foundation

/// Contract for offline content intelligence, lens inspection, and non-destructive transformations.
public protocol ContentAnalyzing: Sendable {
    func apply(_ transformation: TextTransformation, to input: String) -> String
    func applyPipeline(_ transformations: [TextTransformation], to input: String) -> String
    func replaceRegex(pattern: String, with template: String, in input: String, caseInsensitive: Bool) throws -> String
    func detectColor(in input: String) -> ColorValue?
    func inspect(_ input: String) -> ContentLensReport
}
