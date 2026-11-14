import SwiftUI
import WhoNeedsSleepCore

@main
struct WhoNeedsSleepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            StatusMenu(model: appDelegate.model)
        } label: {
            MenuBarIcon(state: appDelegate.model.state)
        }
    }
}

/// Disarmed or agent-armed at a glance.
struct MenuBarIcon: View {
    let state: Decision

    var body: some View {
        switch state {
        case .armed:
            Image(systemName: "cup.and.heat.waves.fill")
                .accessibilityLabel("who-needs-sleep: agent-armed")
        case .disarmed:
            Image(systemName: "moon.zzz")
                .accessibilityLabel("who-needs-sleep: disarmed")
        }
    }
}

struct StatusMenu: View {
    let model: AppModel

    var body: some View {
        Text(model.state.description)
        switch model.state {
        case .armed:
            Text("Closing the lid won't sleep the Mac.")
        case .disarmed:
            Text("Closing the lid sleeps the Mac.")
        }
        if model.disarmFailed {
            Text("Couldn't clear the lid-sleep flag. Retrying.")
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
}
