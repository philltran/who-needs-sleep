import SwiftUI
import WhoNeedsSleepCore

/// The Settings window (#19): general settings, the watched agents, the
/// safety rules and the Permissions section. Every change is saved at once
/// and takes effect without relaunching. A stored value that can't be read
/// is never shown or saved over as the defaults: its section says so, and
/// only a confirmed Reset to Defaults… replaces it.
struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettings(model: model)
            }
            Tab("Agents", systemImage: "terminal") {
                AgentSettings(model: model)
            }
            Tab("Safety", systemImage: "shield") {
                SafetySettingsForm(model: model)
            }
            Tab("Permissions", systemImage: "checkmark.shield") {
                PermissionsSettings(model: model)
            }
        }
        .frame(width: 560, height: 460)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    let model: AppModel
    @State private var loginItem = LoginItemStatus()
    @State private var overrideHours: Stored<[Int]>?
    /// What the durations held when read, so a save never writes over a
    /// change made meanwhile.
    @State private var overrideVersion: StoredSettingVersion?
    @State private var saveError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Open who-needs-sleep at login", isOn: startAtLogin)
                    .disabled(loginItem.state == nil || loginItem.busy)
                if loginItem.state == .requiresApproval {
                    LabeledContent("Needs approval in Login Items") {
                        Button("Open Login Items Settings") { model.openLoginItemsSettings() }
                    }
                }
                if let error = loginItem.error {
                    ErrorText(error)
                }
            } header: {
                Text("Start at Login")
            }

            Section {
                switch overrideHours {
                case nil:
                    EmptyView()
                case .unreadable:
                    UnreadableSetting(
                        what: "override durations",
                        consequence: "Keep Awake Manually offers only Until I Turn It Off",
                        labels: Self.slotNames,
                        reset: resetOverrideHours)
                case .value(let hours):
                    ForEach(hours.indices, id: \.self) { slot in
                        Stepper(value: hourBinding(hours, slot: slot), in: OverrideDurations.hourRange) {
                            LabeledContent(Self.slotNames[slot], value: Self.hoursText(hours[slot]))
                        }
                    }
                }
                if let saveError {
                    ErrorText(saveError)
                }
            } header: {
                Text("Keep Awake Manually")
            } footer: {
                Text("The durations the menu offers, besides Until I Turn It Off. The menu lists each once, shortest first.")
                    .settingsFooter()
            }

            Section {
                LabeledContent("Link wns into ~/.local/bin, without sudo") {
                    Button("Install Command-Line Tool…") {
                        Task { await CommandLineToolInstall.run() }
                    }
                }
            } header: {
                Text("Command-Line Tool")
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        // Picks up an approval or a change made in System Settings.
        .task { await loginItem.poll() }
    }

    private static let slotNames = ["First choice", "Second choice", "Third choice"]

    private static func hoursText(_ hours: Int) -> String {
        hours == 1 ? "1 hour" : "\(hours) hours"
    }

    private var startAtLogin: Binding<Bool> {
        Binding(
            get: { loginItem.state == .enabled || loginItem.state == .requiresApproval },
            set: { on in
                Task { await loginItem.set(on: on) }
            })
    }

    private func hourBinding(_ hours: [Int], slot: Int) -> Binding<Int> {
        Binding(
            get: { hours[slot] },
            set: { value in
                var changed = hours
                changed[slot] = value
                save(changed)
            })
    }

    private func load() {
        overrideVersion = StoredSettingVersion.read(OverrideDurations.key, in: UserDefaults.standard)
        do {
            overrideHours = .value(try OverrideDurations.stored(in: UserDefaults.standard))
        } catch {
            overrideHours = .unreadable
        }
    }

    /// Re-reads first: a value that changed meanwhile, or has turned
    /// unreadable, isn't written over, and the reload shows what's stored.
    private func save(_ hours: [Int]) {
        guard let overrideVersion else { return }
        do {
            try OverrideDurations.save(hours, in: UserDefaults.standard, over: overrideVersion)
            saveError = nil
        } catch is StoredSettingUnreadable {
            saveError = nil
        } catch is StoredSettingChanged {
            saveError = changedNotice
        } catch {
            saveError = "Couldn't save the durations."
        }
        load()
        model.settingsChanged()
    }

    private func resetOverrideHours() {
        UserDefaults.standard.removeObject(forKey: OverrideDurations.key)
        load()
        model.settingsChanged()
    }
}

// MARK: - Agents

private struct AgentSettings: View {
    let model: AppModel
    @State private var rows: Stored<[WatchedAgentRow]>?
    /// What the list held when read, so a save never writes over a change
    /// made meanwhile, such as a definition added by hand.
    @State private var version: StoredSettingVersion?
    @State private var saveError: String?

    var body: some View {
        Form {
            Section {
                switch rows {
                case nil:
                    EmptyView()
                case .unreadable:
                    UnreadableSetting(
                        what: "watched-agent list", consequence: "no agent is watched",
                        labels: WatchedAgent.defaults.map(\.name), reset: reset)
                case .value(let current):
                    ForEach(current.indices, id: \.self) { index in
                        AgentRow(row: rowBinding(current, index: index))
                    }
                }
                if let saveError {
                    ErrorText(saveError)
                }
            } header: {
                Text("Watched Agents")
            } footer: {
                Text("A watched agent arms the app while it's busy: asking macOS to stay awake, or running a tool command. Its hold-off is how long it stays busy after both stop. T3 Code is busy only while its own setting, “Keep awake while agents work”, is keeping the Mac awake.")
                    .settingsFooter()
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
    }

    private func rowBinding(_ rows: [WatchedAgentRow], index: Int) -> Binding<WatchedAgentRow> {
        Binding(
            get: { rows[index] },
            set: { row in
                var changed = rows
                changed[index] = row
                save(changed)
            })
    }

    private func load() {
        version = StoredSettingVersion.read(WatchedAgentSettings.key, in: UserDefaults.standard)
        do {
            rows = .value(try WatchedAgentSettings.rows(in: UserDefaults.standard))
        } catch {
            rows = .unreadable
        }
    }

    /// Keeps the rows on screen as edited, so an unchecked row set outside
    /// Settings can be checked again until the window next opens.
    /// Re-reads first: a list that changed meanwhile, or has turned
    /// unreadable, isn't written over, and the reload shows what's stored.
    private func save(_ changed: [WatchedAgentRow]) {
        guard let version else { return }
        do {
            try WatchedAgentSettings.save(rows: changed, in: UserDefaults.standard, over: version)
            rows = .value(changed)
            self.version = StoredSettingVersion.read(WatchedAgentSettings.key, in: UserDefaults.standard)
            saveError = nil
        } catch is StoredSettingUnreadable {
            saveError = nil
            load()
        } catch is StoredSettingChanged {
            saveError = changedNotice
            load()
        } catch {
            saveError = "Couldn't save the watched agents."
        }
        model.settingsChanged()
    }

    private func reset() {
        UserDefaults.standard.removeObject(forKey: WatchedAgentSettings.key)
        load()
        model.settingsChanged()
    }
}

private struct AgentRow: View {
    @Binding var row: WatchedAgentRow

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Toggle(isOn: $row.isWatched) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name)
                    if case .setOutsideSettings = row.source {
                        Text("Set outside Settings. Unchecking removes it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Stepper(value: $row.holdOff, in: WatchedAgentSettings.holdOffRange, step: 10) {
                Text("Hold-off \(Duration.seconds(row.holdOff).spoken)")
                    .monospacedDigit()
            }
            .disabled(!row.isWatched)
            .fixedSize()
        }
    }
}

// MARK: - Safety

private struct SafetySettingsForm: View {
    let model: AppModel
    @State private var settings: Stored<SafetySettings>?
    /// What the settings held when read, so a save never writes over a
    /// change made meanwhile.
    @State private var version: StoredSettingVersion?
    @State private var saveError: String?

    var body: some View {
        Form {
            switch settings {
            case nil:
                EmptyView()
            case .unreadable:
                Section {
                    UnreadableSetting(
                        what: "safety settings", consequence: "the app won't arm",
                        labels: ["Battery cap", "Battery floor", "Thermal rule", "Hot bag"], reset: reset)
                }
            case .value(let current):
                editor(current)
            }
            if let saveError {
                Section {
                    ErrorText(saveError)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
    }

    @ViewBuilder private func editor(_ current: SafetySettings) -> some View {
        // A closure, not `set: save`: that method reference's thunk crashes
        // the Swift 6.2.4 compiler's IR generation.
        let value = Binding(get: { current }, set: { save($0) })
        Section {
            Stepper(value: value.batteryCap, in: SafetySettings.batteryCapRange, step: 5 * 60) {
                LabeledContent("Battery cap", value: Duration.seconds(current.batteryCap).spoken)
            }
            Stepper(value: value.batteryFloor, in: SafetySettings.batteryFloorRange) {
                LabeledContent("Battery floor", value: "\(current.batteryFloor)%")
            }
        } header: {
            Text("Battery")
        } footer: {
            Text("On battery, the app disarms once a lid-closed session has lasted the battery cap, and at or below the battery floor. Neither can be switched off.")
                .settingsFooter()
        }
        Section {
            Toggle("Disarm when the Mac runs seriously hot", isOn: value.thermalRuleEnabled)
            Stepper(value: value.thermalDebounce, in: SafetySettings.thermalDebounceRange, step: 5) {
                LabeledContent("After", value: Duration.seconds(current.thermalDebounce).spoken)
            }
            .disabled(!current.thermalRuleEnabled)
            Toggle("Disarm when the Mac stays warm lid-closed on battery (hot bag)", isOn: value.hotBagEnabled)
            Stepper(value: value.hotBagDuration, in: SafetySettings.hotBagDurationRange, step: 60) {
                LabeledContent("After", value: Duration.seconds(current.hotBagDuration).spoken)
            }
            .disabled(!current.hotBagEnabled)
        } header: {
            Text("Heat")
        } footer: {
            Text("Critically hot always disarms at once, whatever these say.")
                .settingsFooter()
        }
    }

    private func load() {
        version = StoredSettingVersion.read(SafetySettings.key, in: UserDefaults.standard)
        do {
            settings = .value(try SafetySettings.stored(in: UserDefaults.standard))
        } catch {
            settings = .unreadable
        }
    }

    /// Re-reads first: a value that changed meanwhile, or has turned
    /// unreadable, isn't written over, and the reload shows what's stored.
    private func save(_ changed: SafetySettings) {
        guard let version else { return }
        do {
            try SafetySettings.save(changed, in: UserDefaults.standard, over: version)
            saveError = nil
        } catch is StoredSettingUnreadable {
            saveError = nil
        } catch is StoredSettingChanged {
            saveError = changedNotice
        } catch {
            saveError = "Couldn't save the safety settings."
        }
        load()
        model.settingsChanged()
    }

    private func reset() {
        UserDefaults.standard.removeObject(forKey: SafetySettings.key)
        load()
        model.settingsChanged()
    }
}

// MARK: - Permissions

private struct PermissionsSettings: View {
    let model: AppModel
    @State private var loginItem = LoginItemStatus()
    @State private var notifications: NotificationPermission?

    var body: some View {
        Form {
            Section {
                if let state = loginItem.state {
                    PermissionLine(title: "Start at login", row: .loginItem(state), act: act)
                        .disabled(loginItem.busy)
                }
                if let error = loginItem.error {
                    ErrorText(error)
                }
                PermissionLine(title: "Watchdog (crash protection)", row: watchdogRow, act: act)
                turnOffWatchdog
                if let notifications {
                    PermissionLine(title: "Notifications", row: .notifications(notifications), act: act)
                }
            } footer: {
                Text("Nothing here asks for a permission: notifications are asked for the first time there's something to show.")
                    .settingsFooter()
            }
        }
        .formStyle(.grouped)
        // Picks up a change made in System Settings while the window is open.
        .task { await loginItem.poll() }
        .task {
            while !Task.isCancelled {
                notifications = await NotificationPermission.current()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var watchdogRow: PermissionRow {
        if model.turningWatchdogOn { return PermissionRow(status: "Turning on…", tone: .neutral, fix: nil) }
        if model.turningWatchdogOff { return PermissionRow(status: "Turning off…", tone: .neutral, fix: nil) }
        return .watchdog(model.watchdogHealth, fix: model.state.watchdogFix, checking: model.showsStartingUp)
    }

    /// D19-3: also in the menu. Greyed out while the app needs its watchdog.
    @ViewBuilder private var turnOffWatchdog: some View {
        if model.watchdogRegistered, !model.turningWatchdogOn, !model.turningWatchdogOff {
            LabeledContent {
                Button("Turn Off Watchdog") { model.turnOffWatchdog() }
                    .disabled(model.turnOffWatchdogDisabled)
            } label: {
                Text("Turn the watchdog off")
                Text("The app won't arm without it. Greyed out while the app is armed or starting up.")
            }
        }
    }

    private func act(_ fix: PermissionFix) {
        switch fix {
        case .turnOnLoginItem:
            Task { await loginItem.set(on: true) }
        case .openLoginItemsSettings, .watchdog(.openLoginItemsSettings):
            model.openLoginItemsSettings()
        case .openNotificationSettings:
            SystemSettingsPane.openNotifications()
        case .watchdog(.turnOn):
            model.turnOnWatchdog()
        case .watchdog(.turnOnAgain):
            model.turnOnWatchdogAgain()
        }
    }
}

private struct PermissionLine: View {
    let title: String
    let row: PermissionRow
    let act: (PermissionFix) -> Void

    var body: some View {
        LabeledContent {
            if let fix = row.fix {
                Button(Self.label(fix)) { act(fix) }
            }
        } label: {
            Text(title)
            Label(row.status, systemImage: Self.symbol(row.tone))
                .foregroundStyle(row.tone == .attention ? Color.orange : Color.secondary)
        }
    }

    static func symbol(_ tone: PermissionRow.Tone) -> String {
        switch tone {
        case .ok: "checkmark.circle"
        case .neutral: "circle"
        case .attention: "exclamationmark.triangle"
        }
    }

    static func label(_ fix: PermissionFix) -> String {
        switch fix {
        case .turnOnLoginItem: "Turn On"
        case .openLoginItemsSettings, .watchdog(.openLoginItemsSettings): "Open Login Items Settings"
        case .openNotificationSettings: "Open Notification Settings"
        case .watchdog(.turnOn): "Turn On Watchdog"
        case .watchdog(.turnOnAgain): "Turn On Watchdog Again"
        }
    }
}

// MARK: - Shared

/// Shown when a save was refused because the stored value changed outside
/// Settings while the window was open.
private let changedNotice = "The setting changed outside Settings, so this now shows what's stored. Make the change again if you still want it."

/// A stored setting as read: its value, or unreadable.
private enum Stored<Value> {
    case value(Value)
    case unreadable
}

/// A stored value that can't be read (#19, D19-10): says so and what it
/// means, shows no value for any of its settings, and replaces it only after
/// a confirmed Reset to Defaults….
private struct UnreadableSetting: View {
    let what: String
    let consequence: String
    let labels: [String]
    let reset: () -> Void
    @State private var confirming = false

    var body: some View {
        Label("The stored \(what) can't be read, so \(consequence).", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
        ForEach(labels, id: \.self) { label in
            LabeledContent(label, value: "Can't be read")
                .disabled(true)
        }
        LabeledContent("Replace the stored value with the defaults") {
            Button("Reset to Defaults…") { confirming = true }
        }
        .confirmationDialog("Reset the \(what) to the defaults?", isPresented: $confirming) {
            Button("Reset to Defaults", role: .destructive, action: reset)
        } message: {
            Text("The stored value is replaced, and can't be recovered.")
        }
    }
}

private struct ErrorText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.red)
    }
}

extension View {
    fileprivate func settingsFooter() -> some View {
        font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
