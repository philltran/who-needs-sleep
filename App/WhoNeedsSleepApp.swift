import SwiftUI
import WhoNeedsSleepCore

@main
struct WhoNeedsSleepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            StatusMenu(model: appDelegate.model)
        } label: {
            MenuBarIcon(indicator: appDelegate.model.indicator)
        }
    }
}

/// Disarmed, agent-armed or warning at a glance.
struct MenuBarIcon: View {
    let indicator: MenuBarIndicator

    var body: some View {
        switch indicator {
        case .agentArmed:
            Image(systemName: "cup.and.heat.waves.fill")
                .accessibilityLabel("who-needs-sleep: agent-armed")
        case .disarmed:
            Image(systemName: "moon.zzz")
                .accessibilityLabel("who-needs-sleep: disarmed")
        case .warning:
            Image(systemName: "exclamationmark.triangle")
                .accessibilityLabel("who-needs-sleep: warning")
        }
    }
}

struct StatusMenu: View {
    let model: AppModel

    var body: some View {
        Text(model.state.description)
        switch model.state {
        case .armed:
            if let since = model.armedSince {
                Text("Armed since \(since.menuTime).")
            }
            Text("Closing the lid won't sleep the Mac.")
        case .disarmed(let reason):
            Text("Closing the lid sleeps the Mac.")
            if case .guardCannotConfirm = reason {
                Text("Relaunch who-needs-sleep to try arming again.")
            }
            if model.turningWatchdogOn {
                Text("Turning the watchdog on…")
            } else {
                watchdogFix
            }
        }
        if model.disarmFailed {
            Text("Couldn't clear the lid-sleep flag. Retrying.")
        }
        if let failure = model.guardFailure {
            switch failure.lidState {
            case .closed:
                Text("Guard failure: the Mac slept at \(failure.sleptAt.menuTime) while armed with the lid closed.")
            case .unknown:
                Text("Guard failure: the Mac slept at \(failure.sleptAt.menuTime) while armed (lid state unknown).")
            }
            Button("Dismiss") {
                model.dismissGuardFailure()
            }
        }
        if model.displayStayedOn {
            Text("The display couldn't be turned off with the lid closed.")
            Button("Dismiss") {
                model.dismissDisplayStayedOn()
            }
        }
        if model.watchedAgentsUnreadable {
            Text("The watched-agent setting can't be read, so no agent is watched.")
        }
        Divider()
        Button("Quit who-needs-sleep") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    /// The button for the watchdog problem the state names, if it has one.
    @ViewBuilder private var watchdogFix: some View {
        switch model.state.watchdogFix {
        case .turnOn:
            Button("Turn On Watchdog") {
                model.turnOnWatchdog()
            }
        case .openLoginItemsSettings:
            Button("Open Login Items Settings") {
                model.openLoginItemsSettings()
            }
        case .turnOnAgain:
            Button("Turn On Watchdog Again") {
                model.turnOnWatchdogAgain()
            }
        case nil:
            EmptyView()
        }
    }
}

extension Date {
    /// The time, with the date too when it isn't today, as for an arming
    /// resumed from an earlier run.
    var menuTime: String {
        Calendar.current.isDateInToday(self)
            ? formatted(date: .omitted, time: .shortened) : formatted(date: .abbreviated, time: .shortened)
    }
}
