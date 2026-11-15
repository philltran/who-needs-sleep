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

/// Disarmed, agent-armed, manual override or warning at a glance.
struct MenuBarIcon: View {
    let indicator: MenuBarIndicator

    var body: some View {
        switch indicator {
        case .agentArmed:
            Image(systemName: "cup.and.heat.waves.fill")
                .accessibilityLabel("who-needs-sleep: agent-armed")
        case .manualOverride:
            Image(systemName: "timer")
                .accessibilityLabel("who-needs-sleep: manual override")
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
    /// The manual override's durations. Settings make them configurable
    /// later.
    static let overrideHours = [1, 2, 4]

    let model: AppModel

    var body: some View {
        Text(model.state.description)
        switch model.state {
        case .armed(let reason):
            if let since = model.armedSince {
                Text("Armed since \(since.menuTime).")
            }
            // A busy agent is the reason; the override takes over after it.
            if case .agent = reason, let override = model.override {
                Text("Then \(ArmingReason.manualOverride(until: override.end).description).")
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
        Menu("Keep Awake Manually") {
            ForEach(StatusMenu.overrideHours, id: \.self) { hours in
                Button(hours == 1 ? "1 Hour" : "\(hours) Hours") {
                    model.keepAwakeManually(for: TimeInterval(hours) * 3600)
                }
            }
            Button("Until I Turn It Off") {
                model.keepAwakeManually(for: nil)
            }
        }
        if model.state.isArmed || model.override != nil {
            Button("Disarm") {
                model.disarm()
            }
        }
        Divider()
        Button("Install Command-Line Tool…") {
            Task { await CommandLineToolInstall.run() }
        }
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
    /// The 24-hour time, as in the arming reasons, with the date too when it
    /// isn't today, as for an arming resumed from an earlier run.
    var menuTime: String {
        Calendar.current.isDateInToday(self) ? clockTime : "\(formatted(date: .abbreviated, time: .omitted)) \(clockTime)"
    }
}

extension Decision {
    var isArmed: Bool {
        if case .armed = self { true } else { false }
    }
}
