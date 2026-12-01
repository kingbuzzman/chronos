import AppKit
import ChronosCore
import Foundation
import SwiftUI

/// Firefox: whether Chronos says when chronos-ff's sites stop arriving, and a check of every link from it to Chronos.
struct FirefoxSettings: View {
    private static let logCommand =
        #"log stream --predicate 'subsystem == "com.kingbuzzman.chronos"' --level debug"#

    @AppStorage(FirefoxReminders.key, store: FirefoxReminders.defaults) private var reminders = true
    @State private var checking = false
    @State private var health: FirefoxHealth?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                """
                Firefox tells Chronos which site you're on through chronos-ff, its extension. If no site has come \
                2 minutes after Firefox comes to the front, the menu bar's menu shows a warning; after an hour, \
                Chronos sends a notification.
                """
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Toggle("Notify me when Firefox's sites stop reaching Chronos", isOn: $reminders)

            Divider()

            HStack {
                Button("Check Now", action: check).disabled(checking)
                if checking { ProgressView().controlSize(.small) }
            }

            if let health {
                Notice(
                    symbol: health.problem == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                    color: health.problem == nil ? .green : .orange
                ) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(health.problem == nil ? "Firefox's sites are reaching Chronos." : "Something's wrong.")
                            .bold()
                        ForEach(health.lines, id: \.self) { Text($0) }
                    }
                    .textSelection(.enabled)
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 6) {
                Text("Still stuck?").font(.callout.bold())
                Text(
                    """
                    chronos-ff's toolbar button in Firefox shows a red ! while it can't reach Chronos; click it to \
                    see why, when Chronos last asked and what it last sent. Each step also goes to the system log, \
                    sites hidden:
                    """
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Text(Self.logCommand).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .padding(20)
    }

    private func check() {
        checking = true
        Task {
            let running = NSWorkspace.shared.runningApplications.contains {
                !$0.isTerminated && FirefoxChannel.bundleIDs.contains($0.bundleIdentifier ?? "")
            }
            health = await FirefoxHealth.check(firefoxRunning: running)
            checking = false
        }
    }
}
