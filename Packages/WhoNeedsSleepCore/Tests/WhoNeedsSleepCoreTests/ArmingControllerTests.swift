import Foundation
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
    let journal: FakeJournal
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() {
        journal = FakeJournal(calls)
    }

    func controller(lidGuard: FakeLidGuard? = nil, keepAwake: FakeKeepAwake? = nil) -> ArmingController {
        ArmingController(
            lidGuard: lidGuard ?? FakeLidGuard(calls), keepAwake: keepAwake ?? FakeKeepAwake(calls),
            journal: journal)
    }

    @Test("the journal is written before the keep-awake request is taken and the flag is set")
    func journalWrittenBeforeArming() {
        let arming = controller()

        arming.apply(claudeCode, at: now)

        #expect(calls.entries == ["write journal", "acquire", "arm"])
        #expect(journal.entry == JournalEntry(armedAt: now, reason: .agent(name: "Claude Code", pid: 48962)))
    }

    @Test("the journal is cleared after the flag is cleared and the request released")
    func journalClearedAfterDisarm() {
        let arming = controller()
        arming.apply(claudeCode, at: now)

        arming.apply(.disarmed(.noBusyAgent), at: now + 60)

        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
        #expect(journal.entry == nil)
    }

    @Test("a journal that can't be written refuses to arm (fail closed)")
    func unwritableJournalDoesNotArm() {
        journal.failsWrite = true
        let arming = controller()

        arming.apply(claudeCode, at: now)

        #expect(calls.entries == ["write journal"])
        #expect(arming.state == .disarmed(.journalUnwritable))
    }

    @Test("a new arming reason while armed rewrites the journal, keeping when it armed")
    func newReasonRewritesJournal() {
        let arming = controller()
        arming.apply(claudeCode, at: now)

        arming.apply(.armed(.agent(name: "Codex", pid: 81000)), at: now + 30)
        arming.apply(.armed(.agent(name: "Codex", pid: 81000)), at: now + 32)

        #expect(calls.entries.filter { $0 == "write journal" }.count == 2)
        #expect(journal.entry == JournalEntry(armedAt: now, reason: .agent(name: "Codex", pid: 81000)))
    }

    @Test("a failed clear keeps the journal, so the next launch still cleans up")
    func failedClearKeepsJournal() {
        let lidGuard = FakeLidGuard(calls)
        let arming = controller(lidGuard: lidGuard)
        arming.apply(claudeCode, at: now)

        lidGuard.failsDisarm = true
        arming.apply(.disarmed(.noBusyAgent), at: now + 60)

        #expect(journal.entry != nil)
    }

    @Test("arming takes the keep-awake request before setting the flag")
    func armOrder() {
        let arming = controller()

        arming.apply(claudeCode, at: now)

        #expect(calls.entries == ["write journal", "acquire", "arm"])
        #expect(arming.state == claudeCode)
    }

    @Test("disarming clears the flag before releasing the keep-awake request")
    func disarmOrder() {
        let arming = controller()
        arming.apply(claudeCode, at: now)

        arming.apply(.disarmed(.noBusyAgent), at: now)

        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
        #expect(arming.state == .disarmed(.noBusyAgent))
    }

    @Test("if the keep-awake request can't be created, the flag is never set")
    func keepAwakeFailureDoesNotArm() {
        let arming = controller(keepAwake: FakeKeepAwake(calls, refuses: true))

        arming.apply(claudeCode, at: now)

        #expect(calls.entries == ["write journal", "acquire", "clear journal"])
        #expect(arming.state == .disarmed(.keepAwakeRequestFailed))
    }

    @Test("if setting the flag fails, it clears the flag and releases the request")
    func lidGuardArmFailureDisarms() {
        let arming = controller(lidGuard: FakeLidGuard(calls, failsArm: true))

        arming.apply(claudeCode, at: now)

        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
        #expect(arming.state == .disarmed(.lidGuardFailed))
    }

    @Test("staying armed for a new reason records it, keeps one request and leaves re-applying to the schedule")
    func stayingArmedForNewReason() {
        let arming = controller()
        arming.apply(claudeCode, at: now)

        let codex = Decision.armed(.agent(name: "Codex", pid: 81000))
        arming.apply(codex, at: now)

        #expect(calls.entries == ["write journal", "acquire", "arm", "write journal"])
        #expect(arming.state == codex)
    }

    @Test("a journal that can't be rewritten for a new reason disarms")
    func unwritableJournalWhileArmedDisarms() {
        let arming = controller()
        arming.apply(claudeCode, at: now)

        journal.failsWrite = true
        arming.apply(.armed(.agent(name: "Codex", pid: 81000)), at: now + 30)

        #expect(arming.state == .disarmed(.journalUnwritable))
        #expect(calls.entries.suffix(3) == ["disarm", "release", "clear journal"])
    }

    @Test("staying disarmed doesn't touch the flag")
    func stayingDisarmedIsQuiet() {
        let arming = controller()

        arming.apply(.disarmed(.noBusyAgent), at: now)
        arming.apply(.disarmed(.agentsUnreadable), at: now)

        #expect(calls.entries == [])
        #expect(arming.state == .disarmed(.agentsUnreadable))
    }

    @Test("a failed clear keeps the keep-awake request until a retried clear succeeds")
    func failedDisarmRetries() {
        let lidGuard = FakeLidGuard(calls)
        let arming = controller(lidGuard: lidGuard)
        arming.apply(claudeCode, at: now)

        lidGuard.failsDisarm = true
        arming.apply(.disarmed(.noBusyAgent), at: now)
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm"])
        #expect(arming.disarmFailed)

        arming.apply(.disarmed(.noBusyAgent), at: now)
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "disarm"])
        #expect(arming.disarmFailed)

        lidGuard.failsDisarm = false
        arming.apply(.disarmed(.noBusyAgent), at: now)
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "disarm", "disarm", "release", "clear journal"])
        #expect(!arming.disarmFailed)
        #expect(arming.state == .disarmed(.noBusyAgent))
    }

    @Test("a refused keep-awake request retries clearing a flag left by a failed clear")
    func keepAwakeFailureRetriesFailedClear() {
        let lidGuard = FakeLidGuard(calls)
        let arming = controller(lidGuard: lidGuard, keepAwake: FakeKeepAwake(calls, refuses: true))
        lidGuard.failsDisarm = true
        arming.launch(.disarmed(.noBusyAgent), at: now)
        #expect(arming.disarmFailed)

        arming.apply(claudeCode, at: now)
        #expect(calls.entries == ["disarm", "write journal", "acquire", "disarm"])
        #expect(arming.disarmFailed)

        lidGuard.failsDisarm = false
        arming.apply(claudeCode, at: now)
        #expect(calls.entries == ["disarm", "write journal", "acquire", "disarm", "write journal", "acquire", "disarm", "clear journal"])
        #expect(!arming.disarmFailed)
        #expect(arming.state == .disarmed(.keepAwakeRequestFailed))
    }

    @Test("launch clears any leftover flag and journal without taking a keep-awake request")
    func launchClearsLeftoverFlag() {
        let arming = controller()

        arming.launch(.disarmed(.noBusyAgent), at: now)

        #expect(calls.entries == ["disarm", "clear journal"])
        #expect(arming.state == .disarmed(.noBusyAgent))
    }

    @Test("a launch that arms over a journal from an earlier boot journals and shows the launch as when it armed")
    func launchOverEarlierBootArmsFromNow() {
        let agent = ArmingReason.agent(name: "Claude Code", pid: 48962)
        journal.preload(JournalEntry(armedAt: now - 7200, reason: agent))
        let arming = controller()

        arming.launch(claudeCode, bootedAt: now - 3600, journal: arming.readJournalAtLaunch(), at: now)

        #expect(arming.state == claudeCode)
        #expect(arming.armedSince == now)
        #expect(journal.entry == JournalEntry(armedAt: now, reason: agent))
    }

    @Test("a launch that arms over a journal from this boot keeps when it armed")
    func launchOverThisBootKeepsArmedAt() {
        let agent = ArmingReason.agent(name: "Claude Code", pid: 48962)
        journal.preload(JournalEntry(armedAt: now - 600, reason: agent))
        let arming = controller()

        arming.launch(claudeCode, bootedAt: now - 3600, journal: arming.readJournalAtLaunch(), at: now)

        #expect(arming.armedSince == now - 600)
        #expect(journal.entry == JournalEntry(armedAt: now - 600, reason: agent))
    }

    @Test("quitting disarms")
    func quitDisarms() {
        let arming = controller()
        arming.apply(claudeCode, at: now)

        arming.disarmForQuit()

        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
        #expect(arming.state == .disarmed(.quit))
    }

    @Test("quitting clears the flag even if this run never armed")
    func quitDisarmsWhenNeverArmed() {
        let arming = controller()

        arming.disarmForQuit()

        #expect(calls.entries == ["disarm", "clear journal"])
    }
}

/// Records the calls made on the fakes, in order.
final class CallLog: Sendable {
    private let log = Mutex<[String]>([])

    var entries: [String] { log.withLock { $0 } }

    func record(_ call: String) {
        log.withLock { $0.append(call) }
    }
    func clear() {
        log.withLock { $0.removeAll() }
    }
}

final class FakeLidGuard: LidGuard {
    private struct Failures {
        var arm: Bool
        var disarm = false
        var health = GuardHealth.ok
        var dropsConnection = false
        var dropsConnectionOnArm = false
    }

    private let calls: CallLog
    private let failures: Mutex<Failures>

    init(_ calls: CallLog, failsArm: Bool = false) {
        self.calls = calls
        failures = Mutex(Failures(arm: failsArm))
    }

    var health: GuardHealth {
        get { failures.withLock { $0.health } }
        set { failures.withLock { $0.health = newValue } }
    }

    var failsArm: Bool {
        get { failures.withLock { $0.arm } }
        set { failures.withLock { $0.arm = newValue } }
    }

    var failsDisarm: Bool {
        get { failures.withLock { $0.disarm } }
        set { failures.withLock { $0.disarm = newValue } }
    }

    /// While set, every call finds the connection gone, as
    /// `MACH_SEND_INVALID_DEST` would: it fails, and health turns to a lost
    /// connection.
    var dropsConnection: Bool {
        get { failures.withLock { $0.dropsConnection } }
        set { failures.withLock { $0.dropsConnection = newValue } }
    }

    /// While set, `arm()` alone finds the connection gone, as above.
    var dropsConnectionOnArm: Bool {
        get { failures.withLock { $0.dropsConnectionOnArm } }
        set { failures.withLock { $0.dropsConnectionOnArm = newValue } }
    }

    func arm() throws(LidGuardError) {
        calls.record("arm")
        try dropConnectionIfScripted(onArm: true)
        if failsArm { throw .requestFailed(kernReturn: -1) }
    }

    func disarm() throws(LidGuardError) {
        calls.record("disarm")
        try dropConnectionIfScripted()
        if failsDisarm { throw .requestFailed(kernReturn: -1) }
    }

    private func dropConnectionIfScripted(onArm: Bool = false) throws(LidGuardError) {
        let dropped = failures.withLock { failures in
            guard failures.dropsConnection || (onArm && failures.dropsConnectionOnArm) else { return false }
            failures.health = .cannotConfirm(.connectionLost)
            return true
        }
        if dropped { throw .requestFailed(kernReturn: MACH_SEND_INVALID_DEST) }
    }
}

final class FakeJournal: ArmingJournal {
    private struct Stored {
        var entry: JournalEntry?
        var failsWrite = false
        var failsClear = false
        var unreadable = false
    }

    private let calls: CallLog
    private let stored: Mutex<Stored>

    init(_ calls: CallLog) {
        self.calls = calls
        stored = Mutex(Stored())
    }

    var entry: JournalEntry? { stored.withLock { $0.entry } }

    /// Leaves an entry behind, as a run that crashed while armed would.
    func preload(_ entry: JournalEntry) {
        stored.withLock { $0.entry = entry }
    }

    var unreadable: Bool {
        get { stored.withLock { $0.unreadable } }
        set { stored.withLock { $0.unreadable = newValue } }
    }

    var failsWrite: Bool {
        get { stored.withLock { $0.failsWrite } }
        set { stored.withLock { $0.failsWrite = newValue } }
    }

    func read() throws(JournalError) -> JournalEntry? {
        if unreadable { throw .unreadable }
        return entry
    }

    func write(_ entry: JournalEntry) throws(JournalError) {
        calls.record("write journal")
        let written = stored.withLock { stored in
            guard !stored.failsWrite else { return false }
            stored.entry = entry
            return true
        }
        if !written { throw .unwritable }
    }

    var failsClear: Bool {
        get { stored.withLock { $0.failsClear } }
        set { stored.withLock { $0.failsClear = newValue } }
    }

    func clear() throws(JournalError) {
        calls.record("clear journal")
        let cleared = stored.withLock { stored in
            guard !stored.failsClear else { return false }
            stored.entry = nil
            return true
        }
        if !cleared { throw .unwritable }
    }
}

/// When the Mac booted, as the test says; nil when it can't be read.
struct FakeBootTime: BootTime {
    var booted: Date?

    func bootedAt() -> Date? { booted }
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
