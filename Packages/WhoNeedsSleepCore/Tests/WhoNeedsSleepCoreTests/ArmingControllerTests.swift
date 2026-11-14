import Synchronization
import Testing
import WhoNeedsSleepCore

/// Driving the LidGuard from Policy decisions while holding the app's own
/// keep-awake request (ADR-0007). Fakes stand in for the kernel flag and the
/// IOKit request; nothing here touches either.
@MainActor
@Suite("Arming controller")
struct ArmingControllerTests {
    let calls = CallLog()
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))

    func controller(lidGuard: FakeLidGuard? = nil, keepAwake: FakeKeepAwake? = nil) -> ArmingController {
        ArmingController(
            lidGuard: lidGuard ?? FakeLidGuard(calls), keepAwake: keepAwake ?? FakeKeepAwake(calls))
    }

    @Test("arming takes the keep-awake request before setting the flag")
    func armOrder() {
        let arming = controller()

        arming.apply(claudeCode)

        #expect(calls.entries == ["acquire", "arm"])
        #expect(arming.state == claudeCode)
    }

    @Test("disarming clears the flag before releasing the keep-awake request")
    func disarmOrder() {
        let arming = controller()
        arming.apply(claudeCode)

        arming.apply(.disarmed(.noBusyAgent))

        #expect(calls.entries == ["acquire", "arm", "disarm", "release"])
        #expect(arming.state == .disarmed(.noBusyAgent))
    }

    @Test("if the keep-awake request can't be created, the flag is never set")
    func keepAwakeFailureDoesNotArm() {
        let arming = controller(keepAwake: FakeKeepAwake(calls, refuses: true))

        arming.apply(claudeCode)

        #expect(calls.entries == ["acquire"])
        #expect(arming.state == .disarmed(.keepAwakeRequestFailed))
    }

    @Test("if setting the flag fails, it clears the flag and releases the request")
    func lidGuardArmFailureDisarms() {
        let arming = controller(lidGuard: FakeLidGuard(calls, failsArm: true))

        arming.apply(claudeCode)

        #expect(calls.entries == ["acquire", "arm", "disarm", "release"])
        #expect(arming.state == .disarmed(.lidGuardFailed))
    }

    @Test("staying armed re-applies the flag and keeps one request")
    func stayingArmedReapplies() {
        let arming = controller()
        arming.apply(claudeCode)

        let codex = Decision.armed(.agent(name: "Codex", pid: 81000))
        arming.apply(codex)

        #expect(calls.entries == ["acquire", "arm", "arm"])
        #expect(arming.state == codex)
    }

    @Test("a failed re-apply disarms")
    func failedReapplyDisarms() {
        let lidGuard = FakeLidGuard(calls)
        let arming = controller(lidGuard: lidGuard)
        arming.apply(claudeCode)

        lidGuard.failsArm = true
        arming.apply(claudeCode)

        #expect(calls.entries == ["acquire", "arm", "arm", "disarm", "release"])
        #expect(arming.state == .disarmed(.lidGuardFailed))
    }

    @Test("staying disarmed doesn't touch the flag")
    func stayingDisarmedIsQuiet() {
        let arming = controller()

        arming.apply(.disarmed(.noBusyAgent))
        arming.apply(.disarmed(.agentsUnreadable))

        #expect(calls.entries == [])
        #expect(arming.state == .disarmed(.agentsUnreadable))
    }

    @Test("a failed clear keeps the keep-awake request until a retried clear succeeds")
    func failedDisarmRetries() {
        let lidGuard = FakeLidGuard(calls)
        let arming = controller(lidGuard: lidGuard)
        arming.apply(claudeCode)

        lidGuard.failsDisarm = true
        arming.apply(.disarmed(.noBusyAgent))
        #expect(calls.entries == ["acquire", "arm", "disarm"])
        #expect(arming.disarmFailed)

        arming.apply(.disarmed(.noBusyAgent))
        #expect(calls.entries == ["acquire", "arm", "disarm", "disarm"])
        #expect(arming.disarmFailed)

        lidGuard.failsDisarm = false
        arming.apply(.disarmed(.noBusyAgent))
        #expect(calls.entries == ["acquire", "arm", "disarm", "disarm", "disarm", "release"])
        #expect(!arming.disarmFailed)
        #expect(arming.state == .disarmed(.noBusyAgent))
    }

    @Test("a refused keep-awake request retries clearing a flag left by a failed clear")
    func keepAwakeFailureRetriesFailedClear() {
        let lidGuard = FakeLidGuard(calls)
        let arming = controller(lidGuard: lidGuard, keepAwake: FakeKeepAwake(calls, refuses: true))
        lidGuard.failsDisarm = true
        arming.disarmAtLaunch()
        #expect(arming.disarmFailed)

        arming.apply(claudeCode)
        #expect(calls.entries == ["disarm", "acquire", "disarm"])
        #expect(arming.disarmFailed)

        lidGuard.failsDisarm = false
        arming.apply(claudeCode)
        #expect(calls.entries == ["disarm", "acquire", "disarm", "acquire", "disarm"])
        #expect(!arming.disarmFailed)
        #expect(arming.state == .disarmed(.keepAwakeRequestFailed))
    }

    @Test("launch clears any leftover flag without taking a keep-awake request")
    func launchClearsLeftoverFlag() {
        let arming = controller()

        arming.disarmAtLaunch()

        #expect(calls.entries == ["disarm"])
        #expect(arming.state == .disarmed(.noBusyAgent))
    }

    @Test("quitting disarms")
    func quitDisarms() {
        let arming = controller()
        arming.apply(claudeCode)

        arming.disarmForQuit()

        #expect(calls.entries == ["acquire", "arm", "disarm", "release"])
        #expect(arming.state == .disarmed(.quit))
    }

    @Test("quitting clears the flag even if this run never armed")
    func quitDisarmsWhenNeverArmed() {
        let arming = controller()

        arming.disarmForQuit()

        #expect(calls.entries == ["disarm"])
    }
}

/// Records the calls made on the fakes, in order.
final class CallLog: Sendable {
    private let log = Mutex<[String]>([])

    var entries: [String] { log.withLock { $0 } }

    func record(_ call: String) {
        log.withLock { $0.append(call) }
    }
}

final class FakeLidGuard: LidGuard {
    private struct Failures {
        var arm: Bool
        var disarm = false
    }

    private let calls: CallLog
    private let failures: Mutex<Failures>

    init(_ calls: CallLog, failsArm: Bool = false) {
        self.calls = calls
        failures = Mutex(Failures(arm: failsArm))
    }

    var failsArm: Bool {
        get { failures.withLock { $0.arm } }
        set { failures.withLock { $0.arm = newValue } }
    }

    var failsDisarm: Bool {
        get { failures.withLock { $0.disarm } }
        set { failures.withLock { $0.disarm = newValue } }
    }

    func arm() throws(LidGuardError) {
        calls.record("arm")
        if failsArm { throw .requestFailed(kernReturn: -1) }
    }

    func disarm() throws(LidGuardError) {
        calls.record("disarm")
        if failsDisarm { throw .requestFailed(kernReturn: -1) }
    }

    func observedState() -> LidGuardState { .cannotConfirm }
}

final class FakeKeepAwake: KeepAwakeRequest {
    private let calls: CallLog
    private let refuses: Bool

    init(_ calls: CallLog, refuses: Bool = false) {
        self.calls = calls
        self.refuses = refuses
    }

    func acquire() -> Bool {
        calls.record("acquire")
        return !refuses
    }

    func release() {
        calls.record("release")
    }
}
