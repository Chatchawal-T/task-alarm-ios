import Foundation

// MARK: - Google Tasks API Models

struct GoogleTaskListsResponse: Codable {
    let items: [GoogleTaskList]?
}

struct GoogleTaskList: Codable, Identifiable, Hashable {
    let id: String
    let title: String
}

struct GoogleTasksResponse: Codable {
    let items: [GoogleTaskItem]?
    let nextPageToken: String?
}

struct GoogleTaskItem: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var notes: String?
    var status: String // "needsAction" or "completed"
    var due: String?   // RFC 3339 date string from Google Tasks (YYYY-MM-DDT00:00:00.000Z)
    var updated: String?
    var completed: String?

    var isCompleted: Bool {
        status == "completed"
    }
}

// MARK: - Google Calendar API Models (Read-only Fallback for Timey Reminders)

struct GoogleCalendarListResponse: Codable {
    let items: [GoogleCalendarEntry]?
}

struct GoogleCalendarEntry: Codable {
    let id: String
    let summary: String?
}

struct GoogleCalendarEventsResponse: Codable {
    let items: [GoogleCalendarEvent]?
}

struct GoogleCalendarEvent: Codable {
    let id: String?
    let summary: String?
    let start: GoogleCalendarEventDateTime?
}

struct GoogleCalendarEventDateTime: Codable {
    let dateTime: String?
    let date: String?
}

// MARK: - Unified App Task + Resolved Alarm Info

enum AlarmTimeSource: String, Codable {
    case notesTag = "เวลาจากโน้ตงาน (⏰)"
    case titleText = "เวลาจากชื่องาน"
    case calendarMatch = "เวลาจาก Google Calendar"
    case defaultMorning = "เวลาเริ่มต้น 09:00 น."
    case none = "ไม่มีเวลาปลุก"
}

struct AlarmTask: Identifiable, Hashable {
    let raw: GoogleTaskItem
    let dueCalendarDay: DateComponents?
    let alarmDate: Date?
    let timeSource: AlarmTimeSource
    let isScheduledInSystem: Bool

    var id: String { raw.id }
    var title: String { raw.title }
    var cleanNotes: String { AlarmTimeParser.stripAlarmTag(from: raw.notes ?? "") }
    var isCompleted: Bool { raw.isCompleted }

    var isUpcomingAlarm: Bool {
        guard !isCompleted, let alarmDate else { return false }
        return alarmDate > Date()
    }
}

// MARK: - Smart Thai & 24h Alarm Time Parser

enum AlarmTimeParser {
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoNoFracFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Extracts local (year, month, day) directly from Google Tasks `due` ("YYYY-MM-DD...")
    /// without timezone shifting errors.
    static func parseDueDay(_ dueString: String?) -> DateComponents? {
        guard let dueString, dueString.count >= 10 else { return nil }
        let prefix = String(dueString.prefix(10))
        let parts = prefix.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        return DateComponents(year: year, month: month, day: day)
    }

    /// Formats a local Date into Google Tasks RFC 3339 midnight string ("YYYY-MM-DDT00:00:00.000Z")
    static func formatGoogleDueDate(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02dT00:00:00.000Z", y, m, d)
    }

    /// Embeds or updates `⏰ YYYY-MM-DD HH:mm` tag inside Google Task `notes`
    static func upsertAlarmTag(in existingNotes: String?, alarmDate: Date?, calendar: Calendar = .current) -> String {
        let cleaned = stripAlarmTag(from: existingNotes ?? "")
        guard let alarmDate else { return cleaned }
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: alarmDate)
        let tag = String(
            format: "⏰ %04d-%02d-%02d %02d:%02d",
            comps.year ?? 2026,
            comps.month ?? 1,
            comps.day ?? 1,
            comps.hour ?? 9,
            comps.minute ?? 0
        )
        if cleaned.isEmpty {
            return tag
        } else {
            return "\(tag)\n\(cleaned)"
        }
    }

    /// Removes our `⏰ ...` or `[ALARM ...]` line when displaying clean notes
    static func stripAlarmTag(from notes: String) -> String {
        let lines = notes.components(separatedBy: .newlines)
        let filtered = lines.filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("⏰") { return false }
            if trimmed.uppercased().hasPrefix("[ALARM") { return false }
            return true
        }
        return filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Resolves the exact alarm Date for a Google Task using:
    /// 1. Explicit `⏰ YYYY-MM-DD HH:mm` or `⏰ HH:mm` in `notes`
    /// 2. Time pattern in `title` or `notes` (`HH:mm`, `HH.mm น.`)
    /// 3. Matching same-day Google Calendar event start time (created by Timey)
    /// 4. Optional fallback morning time (e.g. 09:00) when task has a due date
    static func resolveAlarm(
        for task: GoogleTaskItem,
        calendarEventsByDayAndTitle: [String: Date],
        useDefaultMorningForDateOnly: Bool,
        defaultHour: Int = 9,
        defaultMinute: Int = 0,
        calendar: Calendar = .current
    ) -> (date: Date?, source: AlarmTimeSource, dueDay: DateComponents?) {
        let dueDay = parseDueDay(task.due)

        // 1. Check explicit full date+time tag in notes: `⏰ YYYY-MM-DD HH:mm` or `[ALARM YYYY-MM-DD HH:mm]`
        if let notes = task.notes {
            if let fullDate = matchFullDateTimeTag(in: notes, calendar: calendar) {
                let day = calendar.dateComponents([.year, .month, .day], from: fullDate)
                return (fullDate, .notesTag, dueDay ?? day)
            }
            if let (hour, minute) = matchExplicitTimeTag(in: notes),
               let baseDay = dueDay,
               let date = buildDate(day: baseDay, hour: hour, minute: minute, calendar: calendar) {
                return (date, .notesTag, baseDay)
            }
        }

        // 2. Check time mentioned in task title (e.g. "รับน้าช่วย 09:45", "ประชุม 14.30 น.")
        if let (hour, minute) = matchGeneralTime(in: task.title),
           let baseDay = dueDay,
           let date = buildDate(day: baseDay, hour: hour, minute: minute, calendar: calendar) {
            return (date, .titleText, baseDay)
        }

        // Also check general time inside notes if dueDay exists
        if let notes = task.notes,
           let (hour, minute) = matchGeneralTime(in: notes),
           let baseDay = dueDay,
           let date = buildDate(day: baseDay, hour: hour, minute: minute, calendar: calendar) {
            return (date, .notesTag, baseDay)
        }

        // 3. Match same-day Google Calendar event created by Timey
        if let baseDay = dueDay {
            let dayKey = String(format: "%04d-%02d-%02d", baseDay.year ?? 0, baseDay.month ?? 0, baseDay.day ?? 0)
            let normalizedTaskTitle = normalizeTitle(task.title)
            if !normalizedTaskTitle.isEmpty {
                let exactKey = "\(dayKey)|\(normalizedTaskTitle)"
                if let matchedDate = calendarEventsByDayAndTitle[exactKey] {
                    return (matchedDate, .calendarMatch, baseDay)
                }
                // Substring fuzzy match on same day (e.g. grouped calendar event containing task title)
                for (key, eventDate) in calendarEventsByDayAndTitle where key.hasPrefix("\(dayKey)|") {
                    let eventTitle = String(key.dropFirst(dayKey.count + 1))
                    if eventTitle.contains(normalizedTaskTitle) || normalizedTaskTitle.contains(eventTitle) {
                        return (eventDate, .calendarMatch, baseDay)
                    }
                }
            }
        }

        // 4. Optional default 09:00 alarm if task has a due date
        if useDefaultMorningForDateOnly,
           let baseDay = dueDay,
           let date = buildDate(day: baseDay, hour: defaultHour, minute: defaultMinute, calendar: calendar) {
            return (date, .defaultMorning, baseDay)
        }

        return (nil, .none, dueDay)
    }

    static func parseISO8601Date(_ raw: String) -> Date? {
        if let d = isoFormatter.date(from: raw) { return d }
        if let d = isoNoFracFormatter.date(from: raw) { return d }
        return nil
    }

    static func normalizeTitle(_ title: String) -> String {
        title
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private Regex Helpers

    private static func buildDate(day: DateComponents, hour: Int, minute: Int, calendar: Calendar) -> Date? {
        var comps = DateComponents()
        comps.year = day.year
        comps.month = day.month
        comps.day = day.day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return calendar.date(from: comps)
    }

    private static func matchFullDateTimeTag(in text: String, calendar: Calendar) -> Date? {
        let pattern = #"(?:⏰|\[ALARM)\s*(\d{4})-(\d{2})-(\d{2})\s+(\d{1,2})[:.](\d{2})\]?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange),
              match.numberOfRanges == 6,
              let rY = Range(match.range(at: 1), in: text),
              let rM = Range(match.range(at: 2), in: text),
              let rD = Range(match.range(at: 3), in: text),
              let rH = Range(match.range(at: 4), in: text),
              let rMin = Range(match.range(at: 5), in: text),
              let year = Int(text[rY]),
              let month = Int(text[rM]),
              let day = Int(text[rD]),
              let hour = Int(text[rH]),
              let minute = Int(text[rMin]),
              (0...23).contains(hour),
              (0...59).contains(minute) else {
            return nil
        }
        return buildDate(
            day: DateComponents(year: year, month: month, day: day),
            hour: hour,
            minute: minute,
            calendar: calendar
        )
    }

    private static func matchExplicitTimeTag(in text: String) -> (Int, Int)? {
        let pattern = #"(?:⏰|\[ALARM|ปลุก|เตือน)\s*(\d{1,2})[:.](\d{2})\]?"#
        return extractHourMinute(pattern: pattern, in: text)
    }

    private static func matchGeneralTime(in text: String) -> (Int, Int)? {
        // Matches HH:mm (e.g. 09:30, 9:00) or HH.mm น. (e.g. 13.00 น.)
        let colonPattern = #"(?:^|\s)(\d{1,2}):(\d{2})(?:\s|$|น\.)"#
        if let hm = extractHourMinute(pattern: colonPattern, in: text) {
            return hm
        }
        let thaiDotPattern = #"(\d{1,2})\.(\d{2})\s*น\."#
        return extractHourMinute(pattern: thaiDotPattern, in: text)
    }

    private static func extractHourMinute(pattern: String, in text: String) -> (Int, Int)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange),
              match.numberOfRanges >= 3,
              let rH = Range(match.range(at: 1), in: text),
              let rM = Range(match.range(at: 2), in: text),
              let hour = Int(text[rH]),
              let minute = Int(text[rM]),
              (0...23).contains(hour),
              (0...59).contains(minute) else {
            return nil
        }
        return (hour, minute)
    }
}
