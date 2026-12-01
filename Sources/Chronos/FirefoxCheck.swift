import AppKit
import ChronosCore
import UserNotifications
import os

private let log = Logger(subsystem: BundleID.recorder, category: "firefox")

/// Notices when chronos-ff's domains stop reaching Chronos. Asking the extension (Firefox came to the front, or
/// recording started or resumed with it there) opens a window, unless one is open already. If no domain has come
/// since, the menu shows a warning after 2 minutes, and a notification follows after an hour, unless turned off. Then
/// the window closes, and the next ask opens another. A domain clears the warning as soon as it arrives. Without
/// asks, nothing is scheduled.
///
/// Also the notification center's delegate, for the notice's "Don't Remind Me" and for clicking it.
@MainActor final class FirefoxCheck: NSObject, UNUserNotificationCenterDelegate {
    static let warnAfter: Duration = .seconds(2 * 60)
    static let notifyAfter: Duration = .seconds(60 * 60)
    /// Each notice replaces the last one in Notification Center rather than piling up next to it.
    nonisolated static let noticeID = "firefox-check"
    private static let category = "firefox"
    nonisolated private static let dontRemind = "dont-remind"

    private let link: FirefoxLink
    private var window: Task<Void, Never>?
    /// What a check found wrong, and when the window it closed opened; until a domain arrives after that.
    private var warning: (problem: FirefoxHealth.Problem, since: Date)?

    /// What's wrong, for the menu; nil if nothing, or a domain has come since the check that found it.
    var problem: FirefoxHealth.Problem? {
        guard let warning, link.lastReport.map({ $0 < warning.since }) ?? true else { return nil }
        return warning.problem
    }

    init(link: FirefoxLink) {
        self.link = link
        super.init()
        link.onAsk = { [weak self] in self?.asked() }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.category,
                actions: [UNNotificationAction(identifier: Self.dontRemind, title: "Don't Remind Me")],
                intentIdentifiers: []
            )
        ])
        if Self.firefoxIsInstalled { register() }
    }

    /// Points Firefox at this Chronos.app's helper, so chronos-ff works without any setup.
    private func register() {
        do {
            guard try FirefoxRegistration.repair() else { return }
            log.notice("Registered chronos-ff's helper with Firefox at \(FirefoxRegistration.path, privacy: .public)")
        } catch {
            log.error("Couldn't register chronos-ff's helper with Firefox: \(error, privacy: .public)")
        }
    }

    private func asked() {
        guard window == nil else { return }
        let since = Date()
        window = Task { [weak self] in
            try? await Task.sleep(for: Self.warnAfter)
            guard !Task.isCancelled else { return }
            await self?.look(since: since, notify: false)
            try? await Task.sleep(for: Self.notifyAfter - Self.warnAfter)
            guard !Task.isCancelled else { return }
            await self?.look(since: since, notify: true)
            self?.window = nil
        }
    }

    /// Whether a domain came since the window opened; if not, what's wrong, found by checking every link now.
    private func look(since: Date, notify: Bool) async {
        if let last = link.lastReport, last >= since { return }
        // chronos-ff never installed: nothing to check, and nothing to nag about.
        guard FirefoxReminders.extensionSeen else { return }
        let health = await FirefoxHealth.check(firefoxRunning: Self.firefoxIsRunning)
        // Answering now means whatever kept it quiet has passed.
        guard let problem = health.problem ?? (health.firefoxRunning ? nil : .quiet) else { return }
        warning = (problem, since)
        let lines = health.lines.joined(separator: "; ")
        log.error("No site from chronos-ff since \(since, privacy: .public): \(lines, privacy: .public)")
        guard notify else { return }
        guard FirefoxReminders.on else {
            log.notice("Not notifying about Firefox: reminders are off")
            return
        }
        send(problem)
    }

    private static var firefoxIsInstalled: Bool {
        FirefoxChannel.bundleIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    private static var firefoxIsRunning: Bool {
        NSWorkspace.shared.runningApplications.contains {
            !$0.isTerminated && FirefoxChannel.bundleIDs.contains($0.bundleIdentifier ?? "")
        }
    }

    private func send(_ problem: FirefoxHealth.Problem) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Chronos isn't getting sites from Firefox"
        content.body = FirefoxHealth.describe(problem)
        content.categoryIdentifier = Self.category
        let request = UNNotificationRequest(identifier: Self.noticeID, content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            do {
                // Asks only the first time; after that, says what was answered.
                guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                    log.error("Notifications aren't allowed, so Chronos can't say Firefox's sites stopped")
                    return
                }
                try await center.add(request)
            } catch {
                log.error("Couldn't notify about Firefox: \(error, privacy: .public)")
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.notification.request.identifier == Self.noticeID else { return }
        let action = response.actionIdentifier
        await MainActor.run {
            switch action {
            case Self.dontRemind:
                FirefoxReminders.on = false
                log.notice("Firefox reminders turned off from the notification")
            case UNNotificationDefaultActionIdentifier:
                Viewer.showSettings(.firefox)
            default:
                break
            }
        }
    }
}
