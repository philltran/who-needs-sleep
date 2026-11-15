import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// Turning the watchdog on, and on again, from the user's buttons: the
/// registration calls in order, and the identity recorded for each, so a
/// later rebuild shows as a changed watchdog.
@MainActor
@Suite("Watchdog registrar")
struct WatchdogRegistrarTests {
    let calls = CallLog()
    let temporary = WatchedAgentSettingsTests.TemporaryDefaults()

    let turnedOn = WatchdogIdentity.cdhash("5f1c0e2a")
    let rebuilt = WatchdogIdentity.cdhash("9b3d47e0")

    @Test("turning the watchdog on registers it, then records the identity macOS pinned")
    func turnOnRecords() {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        let registrar = WatchdogRegistrar(service: service, defaults: temporary.defaults)

        registrar.turnOn()

        #expect(calls.entries == ["register", "read identity"])
        #expect(registrar.recordedIdentity == turnedOn)
    }

    @Test("turning it on again unregisters, registers, and records the rebuilt watchdog's identity")
    func turnOnAgainRecordsRebuilt() async {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        let registrar = WatchdogRegistrar(service: service, defaults: temporary.defaults)
        registrar.turnOn()
        service.bundled = rebuilt

        await registrar.turnOnAgain()

        #expect(calls.entries == ["register", "read identity", "unregister", "register", "read identity"])
        #expect(registrar.recordedIdentity == rebuilt)
    }

    @Test("a failed unregister stops there: nothing registered, the record kept")
    func failedUnregisterStops() async {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        let registrar = WatchdogRegistrar(service: service, defaults: temporary.defaults)
        registrar.turnOn()
        service.bundled = rebuilt
        service.failsUnregister = true

        await registrar.turnOnAgain()

        #expect(calls.entries == ["register", "read identity", "unregister"])
        #expect(registrar.recordedIdentity == turnedOn)
    }

    @Test("a failed register records nothing new", arguments: [false, true])
    func failedRegisterRecordsNothing(again: Bool) async {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        let registrar = WatchdogRegistrar(service: service, defaults: temporary.defaults)
        registrar.turnOn()
        service.bundled = rebuilt
        service.failsRegister = true

        if again { await registrar.turnOnAgain() } else { registrar.turnOn() }

        #expect(calls.entries.last == "register")
        #expect(registrar.recordedIdentity == turnedOn)
    }

    /// A stale record would later read as changed against a readable
    /// identity; none leaves health to the reply checks.
    @Test("an identity that can't be read after registering clears the record")
    func unreadableIdentityClearsRecord() async {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        let registrar = WatchdogRegistrar(service: service, defaults: temporary.defaults)
        registrar.turnOn()
        service.bundled = nil

        await registrar.turnOnAgain()

        #expect(registrar.recordedIdentity == nil)
    }

    @Test("the record survives the app: a new registrar on the same defaults reads it")
    func recordPersists() {
        let team = WatchdogIdentity.team(id: "TEAM000001", signingIdentifier: "dev.who-needs-sleep.watchdog")
        WatchdogRegistrar(service: FakeLaunchService(calls, bundled: team), defaults: temporary.defaults).turnOn()

        let relaunched = WatchdogRegistrar(service: FakeLaunchService(calls, bundled: nil), defaults: temporary.defaults)

        #expect(relaunched.recordedIdentity == team)
    }

    @Test("a stored record that can't be decoded reads as none, so health comes from the replies")
    func undecodableRecord() {
        temporary.defaults.set("not an identity", forKey: WatchdogRegistrar.recordedIdentityKey)

        let registrar = WatchdogRegistrar(service: FakeLaunchService(calls, bundled: nil), defaults: temporary.defaults)

        #expect(registrar.recordedIdentity == nil)
    }
}

final class FakeLaunchService: WatchdogLaunchService {
    private struct State {
        var bundled: WatchdogIdentity?
        var failsRegister = false
        var failsUnregister = false
    }

    struct Refused: Error {}

    private let calls: CallLog
    private let state: Mutex<State>

    init(_ calls: CallLog, bundled: WatchdogIdentity?) {
        self.calls = calls
        state = Mutex(State(bundled: bundled))
    }

    var bundled: WatchdogIdentity? {
        get { state.withLock { $0.bundled } }
        set { state.withLock { $0.bundled = newValue } }
    }

    var failsRegister: Bool {
        get { state.withLock { $0.failsRegister } }
        set { state.withLock { $0.failsRegister = newValue } }
    }

    var failsUnregister: Bool {
        get { state.withLock { $0.failsUnregister } }
        set { state.withLock { $0.failsUnregister = newValue } }
    }

    func register() throws {
        calls.record("register")
        if failsRegister { throw Refused() }
    }

    func unregister() async throws {
        calls.record("unregister")
        if failsUnregister { throw Refused() }
    }

    func bundledIdentity() -> WatchdogIdentity? {
        calls.record("read identity")
        return bundled
    }
}
