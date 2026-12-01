package import Foundation

/// The file that tells Firefox where chronos-ff's host is, and whether what it says can work. Chronos writes it itself
/// (`repair`): an extension can't, and Firefox reads it each time chronos-ff connects.
package enum FirefoxRegistration: Equatable, Sendable {
    /// Firefox can start the host at this path.
    case ok(helper: String)
    /// No file: Firefox doesn't know the host exists.
    case missing
    /// The file isn't one Firefox will use for chronos-ff; why, as a phrase.
    case invalid(String)
    /// It points at a host that isn't there or can't run, such as one inside a Chronos.app since moved or deleted.
    case helperMissing(String)

    /// `~/Library/Application Support/Mozilla/NativeMessagingHosts/com.kingbuzzman.chronos.json`.
    package static var path: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/Mozilla/NativeMessagingHosts/\(FirefoxChannel.host).json"
            )
            .path
    }

    package static func check(at path: String = path) -> FirefoxRegistration {
        let files = FileManager.default
        guard files.fileExists(atPath: path) else { return .missing }
        guard let data = files.contents(atPath: path) else { return .invalid("it can't be read") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .invalid("it isn't JSON")
        }
        guard object["name"] as? String == FirefoxChannel.host else {
            return .invalid("its name isn't \(FirefoxChannel.host)")
        }
        guard object["type"] as? String == "stdio" else { return .invalid("its type isn't stdio") }
        guard (object["allowed_extensions"] as? [String])?.contains(FirefoxChannel.extensionID) == true else {
            return .invalid("it doesn't allow \(FirefoxChannel.extensionID)")
        }
        guard let helper = object["path"] as? String, !helper.isEmpty else { return .invalid("it names no host") }
        guard files.isExecutableFile(atPath: helper) else { return .helperMissing(helper) }
        return .ok(helper: helper)
    }

    /// The host inside the running Chronos.app, from the recorder or the viewer nested in it; nil outside a bundle, as
    /// with `swift run`.
    package static var bundledHelper: String? {
        let bundle = Bundle.main
        let helpers: URL
        switch bundle.bundleIdentifier {
        case BundleID.recorder: helpers = bundle.bundleURL.appendingPathComponent("Contents/Helpers")
        case BundleID.viewer: helpers = bundle.bundleURL.deletingLastPathComponent()
        default: return nil
        }
        let helper = helpers.appendingPathComponent("chronos-ff-host").path
        return FileManager.default.isExecutableFile(atPath: helper) ? helper : nil
    }

    /// Points Firefox at the running Chronos.app's host, unless it already does. Whichever copy of Chronos ran last
    /// wins, so moving the app, or running another build, fixes itself. Returns whether it wrote the file.
    @discardableResult package static func repair() throws -> Bool {
        guard let helper = bundledHelper else { return false }
        return try register(helper: helper)
    }

    /// Writes the file at `path` to point Firefox at `helper`, unless it already does. Returns whether it wrote it.
    @discardableResult package static func register(helper: String, at path: String = path) throws -> Bool {
        guard check(at: path) != .ok(helper: helper) else { return false }
        let registration: [String: Any] = [
            "name": FirefoxChannel.host,
            "description": "Chronos: relays the domain of Firefox's tab in front to the Chronos recorder",
            "path": helper,
            "type": "stdio",
            "allowed_extensions": [FirefoxChannel.extensionID],
        ]
        let data = try JSONSerialization.data(
            withJSONObject: registration,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        return true
    }
}

/// Whether the recorder sends a notification when Firefox's sites stop arriving. The recorder turns it off from the
/// notification's "Don't Remind Me", and Settings turns it on and off, so it's kept in the recorder's defaults, which the
/// viewer reaches by name.
package enum FirefoxReminders {
    package static let key = "firefoxReminders"

    package static var defaults: UserDefaults {
        // A suite named after the app's own bundle ID doesn't work.
        Bundle.main.bundleIdentifier == BundleID.recorder
            ? .standard : UserDefaults(suiteName: BundleID.recorder) ?? .standard
    }

    package static var on: Bool {
        get { defaults.object(forKey: key) as? Bool ?? true }
        set { defaults.set(newValue, forKey: key) }
    }

    /// chronos-ff has reported a domain at least once, so it was installed. Until then nothing is said about it: having
    /// Firefox doesn't mean wanting its sites in Chronos.
    package static var extensionSeen: Bool {
        get { defaults.bool(forKey: "firefoxExtensionSeen") }
        set { defaults.set(newValue, forKey: "firefoxExtensionSeen") }
    }
}

/// What a check of the way from chronos-ff to the recorder found: each link, and the first one broken, if any.
package struct FirefoxHealth: Equatable, Sendable {
    package enum Problem: Equatable, Sendable {
        case notRegistered
        case registrationBroken(String)
        case helperMissing(String)
        /// Firefox isn't running the host: the extension isn't installed, is disabled, or can't start it.
        case notConnected
        /// The host is running, so the extension is connected, but no domain came back.
        case notAnswering(rejected: Int)
        /// No domain came while Firefox was in front, and Firefox has since closed, so there's nothing left to ask.
        case quiet
    }

    package var firefoxRunning: Bool
    package var registration: FirefoxRegistration
    /// The host answered the ping.
    package var helperAnswered: Bool
    /// The extension reported a domain after being asked.
    package var extensionAnswered: Bool
    /// Messages from the extension the host threw away as not a domain, since it started.
    package var rejected: Int

    package init(
        firefoxRunning: Bool,
        registration: FirefoxRegistration,
        helperAnswered: Bool = false,
        extensionAnswered: Bool = false,
        rejected: Int = 0
    ) {
        self.firefoxRunning = firefoxRunning
        self.registration = registration
        self.helperAnswered = helperAnswered
        self.extensionAnswered = extensionAnswered
        self.rejected = rejected
    }

    /// Repairs and reads the registration and, with Firefox running, pings the host and asks the extension for its domain
    /// (without the recorder forgetting the one it has), giving both up to `timeout` to answer. Asking separately from
    /// pinging lets an older host, which doesn't know pings, still prove the extension works.
    @MainActor package static func check(firefoxRunning: Bool, timeout: Duration = .seconds(5)) async -> FirefoxHealth {
        // If it can't be written, reading it says why.
        _ = try? FirefoxRegistration.repair()
        var health = FirefoxHealth(firefoxRunning: firefoxRunning, registration: FirefoxRegistration.check())
        guard firefoxRunning else { return health }
        let answers = Answers()
        defer { answers.stop() }
        let center = DistributedNotificationCenter.default()
        center.postNotificationName(FirefoxChannel.ping, object: nil, userInfo: nil, deliverImmediately: true)
        center.postNotificationName(FirefoxChannel.ask, object: nil, userInfo: nil, deliverImmediately: true)
        let deadline = ContinuousClock.now + timeout
        while !(answers.rejected != nil && answers.domain) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        health.helperAnswered = answers.rejected != nil
        health.extensionAnswered = answers.domain
        health.rejected = answers.rejected ?? 0
        return health
    }

    /// Nil while domains arrive, whatever else looks off: the extension answering is the proof that matters. With
    /// Firefox closed, only a broken registration counts, since nothing can be asked.
    package var problem: Problem? {
        if firefoxRunning, extensionAnswered { return nil }
        if let problem = registrationProblem { return problem }
        guard firefoxRunning else { return nil }
        return helperAnswered ? .notAnswering(rejected: rejected) : .notConnected
    }

    private var registrationProblem: Problem? {
        switch registration {
        case .ok: nil
        case .missing: .notRegistered
        case .invalid(let why): .registrationBroken(why)
        case .helperMissing(let path): .helperMissing(path)
        }
    }

    /// Why Chronos can fail to fix the registration itself.
    private static let cantRegister =
        "Open Chronos.app rather than a build run from Terminal, and check you can write to "
        + "~/Library/Application Support/Mozilla."

    /// What's wrong and what to do about it, for a notification.
    package static func describe(_ problem: Problem) -> String {
        switch problem {
        case .notRegistered:
            "Firefox doesn't know where Chronos's helper is, and Chronos couldn't tell it. " + cantRegister
        case .registrationBroken(let why):
            "Firefox's registration of Chronos's helper won't work: \(why), and Chronos couldn't replace it. "
                + cantRegister
        case .helperMissing(let path):
            "Firefox is registered to start a helper that isn't there: \(path), and Chronos couldn't replace it. "
                + cantRegister
        case .notConnected:
            "chronos-ff isn't connected. Check it's installed and enabled in Firefox: a temporary add-on is gone "
                + "after Firefox restarts."
        case .notAnswering(let rejected):
            "chronos-ff is connected but didn't say which site you're on"
                + (rejected > 0 ? ", and the helper threw away \(rejected) of its messages" : "")
                + ". Its toolbar button shows what it last sent."
        case .quiet:
            "chronos-ff didn't say which site you were on while Firefox was in front. Check in Chronos's Settings, "
                + "with Firefox open, to find out why."
        }
    }

    /// One line per link, for Settings' check.
    package var lines: [String] {
        var lines: [String] = []
        if case .ok(let helper) = registration {
            lines.append("✓ Registered with Firefox: \(helper)")
        } else if let registrationProblem {
            lines.append("✗ " + Self.describe(registrationProblem))
        }
        guard firefoxRunning else {
            lines.append("– Firefox isn't running, so chronos-ff can't be asked. Open it and check again.")
            return lines
        }
        switch (helperAnswered, extensionAnswered) {
        case (true, true):
            lines.append("✓ chronos-ff is connected and answered with the site in front")
        case (true, false):
            lines.append("✗ chronos-ff is connected, but didn't answer with the site in front")
        case (false, true):
            // The site came through the helper, so it's running: one from before the last build, which Firefox keeps
            // until chronos-ff reconnects, and too old to answer the check.
            lines.append("✓ chronos-ff is connected and answered with the site in front")
            lines.append("⚠︎ Its helper is an older version. Reload chronos-ff in Firefox to update it.")
        case (false, false):
            lines.append("✗ chronos-ff isn't connected: its helper didn't answer")
        }
        if rejected > 0 { lines.append("⚠︎ The helper threw away \(rejected) messages from chronos-ff") }
        return lines
    }
}

/// What came back while `FirefoxHealth.check` waits.
@MainActor private final class Answers {
    /// The host's count of thrown-away messages, once it has answered the ping.
    var rejected: Int?
    /// The extension reported a domain.
    var domain = false
    private var observers: [any NSObjectProtocol] = []

    init() {
        let center = DistributedNotificationCenter.default()
        observers.append(
            center.addObserver(forName: FirefoxChannel.pong, object: nil, queue: .main) { [weak self] note in
                let rejected = note.userInfo?["rejected"] as? Int ?? 0
                MainActor.assumeIsolated { self?.rejected = rejected }
            }
        )
        observers.append(
            center.addObserver(forName: FirefoxChannel.domainReported, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.domain = true }
            }
        )
    }

    func stop() {
        for observer in observers { DistributedNotificationCenter.default().removeObserver(observer) }
        observers = []
    }
}
