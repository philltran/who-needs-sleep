import Foundation
import WhoNeedsSleepCore

extension PolicySnapshot {
    /// A snapshot whose safety readings pass every rule: the lid open, on AC
    /// at 80%, a nominal thermal state and the default settings. For tests
    /// about the other inputs; the public init has no such defaults.
    init(
        agents: AgentActivity, guardHealth: GuardHealth = .ok, watchdog: WatchdogHealth,
        override: ManualOverride? = nil, userDisarm: UserDisarm? = nil, now: Date
    ) {
        self.init(
            agents: agents, guardHealth: guardHealth, watchdog: watchdog, override: override, userDisarm: userDisarm,
            lidClosed: false, power: PowerReading(onAC: true, batteryPercent: 80), thermal: .nominal,
            settings: .defaults, now: now)
    }
}

/// Safety readings as the test sets them, calm by default: the lid open, on
/// AC at 80%, nominal, no external display and the default settings.
@MainActor
final class FakeSafetySensors: SafetySensors {
    var lid: Bool? = false
    var powerReading: PowerReading? = PowerReading(onAC: true, batteryPercent: 80)
    var thermalLevel: ThermalLevel? = .nominal
    var externalDisplay: Bool? = false
    var safetySettings: SafetySettings? = .defaults
    /// How many times the lid was read: once per safety reading.
    private(set) var lidReads = 0

    func lidClosed() -> Bool? {
        lidReads += 1
        return lid
    }
    func power() -> PowerReading? { powerReading }
    func thermal() -> ThermalLevel? { thermalLevel }
    func externalDisplayIsPresent() -> Bool? { externalDisplay }
    func settings() -> SafetySettings? { safetySettings }
}

extension AgentArming {
    /// A launch pass right after its only reading.
    @discardableResult
    func launch(with snapshot: SystemSnapshot?, watchdog: WatchdogHealth, at now: Date) -> Decision {
        readAgents(from: snapshot, at: now)
        return launch(watchdog: watchdog, at: now)
    }

    /// Arming with calm safety readings, for tests about the other inputs.
    convenience init(
        watching store: any SettingsStore, controller: ArmingController, watchdog: WatchdogHealth, bootTime: any BootTime
    ) {
        self.init(
            watching: store, controller: controller, watchdog: watchdog, bootTime: bootTime,
            sensors: FakeSafetySensors(), latchJournal: FakeSafetyLatchJournal(), sessionLog: FakeSessionLog(),
            openSessionJournal: FakeOpenSessionJournal())
    }
}
