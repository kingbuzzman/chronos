import AppKit
import ApplicationServices
import ChronosCore

/// The menu bar icon and its menu. The totals are read when the menu opens; nothing updates in the background.
@MainActor final class StatusMenu: NSObject, NSMenuDelegate {
    private let recorder: Recorder
    private let allowances: AllowanceWatcher
    private let firefox: FirefoxCheck
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    init(recorder: Recorder, allowances: AllowanceWatcher, firefox: FirefoxCheck) {
        self.recorder = recorder
        self.allowances = allowances
        self.firefox = firefox
        super.init()
        // A template image: macOS tints it for light and dark menu bars.
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            Logo.drawWatch(in: context, rect: rect, color: CGColor(gray: 0, alpha: 1))
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "Chronos"
        item.button?.image = icon
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let apps = recorder.today()
        let today = apps.reduce(0) { $0 + $1.seconds }
        menu.addItem(info("Today: \(formatDuration(today))", hover: formatDurationPrecisely(today)))
        if let top = apps.first {
            menu.addItem(
                info("Top: \(top.name) — \(formatDuration(top.seconds))", hover: formatDurationPrecisely(top.seconds))
            )
        }
        if !AXIsProcessTrusted() {
            menu.addItem(info("⚠︎ Accessibility not allowed: sites and Terminal programs aren't recorded"))
        }
        for app in recorder.details.denied.sorted() {
            menu.addItem(info("⚠︎ Automation not allowed for \(app): only its app time is recorded"))
        }
        if allowances.hasAllowances, allowances.notificationsDenied {
            menu.addItem(info("⚠︎ Notifications not allowed: you won't hear when an allowance runs out"))
        }
        if let problem = firefox.problem {
            menu.addItem(info("⚠︎ Firefox's sites aren't reaching Chronos", hover: FirefoxHealth.describe(problem)))
        }
        // Noticed next time, if turned off in System Settings since.
        allowances.refreshPermission()
        menu.addItem(.separator())
        menu.addItem(action("Open Viewer", #selector(openViewer)))
        if FirefoxCheck.firefoxIsInstalled {
            menu.addItem(action("Check Firefox Connection…", #selector(checkFirefox)))
        }
        menu.addItem(.separator())
        let settings = action("Settings…", #selector(openSettings), key: ",")
        // macOS 27 can add its own icon to an item named like this one.
        if #available(macOS 27, *) { settings.preferredImageVisibility = .hidden }
        menu.addItem(settings)
        menu.addItem(action("Quit", #selector(quit), key: "q"))
    }

    /// Opens the viewer, or brings its window forward if it's already open.
    @objc private func openViewer() {
        launchViewer()
    }

    /// Opens the viewer's Settings: asks a running viewer, or starts one that opens them.
    @objc private func openSettings() {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: BundleID.viewer).isEmpty else {
            launchViewer(arguments: [ViewerChannel.settingsArgument])
            return
        }
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: BundleID.viewer)
        DistributedNotificationCenter.default().postNotificationName(
            ViewerChannel.showSettings,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    /// Checks every link from chronos-ff to Chronos now, and shows how each one did.
    @objc private func checkFirefox() {
        Task {
            let health = await firefox.check()
            let alert = NSAlert()
            alert.messageText =
                health.problem == nil
                ? "Firefox's sites are reaching Chronos" : "Firefox's sites aren't reaching Chronos"
            alert.informativeText = health.lines(now: Int(Date().timeIntervalSince1970)).joined(separator: "\n")
            // A background app's alert would open behind the app in front.
            NSApp.activate()
            alert.runModal()
        }
    }

    private func launchViewer(arguments: [String] = []) {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Chronos.app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        // Apps opened this way don't inherit the environment, so pass on a database other than the real one.
        if let database = ProcessInfo.processInfo.environment["CHRONOS_DATABASE"] {
            configuration.environment = ["CHRONOS_DATABASE": database]
        }
        // Since macOS 14, an app only comes to the front if the app in front agrees.
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: BundleID.viewer)
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func info(_ title: String, hover: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.toolTip = hover
        return item
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }
}
