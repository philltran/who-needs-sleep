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

    // MARK: Turning it off

    /// Turns the watchdog on with `turnedOn` recorded, then clears the call
    /// log, so a test starts from a watchdog that's on.
    func turnedOnService() async -> FakeLaunchService {
        let service = FakeLaunchService(calls, bundled: turnedOn)
        await registrar(service).turnOn(offeredBy: Self.notRegistered, link: FakeTurnOnLink(calls, replies: [true]))
        calls.clear()
        sleeps.reset()
        return service
    }

    @Test("turning the watchdog off stops counting it first, unregisters, then clears the record", arguments: [
        Decision.disarmed(.noBusyAgent), changed, .disarmed(.watchdogUnhealthy(.needsApproval)),
    ])
    func turnOff(offered: Decision) async {
        let service = await turnedOnService()
        let registrar = registrar(service)
        var recordedDuringUnregister: WatchdogIdentity?
        var offDuringUnregister = false
        service.onUnregister = { _ in
            recordedDuringUnregister = registrar.recordedIdentity
            offDuringUnregister = registrar.isTurningOff
        }

        await registrar.turnOff(offeredBy: offered, link: FakeTurnOffLink(calls))

        #expect(calls.entries == ["off started", "unregister", "off ended, unregistered"])
        #expect(recordedDuringUnregister == turnedOn)
        #expect(offDuringUnregister)
        #expect(registrar.recordedIdentity == nil)
        #expect(!registrar.isTurningOff)
        #expect(sleeps.durations.isEmpty)
    }

    @Test("a failed unregister keeps the record, since the watchdog is still registered")
    func turnOffFails() async {
        let service = await turnedOnService()
        service.failing = ["unregister#1"]
        let registrar = registrar(service)

        await registrar.turnOff(offeredBy: .disarmed(.noBusyAgent), link: FakeTurnOffLink(calls))

        #expect(calls.entries == ["off started", "unregister", "off ended, still registered"])
        #expect(registrar.recordedIdentity == turnedOn)
        #expect(!registrar.isTurningOff)
    }

    /// Armed, or with a failed clear that may have left the flag set, the
    /// app needs its watchdog: the menu showed the click disabled, or the
    /// app armed between the click and the flow starting.
    @Test("turning it off is refused while the app needs its watchdog, as the menu showed or as it is now", arguments: [
        (Decision.armed(.agent(name: "Claude Code", pid: 48962)), false),
        (.armed(.manualOverride(until: nil)), false),
        (.disarmed(.noBusyAgent), true),
    ])
    func turnOffRefusedWhileArmed(offered: Decision, needsWatchdogNow: Bool) async {
        let service = await turnedOnService()
        let registrar = registrar(service)

        await registrar.turnOff(offeredBy: offered, link: FakeTurnOffLink(calls, needsWatchdog: needsWatchdogNow))

        #expect(calls.entries.isEmpty)
        #expect(registrar.recordedIdentity == turnedOn)
    }

    @Test("turning it off is refused while a turn-on flow runs")
    func turnOffWhileTurningOn() async {
        let service = FakeLaunchService(calls, bundled: rebuilt)
        let registrar = registrar(service)
        sleeps.onSleep = { number in
            guard number == 1 else { return }
            await registrar.turnOff(offeredBy: Self.changed, link: FakeTurnOffLink(self.calls))
        }

        await registrar.turnOnAgain(offeredBy: Self.changed, link: FakeTurnOnLink(calls, replies: [true]))

        #expect(steps == ["started", "unregister", "register", "registered", "read identity", "ended"])
        #expect(registrar.recordedIdentity == rebuilt)
    }

    @Test("neither a turn-on nor a second turn-off starts while a turn-off runs")
    func flowsWhileTurningOff() async {
        let service = await turnedOnService()
        let registrar = registrar(service)
        let link = FakeTurnOffLink(calls)
        service.onUnregister = { [calls] number in
            guard number == 1 else { return }
            await registrar.turnOn(offeredBy: Self.notRegistered, link: FakeTurnOnLink(calls, replies: [true]))
            await registrar.turnOnAgain(offeredBy: Self.changed, link: FakeTurnOnLink(calls, replies: [true]))
            await registrar.turnOff(offeredBy: .disarmed(.noBusyAgent), link: link)
        }

        await registrar.turnOff(offeredBy: .disarmed(.noBusyAgent), link: link)

        #expect(calls.entries == ["off started", "unregister", "off ended, unregistered"])
        #expect(registrar.recordedIdentity == nil)
    }

    /// The real monitor behind the link: the old watchdog can still answer
    /// while it's unregistered, and the app mustn't arm on that; afterwards
    /// the rounds read it as not registered, the fail-closed path for a
    /// watchdog turned off in System Settings, and the menu offers Turn On
    /// Watchdog.
    @Test("the old watchdog's replies don't count while it's turned off; read as not registered after, the menu offers to turn it on")
    func healthAfterTurnOff() async {
        let service = await turnedOnService()
        let registrar = registrar(service)
        let link = MonitorLink()
        link.heardFromWatchdog(recorded: turnedOn, bundled: turnedOn)
        #expect(link.health(recorded: turnedOn, bundled: turnedOn) == .healthy)
        var healthDuringUnregister: WatchdogHealth?
        service.onUnregister = { [turnedOn] _ in
            link.deliverLateReplies()
            healthDuringUnregister = link.health(recorded: turnedOn, bundled: turnedOn)
        }

        await registrar.turnOff(offeredBy: .disarmed(.noBusyAgent), link: link)
        let after = link.health(registration: .notRegistered, recorded: registrar.recordedIdentity, bundled: turnedOn)

        #expect(link.lateRepliesDelivered > 0)
        #expect(healthDuringUnregister == .unhealthy(.notResponding))
        #expect(after == .unhealthy(.notRegistered))
        #expect(Decision.disarmed(.watchdogUnhealthy(.notRegistered)).watchdogFix == .turnOn)
    }

    /// The real monitor behind the link: the watchdog is still registered
    /// after a failed unregister, so the app must hear it again, but only
    /// from replies to heartbeats sent after the flow ended.
    @Test("after a failed turn-off, a reply from before it ended doesn't count, and a fresh one makes it healthy again")
    func recoversAfterFailedTurnOff() async {
        let service = await turnedOnService()
        service.failing = ["unregister#1"]
        let registrar = registrar(service)
        let link = MonitorLink()
        link.heardFromWatchdog(recorded: turnedOn, bundled: turnedOn)
        #expect(link.health(recorded: turnedOn, bundled: turnedOn) == .healthy)
        // A round's heartbeat in flight across the whole flow.
        link.sendHeartbeat()

        await registrar.turnOff(offeredBy: .disarmed(.noBusyAgent), link: link)
        link.deliverLateReplies()
        let stale = link.health(recorded: registrar.recordedIdentity, bundled: turnedOn)
        link.heardFromWatchdog(recorded: turnedOn, bundled: turnedOn)
        let fresh = link.health(recorded: registrar.recordedIdentity, bundled: turnedOn)

        #expect(stale == .unhealthy(.notResponding))
        #expect(fresh == .healthy)
        #expect(registrar.recordedIdentity == turnedOn)
    }

    /// The app's poll loop and health rounds run on the main actor too, so
    /// any suspension between the check and the fail-closed step would let
    /// them arm on the watchdog about to go.
    @Test("nothing runs between the armed check and counting the watchdog as off")
    func noSuspensionBeforeTurnOffStarted() async {
        let service = await turnedOnService()
        let link = ArmsWhenAskedLink()

        await registrar(service).turnOff(offeredBy: .disarmed(.noBusyAgent), link: link)

        #expect(link.armedBeforeStarted == false)
        #expect(link.armed)
    }

    /// The app's end-of-flow round can start a click; until the flow has
    /// told the app it ended, no other flow may start.
    @Test("a turn-off still counts as running when it tells the app it ended, unregistered or not", arguments: [
        true, false,
    ])
    func turningOffUntilEnded(unregistered: Bool) async {
        let service = await turnedOnService()
        if !unregistered { service.failing = ["unregister#1"] }
        let registrar = registrar(service)
        let link = EndWatchingLink(registrar)

        await registrar.turnOff(offeredBy: .disarmed(.noBusyAgent), link: link)

        #expect(link.endedWith == unregistered)
        #expect(link.turningOffAtEnd == true)
        #expect(!registrar.isTurningOff)
    }

    @Test("Turn Off Watchdog is offered while the watchdog is registered, enabled or awaiting approval", arguments: [
        (WatchdogRegistration.enabled, true), (.requiresApproval, true), (.notRegistered, false), (.notFound, false),
    ])
    func offersTurnOff(registration: WatchdogRegistration, offered: Bool) {
        #expect(registration.offersTurnOff == offered)
    }
}

/// The injected sleep: records each duration, and can run a step during
/// sleep `n` (counting from 1) while the flow waits.
@MainActor
final class Sleeps {
    private(set) var durations: [Duration] = []
    var onSleep: (@MainActor (Int) async -> Void)?

    func reset() {
        durations = []
        onSleep = nil
    }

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

/// The app's side of a turn-off flow.
@MainActor
final class FakeTurnOffLink: WatchdogTurnOffLink {
    private let calls: CallLog
    let needsWatchdog: Bool

    init(_ calls: CallLog, needsWatchdog: Bool = false) {
        self.calls = calls
        self.needsWatchdog = needsWatchdog
    }

    func turnOffStarted() { calls.record("off started") }
    func turnOffEnded(unregistered: Bool) {
        calls.record(unregistered ? "off ended, unregistered" : "off ended, still registered")
    }
}

/// A link whose app arms on the main actor as soon as anything else gets to
/// run after the flow checked it: as a poll would, at the flow's first
/// suspension.
@MainActor
final class ArmsWhenAskedLink: WatchdogTurnOffLink {
    private(set) var armed = false
    private(set) var armedBeforeStarted: Bool?

    var needsWatchdog: Bool {
        Task { @MainActor in self.armed = true }
        return false
    }

    func turnOffStarted() { armedBeforeStarted = armed }
    func turnOffEnded(unregistered: Bool) {}
}

/// A link that reads whether the registrar still counts the turn-off as
/// running when it's told the flow ended.
@MainActor
final class EndWatchingLink: WatchdogTurnOffLink {
    private let registrar: WatchdogRegistrar
    private(set) var turningOffAtEnd: Bool?
    private(set) var endedWith: Bool?

    init(_ registrar: WatchdogRegistrar) {
        self.registrar = registrar
    }

    var needsWatchdog: Bool { false }
    func turnOffStarted() {}

    func turnOffEnded(unregistered: Bool) {
        endedWith = unregistered
        turningOffAtEnd = registrar.isTurningOff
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
    func health(
        registration: WatchdogRegistration = .enabled, recorded: WatchdogIdentity?, bundled: WatchdogIdentity?
    ) -> WatchdogHealth? {
        _ = monitor.beginRound(
            registration: registration, recorded: recorded, bundled: bundled, armed: false, disarmFailed: false,
            at: now)
        return monitor.health(at: now + WatchdogMonitor.replyWait)
    }

    /// A round whose heartbeat the watchdog answers in time, so it's
    /// healthy; the heartbeat is also held back, to be delivered late again.
    func heardFromWatchdog(recorded: WatchdogIdentity, bundled: WatchdogIdentity) {
        _ = monitor.beginRound(
            registration: .enabled, recorded: recorded, bundled: bundled, armed: false, disarmFailed: false, at: now)
        monitor.replied(canDisarm: true, heartbeatSentAt: now, at: now + 1)
        unanswered.append(now)
        now += 2
    }
}

/// A turn-off over the same monitor, as the app's link does it.
extension MonitorLink: WatchdogTurnOffLink {
    var needsWatchdog: Bool { false }
    func turnOffStarted() { discardReplies() }
    func turnOffEnded(unregistered: Bool) {
        if unregistered { monitor.turnedOff(at: now) } else { turnOnEnded() }
    }
}

final class FakeLaunchService: WatchdogLaunchService {
    private struct State {
        var bundled: WatchdogIdentity?
        /// Calls that throw, as "register#2" for the second register.
        var failing: Set<String> = []
        var counts: [String: Int] = [:]
        var registrationAfterWait = WatchdogRegistration.enabled
        var onUnregister: (@MainActor @Sendable (Int) async -> Void)?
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
    var onUnregister: (@MainActor @Sendable (Int) async -> Void)? {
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
