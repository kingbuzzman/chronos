import ChronosCore
import EventKit
import Foundation
import os

private let log = Logger(subsystem: BundleID.recorder, category: "days-off")

/// Reads days off from the calendar chosen in Settings, and writes them to `Paths.daysOff` for the viewer. See
/// `DaysOff` and `DaysOffChannel`.
///
/// It only reads: nothing here adds, changes or deletes an event, though macOS's only access that can read is full
/// access. It asks for that only when Settings does, never on its own. Without it, it doesn't touch EventKit at all,
/// and there are no days off. With it, it reads again when a calendar changes (a burst of changes, once), when the
/// schedule is saved, and when Settings opens; nothing in between.
@MainActor final class DaysOffReader {
    /// The days off changed, for allowances.
    var changed: ((Set<LocalDate>) -> Void)?
    private(set) var dates: Set<LocalDate> = []
    /// Made only once access is granted.
    private var store: EKEventStore?
    /// The store asking for access, kept until macOS answers. A store made before access was granted may not see
    /// any calendars, so reading makes its own.
    private var asking: EKEventStore?
    /// What was last written, so the file is written only when something changed.
    private var written: DaysOff?
    private var requests: [any NSObjectProtocol] = []
    private var storeChanges: (any NSObjectProtocol)?
    private var pending: Task<Void, Never>?
    /// The calendar chosen when last read, to skip reading again on a save that changed something else.
    private var choice: Schedule.CalendarChoice?

    init() {
        // The last run's file, so an unchanged one isn't written again.
        written = try? DaysOff.load(from: Paths.daysOff)
        let center = DistributedNotificationCenter.default()
        requests.append(
            center.addObserver(forName: DaysOffChannel.ask, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ask() }
            }
        )
        // Settings opened.
        requests.append(
            center.addObserver(forName: DaysOffChannel.refresh, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.read() }
            }
        )
        // Maybe another calendar was chosen; most saves change labels or allowances instead.
        requests.append(
            center.addObserver(forName: ScheduleChannel.saved, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, Self.access == .granted, Self.loadChoice() != self.choice else { return }
                    self.read()
                }
            }
        )
        read()
    }

    private static var access: DaysOff.Access {
        // Outside an app bundle, macOS can't ask, and asking without a reason in Info.plist ends the app.
        guard Bundle.main.bundleIdentifier != nil else { return .denied }
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    /// Asks macOS for full access the first time, then reads. Asked before, macOS answers without asking again.
    private func ask() {
        guard Self.access == .notAsked else { return read() }
        guard asking == nil else { return }
        log.notice("Asking for calendar access")
        let store = EKEventStore()
        asking = store
        store.requestFullAccessToEvents { [weak self] granted, error in
            if let error { log.error("Asking for calendar access failed: \(error, privacy: .public)") }
            log.notice("Calendar access \(granted ? "granted" : "refused", privacy: .public)")
            Task { @MainActor in
                self?.asking = nil
                self?.read()
            }
        }
    }

    private func read() {
        pending?.cancel()
        pending = nil
        let access = Self.access
        guard access == .granted else {
            // Access was turned off, or never on: forget the store and everything read with it.
            stopWatching()
            return publish(DaysOff(access: access))
        }
        let store = self.store ?? watch(EKEventStore())
        let calendars = store.calendars(for: .event)
        let choice = Self.loadChoice()
        self.choice = choice
        // By ID, or by title if a sync from scratch gave it a new ID.
        let chosen = choice.flatMap { choice in
            calendars.first { $0.calendarIdentifier == choice.id } ?? calendars.first { $0.title == choice.title }
        }
        publish(
            DaysOff(
                access: .granted,
                calendars: calendars.map {
                    DaysOff.EventCalendar(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "")
                }
                .sorted { ($0.account, $0.title) < ($1.account, $1.title) },
                calendar: chosen?.calendarIdentifier,
                events: chosen.map { events(in: $0, store: store) } ?? []
            )
        )
    }

    /// The calendar chosen in Settings, if any.
    private static func loadChoice() -> Schedule.CalendarChoice? {
        do {
            return try Schedule.load(from: Paths.schedule).daysOffCalendar
        } catch {
            log.error("Reading \(Paths.schedule, privacy: .public) failed: \(error, privacy: .public)")
            return nil
        }
    }

    /// The calendar's all-day events from a year ago to a year from now, each cut to that stretch.
    private func events(in calendar: EKCalendar, store: EKEventStore) -> [DaysOff.Event] {
        let local = Calendar.autoupdatingCurrent
        let today = local.startOfDay(for: Date())
        let from = local.date(byAdding: .year, value: -1, to: today)!
        let to = local.date(byAdding: .year, value: 1, to: today)!
        let timeZone = local.timeZone
        let (first, last) = (LocalDate(from, timeZone: timeZone), LocalDate(to, timeZone: timeZone))
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: [calendar])
        return store.events(matching: predicate)
            .filter { $0.isAllDay && $0.status != .canceled }
            .map { event in
                var day = DaysOff.Event(
                    title: event.title ?? "",
                    start: event.startDate,
                    end: event.endDate,
                    timeZone: timeZone
                )
                day.first = max(day.first, first)
                day.last = min(day.last, last)
                return day
            }
            .sorted { ($0.first, $0.last) < ($1.first, $1.last) }
    }

    /// Reads again after a change to any calendar, once the burst of changes a sync makes has passed.
    private func watch(_ store: EKEventStore) -> EKEventStore {
        self.store = store
        storeChanges = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.readSoon() }
        }
        return store
    }

    private func stopWatching() {
        if let storeChanges { NotificationCenter.default.removeObserver(storeChanges) }
        storeChanges = nil
        store = nil
    }

    private func readSoon() {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.read()
        }
    }

    private func publish(_ daysOff: DaysOff) {
        let dates = daysOff.dates
        if dates != self.dates {
            self.dates = dates
            log.notice("\(dates.count, privacy: .public) days off")
            changed?(dates)
        }
        guard daysOff != written else { return }
        do {
            try daysOff.save(to: Paths.daysOff)
            written = daysOff
        } catch {
            log.error("Writing \(Paths.daysOff, privacy: .public) failed: \(error, privacy: .public)")
            return
        }
        DistributedNotificationCenter.default().postNotificationName(
            DaysOffChannel.saved,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
