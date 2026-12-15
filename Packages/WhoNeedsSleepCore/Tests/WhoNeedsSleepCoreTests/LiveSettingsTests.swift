import Foundation
import Testing
import WhoNeedsSleepCore

/// Every setting the Settings window writes takes effect without relaunching
/// (#19): the next decision reads it.
@MainActor
@Suite("Settings take effect without relaunching")
struct LiveSettingsTests {
    let calls = CallLog()
    let store = InMemorySettingsStore()

    private func agentArming(sensors: any SafetySensors = FakeSafetySensors()) -> AgentArming {
        AgentArming(
            watching: store,
            controller: ArmingController(
                lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: FakeJournal(calls)),
            watchdog: .healthy, bootTime: FakeBootTime(booted: Recorded.start - 86400), sensors: sensors,
            latchJournal: FakeSafetyLatchJournal(), sessionLog: FakeSessionLog(),
            openSessionJournal: FakeOpenSessionJournal())
    }

    private var working: SystemSnapshot {
        SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
    }

    private var idle: SystemSnapshot {
        SystemSnapshot(processes: [Recorded.loginShell, Recorded.claudeCode], assertions: [])
    }

    @Test("unchecking a busy agent disarms at the next reading")
    func uncheckingDisarmsAtNextReading() throws {
        let arming = agentArming()
        #expect(arming.update(with: working, at: Recorded.start) == .armed(.agent(name: "Claude Code", pid: 48962)))

        try WatchedAgentSettings.store(
            rows: [WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 300, source: .builtIn)], in: store)
        arming.watch(from: store)

        #expect(arming.update(with: working, at: Recorded.start + 2) == .disarmed(.noBusyAgent))
    }

    @Test("checking an agent again arms on it at the next reading")
    func checkingArmsAtNextReading() throws {
        let arming = agentArming()
        try WatchedAgentSettings.store(
            rows: [WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 300, source: .builtIn)], in: store)
        arming.watch(from: store)
        #expect(arming.update(with: working, at: Recorded.start) == .disarmed(.noBusyAgent))

        store.removeObject(forKey: WatchedAgentSettings.key)
        arming.watch(from: store)

        #expect(arming.update(with: working, at: Recorded.start + 2) == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    @Test("a shorter hold-off applies to an agent already holding off")
    func holdOffChangeApplies() throws {
        let arming = agentArming()
        #expect(arming.update(with: working, at: Recorded.start) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(arming.update(with: idle, at: Recorded.start + 30) == .armed(.agent(name: "Claude Code", pid: 48962)))

        try WatchedAgentSettings.store(
            rows: [WatchedAgentRow(name: "Claude Code", isWatched: true, holdOff: 20, source: .builtIn)], in: store)
        arming.watch(from: store)

        #expect(arming.update(with: idle, at: Recorded.start + 32) == .disarmed(.noBusyAgent))
    }

    @Test("a list unreadable at init watches nothing and warns, so a busy agent doesn't arm")
    func unreadableAtInitFailsClosed() {
        store.set(Data("not json".utf8), forKey: WatchedAgentSettings.key)

        let arming = agentArming()

        #expect(arming.watchedAgentsUnreadable)
        #expect(arming.update(with: working, at: Recorded.start) == .disarmed(.noBusyAgent))
    }

    @Test("a readable list at init is watched without a separate read")
    func readableAtInitIsWatched() throws {
        try WatchedAgentSettings.store(
            rows: [WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 300, source: .builtIn)], in: store)

        let arming = agentArming()

        #expect(!arming.watchedAgentsUnreadable)
        #expect(arming.update(with: working, at: Recorded.start) == .disarmed(.noBusyAgent))
    }

    @Test("a list that turns unreadable mid-hold-off watches nothing and warns; readable again, it arms and stops warning")
    func unreadableListFailsClosedThenRecovers() {
        let arming = agentArming()
        #expect(!arming.watchedAgentsUnreadable)
        #expect(arming.update(with: working, at: Recorded.start) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(arming.update(with: idle, at: Recorded.start + 30) == .armed(.agent(name: "Claude Code", pid: 48962)))

        store.set(Data("not json".utf8), forKey: WatchedAgentSettings.key)
        arming.watch(from: store)

        #expect(arming.watchedAgentsUnreadable)
        #expect(arming.update(with: idle, at: Recorded.start + 32) == .disarmed(.noBusyAgent))
        #expect(arming.update(with: working, at: Recorded.start + 34) == .disarmed(.noBusyAgent))

        store.removeObject(forKey: WatchedAgentSettings.key)
        arming.watch(from: store)

        #expect(!arming.watchedAgentsUnreadable)
        #expect(arming.update(with: working, at: Recorded.start + 36) == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    @Test("a safety setting saved while armed is read by the next decision")
    func safetySettingAppliesAtNextReading() throws {
        let sensors = StoreBackedSafetySensors(store: store)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 40)
        let arming = agentArming(sensors: sensors)
        #expect(arming.update(with: working, at: Recorded.start) == .armed(.agent(name: "Claude Code", pid: 48962)))

        var settings = SafetySettings.defaults
        settings.batteryFloor = 50
        try SafetySettings.store(settings, in: store)

        #expect(
            arming.update(with: working, at: Recorded.start + 2)
                == .disarmed(.safetyRule(.batteryFloor(percent: 40, floor: 50))))
    }

    @Test("new override durations are what the menu offers next")
    func overrideDurationsApplyAtNextMenu() throws {
        #expect(OverrideDurations.menu(in: store) == .hours([1, 2, 4]))

        try OverrideDurations.store([8, 3, 3], in: store)

        #expect(OverrideDurations.menu(in: store) == .hours([3, 8]))
    }
}

/// Calm readings, with the safety settings read from a settings store, as
/// the live sensors read them.
@MainActor
private final class StoreBackedSafetySensors: SafetySensors {
    let store: any SettingsStore
    var powerReading: PowerReading? = PowerReading(onAC: true, batteryPercent: 80)

    init(store: any SettingsStore) {
        self.store = store
    }

    func lidClosed() -> Bool? { false }
    func power() -> PowerReading? { powerReading }
    func thermal() -> ThermalLevel? { .nominal }
    func externalDisplayIsPresent() -> Bool? { false }
    func settings() -> SafetySettings? { try? SafetySettings.stored(in: store) }
}
