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

        Window("History", id: HistoryView.windowID) {
            HistoryView(model: appDelegate.model)
        }
        .defaultSize(width: 1100, height: 420)
        // Opened only from the menu, never at launch or by restoration.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView(model: appDelegate.model)
        }
    }
}

/// What closing the lid will do, at a glance (ADR-0012): the app's own glyphs
/// (docs/design/icons.md), with starting up as the disarmed glyph, dimmed.
struct MenuBarIcon: View {
    let indicator: MenuBarIndicator

    var body: some View {
        Image(nsImage: Self.image(for: indicator.look))
            .accessibilityLabel(indicator.sentence)
            .help(indicator.sentence)
    }

    /// The generated asset symbols, so a missing glyph fails the build rather
    /// than blanking the status item.
    private static func resource(for look: MenuBarIndicator.Look) -> ImageResource {
        switch look {
        case .agentArmed: .menuBarAgentArmed
        case .manualOverride: .menuBarManualOverride
        case .disarmed, .starting: .menuBarDisarmed
        case .warningWillSleep: .menuBarWarningWillSleep
        case .warningMayNotSleep: .menuBarWarningMayNotSleep
        }
    }

    /// A template image from the asset catalog, so it follows light, dark and
    /// tinted menu bars. Every glyph is on the same 16×16 canvas, so the
    /// status item's width doesn't change between looks. Starting up is drawn
    /// at reduced alpha, since a template image is drawn from its alpha alone;
    /// a SwiftUI opacity may not survive the status item.
    private static func image(for look: MenuBarIndicator.Look) -> NSImage {
        let glyph = NSImage(resource: resource(for: look))
        guard look == .starting else { return glyph }
        let dimmed = NSImage(size: glyph.size, flipped: false) { rect in
            glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.4)
            return true
        }
        dimmed.isTemplate = true
        return dimmed
    }
}

struct StatusMenu: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(model.indicator.menuLine)
        if let stateLine = model.indicator.stateLine {
            Text(stateLine)
        }
        switch model.state {
        case .armed(let reason):
            if let since = model.armedSince {
                Text("Armed since \(since.menuTime).")
            }
            // A busy agent is the reason; the override takes over after it.
            if case .agent = reason, let override = model.override {
                Text("Then \(ArmingReason.manualOverride(until: override.end).description).")
            }
        case .disarmed(let reason):
            // A lost connection is reopened on its own; nothing else
            // recovers without a relaunch.
            if case .guardCannotConfirm(let cannotConfirm) = reason, cannotConfirm != .connectionLost {
                Text("Relaunch who-needs-sleep to try arming again.")
            }
            if model.turningWatchdogOn {
                Text("Turning the watchdog on…")
            } else if !model.turningWatchdogOff {
                watchdogFix
            }
        }
        turnOffWatchdog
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
        if let lastSession = model.lastSessionLine {
            Divider()
            Text(lastSession)
        }
        if !model.alsoKeepingAwake.isEmpty {
            Divider()
            Section("Also keeping the Mac awake") {
                ForEach(model.alsoKeepingAwake, id: \.pid) { holder in
                    Text(holder.description)
                }
            }
        }
        Divider()
        Menu("Keep Awake Manually") {
            // The durations set in Settings. Unreadable, no timed slot is
            // offered; nothing disarms, as a running override keeps its end.
            switch model.overrideMenu {
            case .hours(let hours):
                ForEach(hours, id: \.self) { hours in
                    Button(hours == 1 ? "1 Hour" : "\(hours) Hours") {
                        model.keepAwakeManually(for: TimeInterval(hours) * 3600)
                    }
                }
            case .unreadable:
                Text("Can't read the override durations")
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
        // Only while the disarm holds off a busy agent (#80).
        if !model.heldOffAgents.isEmpty {
            Button("Allow Agents Again") {
                model.allowAgentsAgain()
            }
        }
        Divider()
        Button("History…") {
            openWindow(id: HistoryView.windowID)
            // A menu-bar app isn't active, so the window would open behind
            // the frontmost app's.
            NSApplication.shared.activate()
        }
        Button("Settings…") {
            openSettings()
            // As for History, so the window doesn't open behind.
            NSApplication.shared.activate()
        }
        .keyboardShortcut(",")
        Button("Install Command-Line Tool…") {
            Task { await CommandLineToolInstall.run() }
        }
        Button("Quit who-needs-sleep") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    /// "Turn Off Watchdog" while the watchdog is registered, disabled while
    /// the app needs it: armed, starting up, or a failed clear may have left
    /// the flag set. The menu's state lines already say why.
    @ViewBuilder private var turnOffWatchdog: some View {
        if model.turningWatchdogOff {
            Text("Turning the watchdog off…")
        } else if model.watchdogRegistered, !model.turningWatchdogOn {
            Button("Turn Off Watchdog") {
                model.turnOffWatchdog()
            }
            .disabled(model.turnOffWatchdogDisabled)
        }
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
