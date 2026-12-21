import Foundation

/// Pure, offline formatter for live Before → After transformation deltas shown in the Morphed Drag Pill.
public enum RadialMorphDeltaFormatter: Sendable {

    /// Formats a byte-size transformation delta, e.g. `"2.4 MB → 280 KB (-88%)"`.
    public static func formatByteDelta(before: Int, after: Int) -> String {
        let beforeStr = ByteCountFormatter.string(fromByteCount: Int64(max(0, before)), countStyle: .file)
        let afterStr = ByteCountFormatter.string(fromByteCount: Int64(max(0, after)), countStyle: .file)
        guard before > 0 else { return afterStr }
        let pct = Int(round((Double(after - before) / Double(before)) * 100.0))
        if pct == 0 {
            return "\(beforeStr) → \(afterStr)"
        }
        let sign = pct > 0 ? "+" : ""
        return "\(beforeStr) → \(afterStr) (\(sign)\(pct)%)"
    }

    /// Formats a character-count transformation delta, e.g. `"142 → 58 chars (-59%)"`.
    public static func formatCharDelta(before: Int, after: Int) -> String {
        guard before > 0 else { return "\(after) chars" }
        let pct = Int(round((Double(after - before) / Double(before)) * 100.0))
        if before == after {
            return "\(after) chars"
        }
        let sign = pct > 0 ? "+" : ""
        return "\(before) → \(after) chars (\(sign)\(pct)%)"
    }
}
