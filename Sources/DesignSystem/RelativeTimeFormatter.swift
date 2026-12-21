import Foundation

/// Calm, zero-CPU human-readable relative timestamp formatter.
/// Avoids distracting per-second timers on regular clips (reserving live second countdowns
/// strictly for Ephemeral Glass Vault self-destructing secrets).
public enum RelativeTimeFormatter {
    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MMM d"
        return df
    }()

    public static func string(for date: Date, relativeTo now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "Just now" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return shortDateFormatter.string(from: date)
    }
}
