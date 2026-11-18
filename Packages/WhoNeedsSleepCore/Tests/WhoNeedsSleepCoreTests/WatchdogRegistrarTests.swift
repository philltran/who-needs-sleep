import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// Turning the watchdog on, and on again, from the user's buttons: the
/// registration calls in order, the identity recorded for each, and one retry
/// within the same click when the newly registered watchdog doesn't reply.
@MainActor
@Suite("Watchdog registrar")
struct WatchdogRegistrarTests {
    let calls = CallLog()
    let store = InMemorySettingsStore()
    let sleeps = Sleeps()

    let turnedOn = WatchdogIdentity.cdhash("5f1c0e2a")
    let rebuilt = WatchdogIdentity.cdhash("9b3d47e0")

    nonisolated static let notRegistered = Decision.disarmed(.watchdogUnhealthy(.notRegistered))
    nonisolated static let changed = Decision.disarmed(.watchdogUnhealthy(.changedSinceTurnedOn))
    nonisolated static let notResponding = Decision.disarmed(.watchdogUnhealthy(.notResponding))

    /// The steps from deciding to retry through the retry's record.
    static let retry = [
        "discard", "read registration", "unregister", "register", "registered", "read identity",
    ]
    /// A full wait with no reply: the heartbeat interval ten times, then the
    /// final grace.
    static let fullWait =
        Array(repeating: WatchdogRegistrar.waitHeartbeatInterval, count: 10) + [WatchdogRegistrar.finalReplyGrace]

    func registrar(_ service: FakeLaunchService) -> WatchdogRegistrar {
        WatchdogRegistrar(service: service, defaults: store, sleep: sleeps.sleep)
    }

    /// Every call but the heartbeats, which `FakeTurnOnLink.heartbeats`
    /// counts.
    var steps: [String] { calls.entries.filter { $0 != "heartbeat" } }

    // MARK: A reply in time

    @Test("turning the watchdog on registers, records, and stops at the new watchdog's first reply")
    func turnOnReplies() async {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        let link = FakeTurnOnLink(calls, replies: [true])

        await registrar(service).turnOn(offeredBy: Self.notRegistered, link: link)

        #expect(steps == ["started", "register", "registered", "read identity", "ended"])
        #expect(link.heartbeats == 1)
        #expect(sleeps.durations == [WatchdogRegistrar.waitHeartbeatInterval])
        #expect(registrar(service).recordedIdentity == turnedOn)
    }

    @Test("turning it on again unregisters, registers, records, and stops at the first reply", arguments: [
        changed, notResponding,
    ])
    func turnOnAgainReplies(offered: Decision) async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        let link = FakeTurnOnLink(calls, replies: [true])

        await registrar(service).turnOnAgain(offeredBy: offered, link: link)

        #expect(steps == ["started", "unregister", "register", "registered", "read identity", "ended"])
        #expect(registrar(service).recordedIdentity == rebuilt)
    }

    @Test("a reply that arrives partway through the wait stops it there")
    func replyPartway() async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        let link = FakeTurnOnLink(calls, replies: [true], afterHeartbeats: 4)

        await registrar(service).turnOnAgain(offeredBy: Self.changed, link: link)

        #expect(steps == ["started", "unregister", "register", "registered", "read identity", "ended"])
        #expect(link.heartbeats == 4)
        #expect(sleeps.durations.count == 4)
    }

    @Test("a reply still in flight at the end of the wait gets a short final grace, with no retry")
    func lateReplyInGrace() async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        let link = FakeTurnOnLink(calls, replies: [false])
        sleeps.onSleep = { number in if number == 11 { link.hear() } }

        await registrar(service).turnOnAgain(offeredBy: Self.changed, link: link)

        #expect(steps == ["started", "unregister", "register", "registered", "read identity", "ended"])
        #expect(sleeps.durations == Self.fullWait)
        #expect(link.heartbeats == 10)
    }

    // MARK: No reply: one retry

    /// launchd refuses a watchdog pinned to a stale launch constraint, and
    /// the stored item is refreshed only after that failed spawn, so the
    /// second registration works (inferred from the 2026-11-15 hardware run).
    @Test("no reply within the wait turns it on once more, then leaves health to the rounds", arguments: [
        [false, true], [false, false],
    ])
    func retriesOnce(replies: [Bool]) async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        let link = FakeTurnOnLink(calls, replies: replies)

        await registrar(service).turnOnAgain(offeredBy: Self.changed, link: link)

        #expect(
            steps == ["started", "unregister", "register", "registered", "read identity"] + Self.retry + ["ended"])
        #expect(sleeps.durations == Self.fullWait)
        #expect(link.heartbeats == 10)
    }

    @Test("turning on for the first time retries the same way: unregister, then register")
    func turnOnRetries() async {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        let link = FakeTurnOnLink(calls, replies: [false, true])

        await registrar(service).turnOn(offeredBy: Self.notRegistered, link: link)

        #expect(steps == ["started", "register", "registered", "read identity"] + Self.retry + ["ended"])
    }

    @Test("a watchdog that isn't enabled after the wait isn't turned on again: the menu shows its own fix", arguments: [
        WatchdogRegistration.requiresApproval, .notFound, .notRegistered,
    ])
    func noRetryUnlessEnabled(registration: WatchdogRegistration) async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        service.registrationAfterWait = registration
        let link = FakeTurnOnLink(calls, replies: [false])

        await registrar(service).turnOnAgain(offeredBy: Self.changed, link: link)

        #expect(
            steps == [
                "started", "unregister", "register", "registered", "read identity", "discard", "read registration",
                "ended",
            ])
    }

    /// The real monitor behind the link: a reply to a first-attempt
    /// heartbeat that lands while the retry unregisters mustn't make the
    /// watchdog healthy, or the app could arm on a watchdog about to go.
    @Test("a late reply from the first registration, during the retry's unregister, doesn't make it healthy")
    func lateReplyDuringRetry() async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        let link = MonitorLink()
        var healthDuringUnregister: WatchdogHealth?
        service.onUnregister = { [rebuilt] number in
            guard number == 2 else { return }
            link.deliverLateReplies()
            healthDuringUnregister = link.health(recorded: rebuilt, bundled: rebuilt)
        }

        await registrar(service).turnOnAgain(offeredBy: Self.changed, link: link)

        #expect(link.lateRepliesDelivered > 0)
        #expect(healthDuringUnregister == .unhealthy(.notResponding))
    }

    // MARK: Failures stop the flow

    @Test("a failed unregister or register in either attempt stops there, waiting no further", arguments: [
        (false, "register#1", 0, ["started", "register", "ended"]),
        (false, "unregister#1", 11, [
            "started", "register", "registered", "read identity", "discard", "read registration", "unregister",
            "ended",
        ]),
        (true, "unregister#1", 0, ["started", "unregister", "ended"]),
        (true, "register#1", 0, ["started", "unregister", "register", "ended"]),
        (true, "unregister#2", 11, [
            "started", "unregister", "register", "registered", "read identity", "discard", "read registration",
            "unregister", "ended",
        ]),
        (true, "register#2", 11, [
            "started", "unregister", "register", "registered", "read identity", "discard", "read registration",
            "unregister", "register", "ended",
        ]),
    ])
    func failureStops(again: Bool, failing: String, waits: Int, expected: [String]) async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        service.failing = [failing]
        let link = FakeTurnOnLink(calls, replies: [false, false])
        let registrar = registrar(service)

        if again {
            await registrar.turnOnAgain(offeredBy: Self.changed, link: link)
        } else {
            await registrar.turnOn(offeredBy: Self.notRegistered, link: link)
        }

        #expect(steps == expected)
        #expect(sleeps.durations.count == waits)
        #expect(!registrar.isTurningOn)
    }

    @Test("a failed register records nothing new", arguments: [false, true])
    func failedRegisterRecordsNothing(again: Bool) async {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        await registrar(service).turnOn(offeredBy: Self.notRegistered, link: FakeTurnOnLink(calls, replies: [true]))
        service.bundled = rebuilt
        service.failing = ["register#2"]
        let link = FakeTurnOnLink(calls, replies: [true])

        if again {
            await registrar(service).turnOnAgain(offeredBy: Self.changed, link: link)
        } else {
            await registrar(service).turnOn(offeredBy: Self.notRegistered, link: link)
        }

        #expect(steps.suffix(2) == ["register", "ended"])
        #expect(registrar(service).recordedIdentity == turnedOn)
    }

    // MARK: Recording

    @Test("each successful register records the bundled identity it pinned")
    func recordsAfterEachRegister() async {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        let link = FakeTurnOnLink(calls, replies: [false, true])
        let registrar = registrar(service)
        var recordedBeforeRetry: WatchdogIdentity?
        link.onRegistered = { [rebuilt] count in
            guard count == 2 else { return }
            recordedBeforeRetry = registrar.recordedIdentity
            service.bundled = rebuilt
        }

        await registrar.turnOn(offeredBy: Self.notRegistered, link: link)

        #expect(recordedBeforeRetry == turnedOn)
        #expect(registrar.recordedIdentity == rebuilt)
    }

    /// A stale record would later read as changed against a readable
    /// identity; none leaves health to the reply checks.
    @Test("an identity that can't be read after registering clears the record")
    func unreadableIdentityClearsRecord() async {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        await registrar(service).turnOn(offeredBy: Self.notRegistered, link: FakeTurnOnLink(calls, replies: [true]))
        service.bundled = nil

        await registrar(service).turnOnAgain(offeredBy: Self.changed, link: FakeTurnOnLink(calls, replies: [true]))

        #expect(registrar(service).recordedIdentity == nil)
    }

    @Test("the record survives the app: a new registrar on the same defaults reads it")
    func recordPersists() async {
        let team = WatchdogIdentity.team(id: "TEAM000001", signingIdentifier: "dev.who-needs-sleep.watchdog")
        await registrar(FakeLaunchService(calls, bundled: team))
            .turnOn(offeredBy: Self.notRegistered, link: FakeTurnOnLink(calls, replies: [true]))

        let relaunched = registrar(FakeLaunchService(calls, bundled: nil))

        #expect(relaunched.recordedIdentity == team)
    }

    @Test("a stored record that isn't data reads as none, so health comes from the replies")
    func nonDataRecord() {
        store.set("not an identity", forKey: WatchdogRegistrar.recordedIdentityKey)

        #expect(registrar(FakeLaunchService(calls, bundled: nil)).recordedIdentity == nil)
    }

    @Test("a stored record that can't be decoded as an identity reads as none", arguments: [
        Data("not json".utf8),
        Data(#"{"version":2}"#.utf8),
    ])
    func undecodableRecord(data: Data) {
        store.set(data, forKey: WatchdogRegistrar.recordedIdentityKey)

        #expect(registrar(FakeLaunchService(calls, bundled: nil)).recordedIdentity == nil)
    }

    // MARK: Only the click the state still offers

    @Test("a click the state no longer offers does nothing, so a stale menu can't unregister an armed app's watchdog", arguments: [
        (false, Decision.armed(.agent(name: "Claude Code", pid: 48962))),
        (false, changed),
        (true, .armed(.agent(name: "Claude Code", pid: 48962))),
        (true, notRegistered),
        (true, .disarmed(.watchdogUnhealthy(.needsApproval))),
        (true, .disarmed(.noBusyAgent)),
    ])
    func staleClick(again: Bool, state: Decision) async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        let link = FakeTurnOnLink(calls, replies: [true])

        if again {
            await registrar(service).turnOnAgain(offeredBy: state, link: link)
        } else {
            await registrar(service).turnOn(offeredBy: state, link: link)
        }

        #expect(calls.entries.isEmpty)
    }

    @Test("a second click while a flow is in flight does nothing")
    func clickWhileInFlight() async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        let link = FakeTurnOnLink(calls, replies: [true])
        let registrar = registrar(service)
        var inFlightDuringWait = false
        sleeps.onSleep = { number in
            guard number == 1 else { return }
            inFlightDuringWait = registrar.isTurningOn
            await registrar.turnOnAgain(offeredBy: Self.changed, link: link)
            await registrar.turnOn(offeredBy: Self.notRegistered, link: link)
        }

        await registrar.turnOnAgain(offeredBy: Self.changed, link: link)

        #expect(inFlightDuringWait)
        #expect(steps == ["started", "unregister", "register", "registered", "read identity", "ended"])
        #expect(!registrar.isTurningOn)
    }
}

/// The injected sleep: records each duration, and can run a step during
/// sleep `n` (counting from 1) while the flow waits.
@MainActor
final class Sleeps {
    private(set) var durations: [Duration] = []
    var onSleep: (@MainActor (Int) async -> Void)?

    var sleep: @MainActor @Sendable (Duration) async -> Void {
        { [self] duration in
            durations.append(duration)
            await onSleep?(durations.count)
        }
    }
}

/// The app's side of a flow. The watchdog from registration `n` replies to
/// heartbeats when `replies[n - 1]` is true, after `afterHeartbeats` of them.
@MainActor
final class FakeTurnOnLink: WatchdogTurnOnLink {
    private let calls: CallLog
    private let replies: [Bool]
    private let afterHeartbeats: Int
    private var registrations = 0
    private var heartbeatsSinceRegistered = 0
    private(set) var heartbeats = 0
    private(set) var heardSinceRegistered = false
    var onRegistered: ((Int) -> Void)?

    init(_ calls: CallLog, replies: [Bool], afterHeartbeats: Int = 1) {
        self.calls = calls
        self.replies = replies
        self.afterHeartbeats = afterHeartbeats
    }

    /// A reply arrives now, as one in flight would.
    func hear() {
        heardSinceRegistered = true
    }

    func turnOnStarted() {
        calls.record("started")
        heardSinceRegistered = false
    }

    func discardReplies() {
        calls.record("discard")
        heardSinceRegistered = false
    }

    func registered() {
        calls.record("registered")
        registrations += 1
        heartbeatsSinceRegistered = 0
        heardSinceRegistered = false
        onRegistered?(registrations)
    }

    func sendHeartbeat() {
        calls.record("heartbeat")
        heartbeats += 1
        heartbeatsSinceRegistered += 1
        if replies.indices.contains(registrations - 1), replies[registrations - 1],
            heartbeatsSinceRegistered >= afterHeartbeats
        {
            heardSinceRegistered = true
        }
    }

    func turnOnEnded() {
        calls.record("ended")
    }
}

/// A link over a real `WatchdogMonitor`, whose heartbeats get no reply in
/// time: each is held back to be delivered late.
@MainActor
final class MonitorLink: WatchdogTurnOnLink {
    private var monitor = WatchdogMonitor(journalFound: false)
    private var now: Uptime = 1_000
    private var unanswered: [Uptime] = []
    private(set) var lateRepliesDelivered = 0

    init() {
        monitor.launched()
    }

    var heardSinceRegistered: Bool { monitor.heardSinceRegistered }

    func turnOnStarted() { monitor.discardReplies() }
    func discardReplies() { monitor.discardReplies() }
    func registered() { monitor.registered(at: now) }
    func turnOnEnded() { monitor.turnOnEnded(at: now) }

    func sendHeartbeat() {
        unanswered.append(now)
        now += 2
    }

    func deliverLateReplies() {
        for sentAt in unanswered {
            monitor.replied(canDisarm: true, heartbeatSentAt: sentAt, at: now)
            lateRepliesDelivered += 1
        }
        unanswered = []
    }

    /// A health round now, as the app's would run during the flow.
    func health(recorded: WatchdogIdentity, bundled: WatchdogIdentity) -> WatchdogHealth? {
        _ = monitor.beginRound(
            registration: .enabled, recorded: recorded, bundled: bundled, armed: false, disarmFailed: false, at: now)
        return monitor.health(at: now + WatchdogMonitor.replyWait)
    }
}

final class FakeLaunchService: WatchdogLaunchService {
    private struct State {
        var bundled: WatchdogIdentity?
        /// Calls that throw, as "register#2" for the second register.
        var failing: Set<String> = []
        var counts: [String: Int] = [:]
        var registrationAfterWait = WatchdogRegistration.enabled
        var onUnregister: (@MainActor @Sendable (Int) -> Void)?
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

    var failing: Set<String> {
        get { state.withLock { $0.failing } }
        set { state.withLock { $0.failing = newValue } }
    }

    var registrationAfterWait: WatchdogRegistration {
        get { state.withLock { $0.registrationAfterWait } }
        set { state.withLock { $0.registrationAfterWait = newValue } }
    }

    /// Runs during unregister `n` (counting from 1), before it completes.
    var onUnregister: (@MainActor @Sendable (Int) -> Void)? {
        get { state.withLock { $0.onUnregister } }
        set { state.withLock { $0.onUnregister = newValue } }
    }

    /// Records the call and returns its number, throwing if it's to fail.
    @discardableResult
    private func call(_ name: String) throws -> Int {
        calls.record(name)
        let (count, fails) = state.withLock { state in
            let count = state.counts[name, default: 0] + 1
            state.counts[name] = count
            return (count, state.failing.contains("\(name)#\(count)"))
        }
        if fails { throw Refused() }
        return count
    }

    func registration() async -> WatchdogRegistration {
        calls.record("read registration")
        return registrationAfterWait
    }

    func register() throws {
        try call("register")
    }

    func unregister() async throws {
        let number = try call("unregister")
        if let hook = onUnregister { await hook(number) }
    }

    func bundledIdentity() -> WatchdogIdentity? {
        calls.record("read identity")
        return bundled
    }
}
