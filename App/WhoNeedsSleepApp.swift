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

/// What closing the lid will do, at a glance (ADR-0012). Interim SF Symbols
/// until the custom glyphs land, with starting up as the disarmed symbol,
/// dimmed.
struct MenuBarIcon: View {
    let indicator: MenuBarIndicator

    var body: some View {
        Image(nsImage: Self.image(for: indicator.look))
            .accessibilityLabel(indicator.sentence)
            .help(indicator.sentence)
    }

    private static func symbolName(for look: MenuBarIndicator.Look) -> String {
        switch look {
        case .agentArmed: "cup.and.heat.waves.fill"
        case .manualOverride: "timer"
        case .disarmed, .starting: "moon.zzz"
        case .warningWillSleep: "exclamationmark.triangle"
        case .warningMayNotSleep: "exclamationmark.triangle.fill"
        }
    }

    /// A template image, so it follows light, dark and tinted menu bars.
    /// Every look goes through here at the same point size, but the symbols
    /// don't share a canvas, so the width can still change between looks.
    /// ADR-0012's fixed 16×16 canvas comes with the custom glyphs. Starting up
    /// is drawn at reduced alpha, since a template image is drawn from its
    /// alpha alone; a SwiftUI opacity may not survive the status item.
    private static func image(for look: MenuBarIndicator.Look) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        guard
            let symbol = NSImage(systemSymbolName: symbolName(for: look), accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        else { return NSImage() }
        guard look == .starting else { return symbol }
        let dimmed = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.4)
            return true
        }
        dimmed.isTemplate = true
        return dimmed
    }
}

struct StatusMenu: View {
    /// The manual override's durations. Settings make them configurable
    /// later.
    static let overrideHours = [1, 2, 4]

    let model: AppModel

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
