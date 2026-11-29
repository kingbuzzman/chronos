import AppKit
import ChronosCore
import Foundation
import Observation
import SwiftUI

/// The days off the recorder last read, and asking it for calendar access. Only the recorder reads calendars; see
/// `DaysOffChannel`.
@MainActor @Observable final class DaysOffStore {
    private(set) var current: DaysOff
    private(set) var dates: Set<LocalDate>
    @ObservationIgnored private var saved: (any NSObjectProtocol)?

    init() {
        let current = Self.read()
        self.current = current
        dates = current.dates
        saved = DistributedNotificationCenter.default().addObserver(
            forName: DaysOffChannel.saved,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    /// Has the recorder ask macOS for calendar access, if it never has.
    func ask() {
        post(DaysOffChannel.ask)
    }

    /// Has the recorder read again, in case access was turned on or off in System Settings.
    func refresh() {
        post(DaysOffChannel.refresh)
    }

    private func post(_ name: Notification.Name) {
        DistributedNotificationCenter.default().postNotificationName(
            name,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func reload() {
        let current = Self.read()
        guard current != self.current else { return }
        self.current = current
        dates = current.dates
    }

    /// An unreadable file is the same as none: no days off.
    private static func read() -> DaysOff {
        (try? DaysOff.load(from: Paths.daysOff)) ?? DaysOff(access: .notAsked)
    }
}

/// Days off, in Settings → Schedule: the calendar whose all-day events turn labels off for the day, or the way to
/// let Chronos read one.
struct DaysOffSettings: View {
    @Bindable var store: ScheduleStore
    let daysOff: DaysOffStore

    var body: some View {
        GroupBox {
            HStack(spacing: 10) {
                Image(systemName: "calendar.badge.minus")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Days Off").font(.headline)
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                control
            }
            .padding(4)
        }
        .onAppear(perform: daysOff.refresh)
        // Coming back from System Settings, where access may have just changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            daysOff.refresh()
        }
    }

    @ViewBuilder private var control: some View {
        switch daysOff.current.access {
        case .notAsked:
            Button("Choose Calendar…", action: daysOff.ask)
                .help("Chronos asks macOS to let it read your calendars. It never changes them.")
        case .denied:
            Button("Open Privacy Settings") {
                let url = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
                NSWorkspace.shared.open(URL(string: url)!)
            }
        case .granted:
            Picker("Calendar", selection: selection) {
                Text("None").tag(String?.none)
                ForEach(accounts, id: \.self) { account in
                    Section(account) {
                        ForEach(daysOff.current.calendars.filter { $0.account == account }) { calendar in
                            Text(calendar.title).tag(Optional(calendar.id))
                        }
                    }
                }
                if let missing {
                    Text("\(missing.title) (not found)").tag(Optional(missing.id))
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var accounts: [String] {
        var seen: Set<String> = []
        return daysOff.current.calendars.map(\.account).filter { seen.insert($0).inserted }
    }

    /// The chosen calendar, by the ID it has now: the recorder finds it by title if its ID changed.
    private var selection: Binding<String?> {
        Binding(
            get: {
                guard let choice = store.draft.daysOffCalendar else { return nil }
                let calendars = daysOff.current.calendars
                if calendars.contains(where: { $0.id == choice.id }) { return choice.id }
                if let found = daysOff.current.calendar,
                    calendars.contains(where: { $0.id == found && $0.title == choice.title })
                {
                    return found
                }
                return choice.id
            },
            set: { id in
                guard id != missing?.id else { return }
                store.draft.daysOffCalendar = id.flatMap { id in
                    daysOff.current.calendars.first { $0.id == id }
                        .map { Schedule.CalendarChoice(id: $0.id, title: $0.title) }
                }
            }
        )
    }

    /// The chosen calendar, if it's not among them any more, so the picker can still show it.
    private var missing: Schedule.CalendarChoice? {
        guard let choice = store.draft.daysOffCalendar, daysOff.current.calendar == nil else { return nil }
        let calendars = daysOff.current.calendars
        let found = calendars.contains { $0.id == choice.id || $0.title == choice.title }
        return found ? nil : choice
    }

    private var caption: String {
        switch daysOff.current.access {
        case .notAsked:
            return "Turn labels off on holidays and other days off, from a calendar's all-day events."
        case .denied:
            return "Chronos can't read your calendars, so labels apply every day. Allow it under Calendars."
        case .granted:
            guard store.draft.daysOffCalendar != nil else {
                return "All-day events in the calendar you choose turn labels off for the day."
            }
            if let missing { return "Can't find \(missing.title), so labels apply every day." }
            return nearby
        }
    }

    /// "Last: Thanksgiving, Nov 26 – 27 · Next: Christmas Day, Dec 25".
    private var nearby: String {
        let events = daysOff.current.events
        let today = LocalDate(Date(), timeZone: .autoupdatingCurrent)
        let parts = [
            events.first { $0.contains(today) }.map { "Today: \(describe($0))" },
            events.last { $0.last < today }.map { "Last: \(describe($0))" },
            events.first { $0.first > today }.map { "Next: \(describe($0))" },
        ]
        let found = parts.compactMap { $0 }
        return found.isEmpty ? "No all-day events from a year ago to a year from now." : found.joined(separator: " · ")
    }

    private func describe(_ event: DaysOff.Event) -> String {
        let timeZone = TimeZone.autoupdatingCurrent
        let first = event.first.start(in: timeZone)
        let title = event.title.isEmpty ? "Untitled" : event.title
        guard event.last > event.first else {
            return "\(title), \(first.formatted(.dateTime.month(.abbreviated).day()))"
        }
        let last = event.last.start(in: timeZone)
        return "\(title), \((first..<last).formatted(.interval.month(.abbreviated).day()))"
    }
}
