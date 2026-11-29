package import Foundation

/// Days off: whole local days on which no label applies, so all their time is unscheduled. They're the all-day events
/// of a calendar chosen in Settings (`Schedule.daysOffCalendar`). Reading a calendar takes a permission, which only
/// the recorder asks for, so the recorder reads it and writes what it found next to the schedule for the viewer.
/// Without that permission there are no days off. Like labels, they change how time is shown, never what's recorded.
package struct DaysOff: Codable, Equatable, Sendable {
    /// Whether the recorder may read calendars.
    package enum Access: String, Codable, Sendable {
        /// Never asked: Settings offers to.
        case notAsked
        /// Refused, restricted, or allowed only to add events, which can't read any: no days off.
        case denied
        case granted
    }

    /// An event calendar, for choosing one in Settings.
    package struct EventCalendar: Codable, Equatable, Hashable, Identifiable, Sendable {
        /// EventKit's identifier.
        package var id: String
        package var title: String
        /// The account it's in, such as iCloud or Subscribed Calendars, to tell apart calendars with the same title.
        package var account: String

        package init(id: String, title: String, account: String) {
            self.id = id
            self.title = title
            self.account = account
        }
    }

    /// An all-day event: a day off, or several in a row.
    package struct Event: Codable, Equatable, Sendable {
        package var title: String
        package var first: LocalDate
        /// The last day it covers, the same as `first` for one day.
        package var last: LocalDate

        package init(title: String, first: LocalDate, last: LocalDate) {
            self.title = title
            self.first = first
            self.last = max(first, last)
        }

        /// The days an all-day event covers, from its start and end as EventKit gives them. Its end is the midnight
        /// after its last day, or a second before it, or its start for a one-day event: each is the same last day.
        package init(title: String, start: Date, end: Date, timeZone: TimeZone) {
            let first = LocalDate(start, timeZone: timeZone)
            let last = end > start ? LocalDate(end.addingTimeInterval(-1), timeZone: timeZone) : first
            self.init(title: title, first: first, last: last)
        }

        package func contains(_ date: LocalDate) -> Bool {
            first <= date && date <= last
        }
    }

    package var access: Access
    /// Every event calendar, for choosing one. Empty without access.
    package var calendars: [EventCalendar]
    /// The ID of the calendar `events` came from: the chosen one, found by ID or else by title. Nil if none is chosen
    /// or it's gone.
    package var calendar: String?
    /// Its all-day events from a year ago to a year from now, earliest first.
    package var events: [Event]

    package init(access: Access, calendars: [EventCalendar] = [], calendar: String? = nil, events: [Event] = []) {
        self.access = access
        self.calendars = calendars
        self.calendar = calendar
        self.events = events
    }

    /// Every day off, for `Schedule.windows`.
    package var dates: Set<LocalDate> {
        var dates: Set<LocalDate> = []
        for event in events {
            var date = event.first
            while date <= event.last {
                dates.insert(date)
                date = date.adding(days: 1)
            }
        }
        return dates
    }
}

extension DaysOff {
    /// What the recorder last wrote at `path`, or nothing asked yet if it hasn't written any.
    package static func load(from path: String) throws -> DaysOff {
        guard FileManager.default.fileExists(atPath: path) else { return DaysOff(access: .notAsked) }
        return try JSONDecoder().decode(DaysOff.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    /// Writes it to `path` whole, so a reader never sees half of it.
    package func save(to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// A day on the calendar, such as 2026-11-26, wherever you are: not a moment in time. Always Gregorian, whatever
/// calendar the locale uses, and written as `YYYY-MM-DD`.
package struct LocalDate: Hashable, Comparable, Sendable, CustomStringConvertible {
    package let year: Int
    package let month: Int
    package let day: Int

    package init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day `date` falls on in `timeZone`.
    package init(_ date: Date, timeZone: TimeZone) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    /// The midnight it starts at in `timeZone`.
    package func start(in timeZone: TimeZone) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        return gregorian.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// The day `days` after this one, or before it if negative.
    package func adding(days: Int) -> LocalDate {
        let utc = TimeZone(identifier: "UTC")!
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = utc
        return LocalDate(gregorian.date(byAdding: .day, value: days, to: start(in: utc))!, timeZone: utc)
    }

    package static func < (lhs: LocalDate, rhs: LocalDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    package var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }
}

extension LocalDate: Codable {
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a YYYY-MM-DD date: \(text)")
        }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}
