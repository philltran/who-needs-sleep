import AppKit
import SwiftUI
import WhoNeedsSleepCore

/// Opens the first-run window at launch when `FirstRun` says to (#19,
/// D19-5): only while first run was never completed and the watchdog isn't
/// registered. An AppKit window, so the delegate opens it after the model
/// has started, which a second copy of the app never gets past (ADR-0014).
@MainActor
final class FirstRunWindow {
    private var window: NSWindow?

    func showIfNeeded(model: AppModel) {
        Task {
            let registration = await Self.readRegistration()
            guard FirstRun.atLaunch(in: UserDefaults.standard, watchdog: registration) == .show else { return }
            show(model: model)
        }
    }

    private func show(model: AppModel) {
        let view = FirstRunView(model: model) { [weak self] in
            self?.window?.close()
        }
        let controller = NSHostingController(rootView: view)
        // Only the minimum comes from the view, so the window can be made
        // larger, and is sized to the screen below.
        controller.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: controller)
        window.title = "Welcome to who-needs-sleep"
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        // Fits the screen's visible area, however small or scaled; the
        // content scrolls, and the button row stays in view.
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size
        window.setContentSize(
            NSSize(
                width: min(FirstRunView.idealSize.width, (visible?.width ?? .infinity) - 40),
                height: min(FirstRunView.idealSize.height, (visible?.height ?? .infinity) - 60)))
        window.center()
        self.window = window
        // A menu-bar app isn't active, so the window would open behind the
        // frontmost app's.
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
    }

    @concurrent
    private nonisolated static func readRegistration() async -> WatchdogRegistration {
        WatchdogLaunchAgent().registration()
    }
}

/// The first run: what the app does, start at login (on by default) and the
/// required crash protection. Done is enabled only once the watchdog is
/// registered and enabled (D19-11); closing the window any other way leaves
/// first run incomplete, so it opens again at the next launch while the
/// watchdog stays unregistered.
struct FirstRunView: View {
    let model: AppModel
    let close: () -> Void
    @State private var startAtLogin = true
    @State private var loginItemError: String?
    /// Done is applying Start at Login.
    @State private var finishing = false

    static let idealSize = CGSize(width: 520, height: 680)

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                content
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            // Outside the scroll, so crash protection and Done are always in
            // view.
            buttonRow
                .padding(16)
        }
        .frame(minWidth: 380, minHeight: 260)
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Welcome to who-needs-sleep")
                .font(.title2.bold())
            Text("It keeps your MacBook awake with the lid closed while a coding agent is working, so you can close the lid on a busy agent and carry the Mac somewhere else. The rest of the time, the Mac sleeps as usual.")
            Text("It arms only while a watched agent, such as Claude Code or Codex, is busy, or while you choose Keep Awake Manually in the menu.")
            VStack(alignment: .leading, spacing: 6) {
                Text("Safety rules")
                    .font(.headline)
                ForEach(Self.safetyRules, id: \.self) { rule in
                    Text("• \(rule)")
                }
                Text("• If it can't read something it depends on, it disarms.")
                Text("• Quitting disarms, and so does Disarm in the menu.")
                Text("You can change the numbers, and switch off the thermal rule and the hot bag, in Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            lockScreen
            Divider()
            Toggle("Start at login", isOn: $startAtLogin)
            if let loginItemError {
                Label(loginItemError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Enable crash protection (required)")
                    .font(.headline)
                Text("The watchdog is a small companion that relaunches the app if it crashes while armed, and disarms if it doesn't recover. The app won't arm without it. Turn it on below.")
            }
        }
    }

    private var buttonRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                crashProtection
                Spacer()
            }
            HStack {
                if model.watchdogRegistration != .enabled {
                    Text("Turn on crash protection to finish.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done", action: finish)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.watchdogRegistration != .enabled || finishing)
            }
        }
    }

    /// The safety rules as Policy applies them, in CONTEXT.md's terms, with
    /// the default numbers, so they can't drift from the rules.
    private static var safetyRules: [String] {
        let defaults = SafetySettings.defaults
        let cap = Duration.seconds(defaults.batteryCap).spoken
        let thermal = Duration.seconds(defaults.thermalDebounce).spoken
        let hotBag = Duration.seconds(defaults.hotBagDuration).spoken
        return [
            "Battery cap: a lid-closed session on battery ends after \(cap).",
            "Battery floor: on battery, at or below \(defaults.batteryFloor)%, it disarms and won't arm, with the lid open or closed.",
            "Thermal rule: it disarms when the Mac runs seriously hot for \(thermal), plugged in or not, and at once when it runs critically hot.",
            "Hot bag: it disarms when the Mac stays warm for \(hotBag) in a lid-closed session on battery, a sign it's in a bag.",
        ]
    }

    /// ADR-0008: the app turns the display off but doesn't lock the Mac.
    @ViewBuilder private var lockScreen: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Locking")
                .font(.headline)
            Text("When the lid closes while armed, the app turns the display off but doesn't lock the Mac. To have it lock then, set \"Require password after screen saver begins or display is turned off\" to Immediately in System Settings > Lock Screen.")
            Button("Open Lock Screen Settings") { SystemSettingsPane.openLockScreen() }
        }
    }

    /// The crash-protection status, or its fix, in the button row.
    @ViewBuilder private var crashProtection: some View {
        if model.turningWatchdogOn {
            Text("Turning the watchdog on…")
        } else if model.watchdogRegistration == .enabled, model.watchdogHealth == .healthy {
            Label("Crash protection is on.", systemImage: "checkmark.circle")
        } else if model.showsStartingUp {
            Text("Checking the watchdog…")
        } else {
            watchdogFix
        }
    }

    /// The menu's own fix, which the registrar carries out only while the
    /// state still offers it.
    @ViewBuilder private var watchdogFix: some View {
        switch model.state.watchdogFix {
        case .turnOn:
            Button("Turn On Watchdog") { model.turnOnWatchdog() }
        case .openLoginItemsSettings:
            Text("macOS needs you to allow it.")
            Button("Open Login Items Settings") { model.openLoginItemsSettings() }
        case .turnOnAgain:
            Button("Turn On Watchdog Again") { model.turnOnWatchdogAgain() }
        case nil:
            Text(PermissionRow.watchdog(model.watchdogHealth, fix: nil, checking: false).status)
        }
    }

    /// Applies Start at Login, off the main actor, then marks first run
    /// complete. A failed login item keeps the window open, so the user can
    /// turn it off and finish. Closing the window any other way applies
    /// nothing.
    private func finish() {
        finishing = true
        Task {
            defer { finishing = false }
            if startAtLogin, await LoginItem.state() != .enabled {
                loginItemError = await LoginItem.set(on: true)
                guard loginItemError == nil else { return }
            }
            FirstRun.markCompleted(in: UserDefaults.standard)
            close()
        }
    }
}
