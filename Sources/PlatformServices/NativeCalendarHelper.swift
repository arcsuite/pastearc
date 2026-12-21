import EventKit
import Foundation

/// Privacy-minimal native macOS Calendar helper using `EventKit` write-only access (`requestWriteOnlyAccessToEvents`).
@MainActor
public enum NativeCalendarHelper {
    public static func addEvent(title: String, startDate: Date, notes: String?) async -> String {
        let store = EKEventStore()
        do {
            let granted = try await store.requestWriteOnlyAccessToEvents()
            guard granted else {
                return "Calendar access denied — enable in System Settings → Privacy"
            }
            guard let calendar = store.defaultCalendarForNewEvents else {
                return "No default macOS Calendar available"
            }
            let event = EKEvent(eventStore: store)
            event.calendar = calendar
            event.title = title.isEmpty ? "PasteArc Clip Reminder" : String(title.prefix(80))
            event.startDate = startDate
            event.endDate = startDate.addingTimeInterval(3600)
            if let notes, !notes.isEmpty {
                event.notes = String(notes.prefix(600))
            }
            try store.save(event, span: .thisEvent)

            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return "Added to Calendar · \(formatter.string(from: startDate))"
        } catch {
            return "Could not create Calendar event"
        }
    }
}
