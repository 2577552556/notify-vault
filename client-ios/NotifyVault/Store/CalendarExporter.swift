import EventKit
import Foundation

/// Native EventKit bridge to export extracted todos to Apple Reminders and dates to Apple Calendar.
public enum CalendarExporter {
    private static let eventStore = EKEventStore()

    public static func addReminder(title: String, notes: String? = nil) async -> Result<String, Error> {
        do {
            let granted = try await eventStore.requestFullAccessToReminders()
            guard granted else {
                return .failure(NSError(
                    domain: "CalendarExporter",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "请在系统设置中允许访问「提醒事项」"]
                ))
            }
            let reminder = EKReminder(eventStore: eventStore)
            reminder.title = title
            reminder.notes = notes
            reminder.calendar = eventStore.defaultCalendarForNewReminders()
            try eventStore.save(reminder, commit: true)
            return .success("已添加到苹果「提醒事项」")
        } catch {
            return .failure(error)
        }
    }

    public static func addCalendarEvent(
        title: String,
        dateHint: String?,
        location: String? = nil,
        notes: String? = nil
    ) async -> Result<String, Error> {
        do {
            let granted = try await eventStore.requestWriteOnlyAccessToEvents()
            guard granted else {
                return .failure(NSError(
                    domain: "CalendarExporter",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "请在系统设置中允许写入「日历」"]
                ))
            }
            let startDate = parseDateHint(dateHint) ?? Date().addingTimeInterval(3600)
            let event = EKEvent(eventStore: eventStore)
            event.title = title
            event.startDate = startDate
            event.endDate = startDate.addingTimeInterval(3600)
            event.location = location
            event.notes = notes
            event.calendar = eventStore.defaultCalendarForNewEvents
            try eventStore.save(event, span: .thisEvent)
            return .success("已添加到苹果「日历」")
        } catch {
            return .failure(error)
        }
    }

    private static func parseDateHint(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let formats = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy/MM/dd HH:mm",
            "yyyy-MM-dd",
            "yyyy/MM/dd",
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        for fmt in formats {
            formatter.dateFormat = fmt
            if let d = formatter.date(from: raw) {
                return d
            }
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
            let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            if let match = detector.firstMatch(in: raw, options: [], range: range) {
                return match.date
            }
        }
        return nil
    }
}
