import ChronosCore
import Foundation
import os

private let log = Logger(subsystem: BundleID.recorder, category: "firefox")

/// The recorder's side of chronos-ff, the Firefox extension: the domain it last reported, and asking it for the
/// current one. See `FirefoxChannel`.
@MainActor final class FirefoxLink {
    /// The domain of Firefox's tab in front, as last reported; nil until the extension answers. '' when the tab has
    /// none, such as a new tab.
    private(set) var domain: String?
    /// When the extension last reported a domain, whether or not Firefox was in front; nil if never.
    private(set) var lastReport: Date?
    /// A report came in.
    var onReport: () -> Void = {}
    /// The extension was asked, so an answer is due.
    var onAsk: () -> Void = {}
    private var reports: (any NSObjectProtocol)?

    init() {
        reports = DistributedNotificationCenter.default().addObserver(
            forName: FirefoxChannel.domainReported,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let domain = notification.userInfo?["domain"] as? String ?? ""
            MainActor.assumeIsolated { self?.reported(domain) }
        }
    }

    /// Forgets the last report and asks the extension for the current domain. Its answer arrives as a report; until
    /// then, `domain` is nil, so nothing stale is ever used. If nobody answers, it stays nil.
    func ask() {
        domain = nil
        log.debug("Asking chronos-ff for the domain")
        DistributedNotificationCenter.default().postNotificationName(
            FirefoxChannel.ask,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        onAsk()
    }

    private func reported(_ domain: String) {
        // Only ever a domain: anything longer isn't one.
        guard domain.count <= FirefoxChannel.longestDomain else { return }
        log.debug("chronos-ff reported \(domain, privacy: .private)")
        self.domain = domain
        lastReport = Date()
        if !FirefoxReminders.extensionSeen { FirefoxReminders.extensionSeen = true }
        onReport()
    }
}
