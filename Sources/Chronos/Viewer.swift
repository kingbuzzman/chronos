import AppKit
import ChronosCore

/// Opening the viewer, which is nested in the recorder's bundle, from the menu and from notifications.
@MainActor enum Viewer {
    /// Opens the viewer, or brings its window forward if it's already open.
    static func open(arguments: [String] = []) {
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

    /// Opens the viewer's Settings at `pane`: asks a running viewer, or starts one that opens them.
    static func showSettings(_ pane: SettingsPane = .schedule) {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: BundleID.viewer).isEmpty else {
            open(arguments: [ViewerChannel.settingsArgument, pane.rawValue])
            return
        }
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: BundleID.viewer)
        DistributedNotificationCenter.default().postNotificationName(
            ViewerChannel.showSettings,
            object: nil,
            userInfo: ["pane": pane.rawValue],
            deliverImmediately: true
        )
    }
}
