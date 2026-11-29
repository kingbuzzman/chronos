import ChronosCore
import Foundation
import Testing

private let work = Schedule.Label(
    name: "Work",
    color: .blue,
    hours: [.init(days: [2, 3, 4, 5, 6], start: 540, end: 1020)]
)
private let thanksgiving = LocalDate(year: 2026, month: 11, day: 26)
private let blackFriday = LocalDate(year: 2026, month: 11, day: 27)

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date
{
    Date(timeIntervalSince1970: TimeInterval(at(year, month, day, hour, minute, second)))
}

struct DaysOffTests {
    @Test func anAllDayEventsEndIsTheSameLastDayWhicheverWayEventKitGivesIt() {
        let ends = [
            date(2026, 11, 28),  // The midnight after the last day.
            date(2026, 11, 27, 23, 59, 59),  // A second before it.
        ]
        for end in ends {
            let event = DaysOff.Event(
                title: "Thanksgiving",
                start: date(2026, 11, 26),
                end: end,
                timeZone: newYork.timeZone
            )
            #expect(event.first == thanksgiving)
            #expect(event.last == blackFriday)
        }
        let oneDay = DaysOff.Event(
            title: "",
            start: date(2026, 11, 26),
            end: date(2026, 11, 26),
            timeZone: newYork.timeZone
        )
        #expect(oneDay.last == thanksgiving)
    }

    @Test func eventsCoverEveryDayBetweenTheirFirstAndLast() {
        let daysOff = DaysOff(
            access: .granted,
            events: [
                .init(
                    title: "Holidays",
                    first: .init(year: 2026, month: 12, day: 30),
                    last: .init(year: 2027, month: 1, day: 2)
                ),
                .init(title: "Thanksgiving", first: thanksgiving, last: blackFriday),
                .init(title: "Also Thanksgiving", first: thanksgiving, last: thanksgiving),
            ]
        )

        #expect(
            daysOff.dates.map(\.description).sorted() == [
                "2026-11-26", "2026-11-27", "2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02",
            ]
        )
    }

    @Test func aDayOffHasNoLabels() {
        // Thursday 2026-11-26 off, Friday at work.
        let windows = Schedule(labels: [work])
            .windows(from: at(2026, 11, 26), to: at(2026, 11, 28), calendar: newYork, daysOff: [thanksgiving])

        #expect(
            windows == [
                .init(label: nil, start: at(2026, 11, 26), end: at(2026, 11, 27, 9)),
                .init(label: work.id, start: at(2026, 11, 27, 9), end: at(2026, 11, 27, 17)),
                .init(label: nil, start: at(2026, 11, 27, 17), end: at(2026, 11, 28)),
            ]
        )
    }

    @Test func hoursBelongToTheDayTheyStart() {
        // Every night from 22:00 to 02:00; Thursday is off.
        let night = Schedule.Label(
            name: "Night",
            color: .purple,
            hours: [.init(days: Set(1...7), start: 1320, end: 120)]
        )

        let windows = Schedule(labels: [night])
            .windows(from: at(2026, 11, 26), to: at(2026, 11, 28), calendar: newYork, daysOff: [thanksgiving])

        #expect(
            windows.filter { $0.label != nil } == [
                // Wednesday night still runs into Thursday.
                .init(label: night.id, start: at(2026, 11, 26), end: at(2026, 11, 26, 2)),
                // Thursday night doesn't start, so it doesn't run into Friday either.
                .init(label: night.id, start: at(2026, 11, 27, 22), end: at(2026, 11, 28)),
            ]
        )
    }

    @Test func allowancesDuringALabelDontCountOnADayOff() throws {
        let store = try Store()
        try store.open(slack, at: at(2026, 11, 26, 10))
        try store.closeOpen(at: at(2026, 11, 26, 11))
        let duringWork = Allowance(
            subject: .app(bundleID: slack.bundleID, name: "Slack"),
            amount: 30,
            unit: .minutes,
            per: .day,
            during: .label(work.id)
        )
        let unscheduled = Allowance(
            subject: .app(bundleID: slack.bundleID, name: "Slack"),
            amount: 30,
            unit: .minutes,
            per: .day,
            during: .unscheduled
        )
        let schedule = Schedule(labels: [work], allowances: [duringWork, unscheduled])
        let now = date(2026, 11, 26, 12)

        let usage = { (allowance: Allowance, daysOff: Set<LocalDate>) in
            try allowance.usage(store.database, schedule: schedule, daysOff: daysOff, at: now, calendar: newYork).used
        }

        #expect(try usage(duringWork, []) == 3600)
        #expect(try usage(duringWork, [thanksgiving]) == 0)
        #expect(try usage(unscheduled, []) == 0)
        #expect(try usage(unscheduled, [thanksgiving]) == 3600)
    }

    @Test func savesAndLoads() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("days-off-\(UUID()).json").path
        defer { try? FileManager.default.removeItem(atPath: path) }

        #expect(try DaysOff.load(from: path) == DaysOff(access: .notAsked))
        let daysOff = DaysOff(
            access: .granted,
            calendars: [.init(id: "A1", title: "Days Off", account: "iCloud")],
            calendar: "A1",
            events: [.init(title: "Thanksgiving", first: thanksgiving, last: blackFriday)]
        )
        try daysOff.save(to: path)
        #expect(try DaysOff.load(from: path) == daysOff)
        #expect(try String(contentsOfFile: path, encoding: .utf8).contains(#""first" : "2026-11-26""#))
    }

    @Test func schedulesFromBeforeDaysOffHaveNoCalendar() throws {
        let json = #"{"labels":[],"allowances":[]}"#
        let schedule = try JSONDecoder().decode(Schedule.self, from: Data(json.utf8))

        #expect(schedule.daysOffCalendar == nil)
        let chosen = Schedule(daysOffCalendar: .init(id: "A1", title: "Days Off"))
        #expect(try JSONDecoder().decode(Schedule.self, from: JSONEncoder().encode(chosen)) == chosen)
    }
}
