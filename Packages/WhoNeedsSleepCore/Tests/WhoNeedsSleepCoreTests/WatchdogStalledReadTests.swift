import Foundation
import Testing
import WhoNeedsSleepCore

/// The app's heartbeat loop in virtual time, over the real monitor: a round
/// starts a reading, heartbeats, and is judged; a reading that finishes
/// between rounds is judged when it arrives. It mirrors `AppModel`'s loop,
/// which only adds the real clock, the reads and XPC.
struct HeartbeatLoop {
    static let start: Uptime = 8_000
    static let enabled = WatchdogReading(registration: .enabled, bundled: nil)

    var monitor = WatchdogMonitor(journalFound: false)
    /// How long read `n` (counting from 1) takes, and what it says; nil for
    /// one that never returns.
    var read: (Int) -> (takes: Uptime, says: WatchdogReading)? = { _ in (0.1, enabled) }
    /// Whether the watchdog answers a heartbeat sent this long after the
    /// start.
    var answers: (Uptime) -> Bool = { _ in true }
    var replyTakes: Uptime = 0.1
    /// How much later than due the timer fires, asked at each round's end.
    var timerLate: (Uptime) -> Uptime = { _ in 0 }

    private(set) var reads = 0
    private(set) var mostReadsInFlight = 0
    /// Seconds after the start each heartbeat went out.
    private(set) var heartbeats: [Uptime] = []
    /// Each change in health, with when it was judged.
    private(set) var judged: [(at: Uptime, health: WatchdogHealth)] = []
    private(set) var events: [LogEvent] = []

    private var tick = 0
    private var inFlight: [(finishes: Int, says: WatchdogReading)] = []
    private var replies: [(arrives: Int, sentAt: Uptime)] = []
    private var waiting = false
    private var launched = false
    private var nextRound: Int? = 0
    /// Nothing of the app's runs meanwhile.
    var stuck = false

    /// Seconds since the start.
    var elapsed: Uptime { Double(tick) / 10 }
    var now: Uptime { Self.start + elapsed }
    var health: WatchdogHealth? { judged.last?.health }

    func health(at elapsed: Uptime) -> WatchdogHealth? { judged.last { $0.at <= elapsed }?.health }
    /// When heartbeat `n` (counting from 1) went out; not a number if none
    /// did, which fails every comparison.
    func heartbeat(_ n: Int) -> Uptime { heartbeats.count >= n ? heartbeats[n - 1] : .nan }
    func heartbeats(after elapsed: Uptime) -> [Uptime] { heartbeats.filter { $0 > elapsed } }

    /// Runs until this many seconds after the start.
    mutating func run(until end: Uptime) {
        while elapsed < end {
            if !stuck { step() }
            tick += 1
        }
    }

    /// A turn-on flow has just registered the watchdog.
    mutating func registered() {
        monitor.registered(at: now)
        startReading()
    }

    /// A flow ended without registering.
    mutating func flowFailed() {
        monitor.turnOnEnded(at: now)
        startReading()
    }

    /// A turn-on flow's own heartbeat.
    mutating func flowHeartbeat() {
        guard monitor.heartbeatSays(armed: false, disarmFailed: false) != nil, answers(elapsed) else { return }
        replies.append((tick + 1, now))
    }

    /// A one-off round now, as when a flow ends.
    mutating func round() {
        monitor.beginRound()
        startReading()
        waiting = true
    }

    private mutating func startReading() {
        guard monitor.startReading(at: now) else { return }
        reads += 1
        let answer = read(reads)
        inFlight.append((answer.map { tick + Int(($0.takes * 10).rounded()) } ?? .max, answer?.says ?? Self.enabled))
        mostReadsInFlight = max(mostReadsInFlight, inFlight.count)
    }

    private mutating func step() {
        for reply in replies where reply.arrives <= tick {
            monitor.replied(canDisarm: true, heartbeatSentAt: reply.sentAt, at: now)
        }
        replies.removeAll { $0.arrives <= tick }
        if let finished = inFlight.firstIndex(where: { $0.finishes <= tick }) {
            let reading = inFlight.remove(at: finished)
            let at = Self.start + Double(reading.finishes) / 10
            if !monitor.readingFinished(reading.says, recorded: nil, finishedAt: at, at: now) { startReading() }
            // A round that's waiting picks it up.
            if !waiting { if monitor.needsRound(at: now) { round() } else { waiting = true } }
        }
        if let due = nextRound, due <= tick {
            nextRound = nil
            round()
        }
        guard waiting else { return }
        if monitor.heartbeatDue(armed: false, disarmFailed: false, at: now) != nil {
            heartbeats.append(elapsed)
            if answers(elapsed) { replies.append((tick + Int((replyTakes * 10).rounded()), now)) }
        }
        events += monitor.takeEvents(at: now)
        guard let health = monitor.health(at: now) else { return }
        waiting = false
        if judged.last?.health != health { judged.append((elapsed, health)) }
        if !launched {
            launched = true
            monitor.launched()
        }
        if nextRound == nil {
            let wait = monitor.nextRoundDue(at: now) - now + timerLate(elapsed)
            nextRound = tick + max(1, Int((wait * 10).rounded()))
        }
    }
}

/// A turn-on flow's link over a real monitor, as `AppModel`'s: the reading it
/// starts at the register comes back lagging, after the first heartbeat and
/// before its reply.
@MainActor
final class LaggingLink: WatchdogTurnOnLink {
    private var monitor = WatchdogMonitor(journalFound: false)
    private var now: Uptime = 1_000
    private var unanswered: [Uptime] = []
    private(set) var heartbeats = 0

    init() {
        _ = monitor.beginRound(registration: .notRegistered, armed: false, disarmFailed: false, at: now)
        monitor.launched()
        now += 1
    }

    var heardSinceRegistered: Bool { monitor.heardSinceRegistered }
    func turnOnStarted() { monitor.discardReplies() }
    func discardReplies() { monitor.discardReplies() }
    func registered() {
        monitor.registered(at: now)
        _ = monitor.startReading(at: now)
    }
    func turnOnEnded() { monitor.turnOnEnded(at: now) }

    func sendHeartbeat() {
        guard monitor.heartbeatSays(armed: false, disarmFailed: false) != nil else { return }
        heartbeats += 1
        unanswered.append(now)
    }

    /// The flow's wait between heartbeats.
    func pass() {
        now += 1
        _ = monitor.readingFinished(WatchdogReading(registration: .notRegistered, bundled: nil), recorded: nil, at: now)
        for sentAt in unanswered { monitor.replied(canDisarm: true, heartbeatSentAt: sentAt, at: now) }
        unanswered = []
        now += 1
    }

    /// The round after the flow, once the status has caught up.
    func healthNow() -> WatchdogHealth? {
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now)
        monitor.replied(canDisarm: true, at: now + 0.1)
        return monitor.health(at: now + 0.1)
    }
}

/// Heartbeats don't wait for the reads of the watchdog's registration and
/// identity (#86). Those reads can stall, and a working app then went silent
/// and was killed as hung.
@Suite("Watchdog monitor: a stalled read")
struct WatchdogStalledReadTests {
    let cannotRead = WatchdogHealth.unhealthy(.cannotReadRegistration)
    let notResponding = WatchdogHealth.unhealthy(.notResponding)

    /// Reads that work until read `n`, which never returns.
    func stalling(at n: Int) -> HeartbeatLoop {
        var loop = HeartbeatLoop()
        loop.read = { $0 < n ? (0.1, HeartbeatLoop.enabled) : nil }
        return loop
    }

    func gaps(_ times: [Uptime]) -> [Uptime] { zip(times.dropFirst(), times).map { $0 - $1 } }

    // MARK: Heartbeats keep their schedule

    @Test("a read that never returns, after a first completed one, doesn't delay a heartbeat, even past the limit")
    func heartbeatsOnSchedule() {
        var steady = HeartbeatLoop()
        steady.run(until: 300)
        var loop = stalling(at: 3)
        loop.run(until: 300)

        #expect(loop.heartbeats == steady.heartbeats)
        #expect(loop.heartbeats.count >= 29)
        #expect(gaps(loop.heartbeats).allSatisfy { $0 > 9.9 && $0 < 10.5 })
    }

    @Test("a heartbeat goes out before its round's reading, on what the last one said")
    func heartbeatBeforeReading() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()

        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010) == true)

        #expect(monitor.heartbeatDue(armed: true, disarmFailed: false, at: 1_010) == true)
        // Once a round.
        #expect(monitor.heartbeatDue(armed: true, disarmFailed: false, at: 1_010.1) == nil)
    }

    // MARK: Launch

    @Test("with no reading completed since launch, no heartbeat goes out, so the grace disarms a relaunched app's flag")
    func silentUntilFirstReading() {
        var loop = stalling(at: 1)
        loop.run(until: 300)
        var watchdog = Watchdog(journalFound: true, at: HeartbeatLoop.start)

        #expect(loop.heartbeats.isEmpty)
        #expect(loop.judged.isEmpty)
        #expect(loop.monitor.report(armed: true, disarmFailed: true) == nil)
        #expect(watchdog.handle(.tick, at: HeartbeatLoop.start + Watchdog.grace) == [.disarm(.startUpGrace)])
    }

    @Test("the launch wait ends when the first reading completes, however late: one heartbeat, its reply, then health")
    func launchWaitEnds() {
        var loop = HeartbeatLoop()
        loop.read = { ($0 == 1 ? 200 : 0.1, HeartbeatLoop.enabled) }
        loop.run(until: 201)

        #expect(loop.heartbeats == [200])
        #expect(loop.judged.map(\.at) == [200.1])
        #expect(loop.health == .healthy)
        #expect(!loop.events.contains { if case .heartbeatLate = $0 { true } else { false } })
    }

    // MARK: The 2-minute limit

    @Test("with replies arriving, a stalled read leaves the watchdog healthy for 2 minutes after the last reading, then unhealthy for its own reason")
    func limit() {
        // Read 2, started at about 10 s, completes; read 3 doesn't.
        var loop = stalling(at: 3)
        loop.run(until: 300)
        let lastReading = loop.heartbeat(2) + 0.1

        #expect(WatchdogMonitor.readingLimit == 120)
        #expect(loop.judged.map(\.health) == [.healthy, cannotRead])
        let lost = loop.judged[1].at
        #expect(lost >= lastReading + 120)
        // Judged at a round's end, so at most a round later.
        #expect(lost <= lastReading + 120 + 11)
    }

    @Test("the limit itself: healthy just before it, unhealthy at it")
    func limitBoundary() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010) == true)
        monitor.replied(canDisarm: true, at: 1_119)
        _ = monitor.heartbeatDue(armed: false, disarmFailed: false, at: 1_119)
        monitor.replied(canDisarm: true, at: 1_119.1)

        #expect(monitor.health(at: 1_119.9) == .healthy)
        #expect(monitor.health(at: 1_120) == cannotRead)
    }

    @Test("with replies stopping too, it isn't responding on the same timing as with working reads, well before 2 minutes")
    func repliesStop() {
        var steady = HeartbeatLoop()
        steady.answers = { $0 < 15 }
        steady.run(until: 60)
        var loop = stalling(at: 3)
        loop.answers = { $0 < 15 }
        loop.run(until: 60)

        #expect(loop.judged.map(\.health) == [.healthy, notResponding])
        #expect(loop.judged.map(\.at) == steady.judged.map(\.at))
        let lastReply = loop.heartbeat(2) + 0.1
        #expect(loop.judged[1].at - lastReply <= 31)
    }

    @Test("a round waits up to 5 s for its own reading, then is judged on the last one, and later rounds don't wait for it again")
    func roundWaitsForItsReading() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010) == true)
        _ = monitor.heartbeatDue(armed: false, disarmFailed: false, at: 1_010)
        monitor.replied(canDisarm: true, at: 1_010.1)

        #expect(monitor.health(at: 1_014.9) == nil)
        #expect(monitor.health(at: 1_015) == .healthy)
        // The wait doesn't push the next heartbeat back.
        #expect(monitor.nextRoundDue(at: 1_015) == 1_020)

        monitor.beginRound()
        #expect(monitor.startReading(at: 1_020.1) == false)
        _ = monitor.heartbeatDue(armed: false, disarmFailed: false, at: 1_020.1)
        monitor.replied(canDisarm: true, at: 1_020.2)
        #expect(monitor.health(at: 1_020.2) == .healthy)
    }

    @Test("a sleep in the middle of a stalled read uses none of the 2 minutes, since uptime stops")
    func sleepDuringStall() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010) == true)
        _ = monitor.heartbeatDue(armed: true, disarmFailed: false, at: 1_010)

        // The Mac sleeps for hours here. The timer fires at the wake, early
        // in uptime, and the reply is the first thing heard.
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010.4) == false)
        #expect(monitor.heartbeatDue(armed: true, disarmFailed: false, at: 1_010.4) == true)
        monitor.replied(canDisarm: true, at: 1_010.5)
        #expect(monitor.health(at: 1_015) == .healthy)
        #expect(monitor.takeEvents(at: 1_010.5) == [])
    }

    // MARK: A late result

    @Test("a read that finishes late, just before the limit or after it, is used when it arrives, and a good one is healthy", arguments: [
        // Read 1 finished at 0.1 s and read 2 starts at about 10 s, so the
        // limit passes about 110 s into it.
        (30.0, false), (109, false), (112, true), (200, true),
    ])
    func lateGoodReading(takes: Uptime, limitJudged: Bool) {
        var loop = HeartbeatLoop()
        loop.read = { ($0 == 2 ? takes : 0.1, HeartbeatLoop.enabled) }
        loop.run(until: 20)
        let started = loop.heartbeat(2)
        loop.run(until: started + takes + 0.2)

        #expect(loop.health == .healthy)
        #expect(loop.judged.map(\.health) == (limitJudged ? [.healthy, cannotRead, .healthy] : [.healthy]))

        // And the limit starts again from it: the reads work from here on.
        loop.run(until: started + takes + 150)
        #expect(loop.health == .healthy)
    }

    @Test("a late reading that says the watchdog is off, needs approval or changed takes effect when it arrives", arguments: [
        (WatchdogReading(registration: .notRegistered, bundled: nil), WatchdogProblem.notRegistered),
        (WatchdogReading(registration: .requiresApproval, bundled: nil), .needsApproval),
        (WatchdogReading(registration: .notFound, bundled: nil), .notRegistered),
    ])
    func lateBadReading(says: WatchdogReading, problem: WatchdogProblem) {
        var loop = HeartbeatLoop()
        loop.read = { $0 == 2 ? (33, says) : (0.1, $0 < 2 ? HeartbeatLoop.enabled : says) }
        loop.run(until: 20)
        let arrives = loop.heartbeat(2) + 33
        loop.run(until: arrives + 0.2)

        #expect(loop.judged.map(\.health) == [.healthy, .unhealthy(problem)])
        #expect(abs(loop.judged[1].at - arrives) < 0.15)
        loop.run(until: arrives + 60)
        #expect(loop.heartbeats(after: arrives).isEmpty)
    }

    @Test("a late reading with a changed identity takes effect too")
    func lateChangedReading() {
        var monitor = WatchdogMonitor(journalFound: false)
        let pinned = WatchdogIdentity.cdhash("5f1c0e2a")
        _ = monitor.beginRound(
            registration: .enabled, recorded: pinned, bundled: pinned, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010) == true)
        _ = monitor.heartbeatDue(armed: false, disarmFailed: false, at: 1_010)
        monitor.replied(canDisarm: true, at: 1_010.1)

        let counted = monitor.readingFinished(
            WatchdogReading(registration: .enabled, bundled: .cdhash("9b3d47e0")), recorded: pinned, at: 1_017)

        #expect(counted)
        #expect(monitor.health(at: 1_017) == .unhealthy(.changedSinceTurnedOn))
    }

    @Test("a reading that finds the watchdog enabled heartbeats in that same round and waits for the reply, so it never flashes not responding")
    func enabledMidRound() {
        var loop = HeartbeatLoop()
        loop.read = { $0 == 1 ? (0.1, WatchdogReading(registration: .notRegistered, bundled: nil)) : (3, HeartbeatLoop.enabled) }
        loop.run(until: 30)

        #expect(loop.judged.map(\.health) == [.unhealthy(.notRegistered), .healthy])
        #expect(loop.heartbeats.first == loop.judged[1].at - 0.1)
        #expect(!loop.events.contains { if case .heartbeatLate = $0 { true } else { false } })
    }

    /// The heartbeat goes out beside the reading now, so a watchdog on its
    /// way out can answer just after the reading that found it off.
    @Test("a reply that lands after a reading found the watchdog off doesn't vouch for the next one")
    func replyAfterFoundOff() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010) == true)
        _ = monitor.heartbeatDue(armed: false, disarmFailed: false, at: 1_010)
        _ = monitor.readingFinished(
            WatchdogReading(registration: .requiresApproval, bundled: nil), recorded: nil, at: 1_010.05)
        monitor.replied(canDisarm: true, heartbeatSentAt: 1_010, at: 1_010.1)
        #expect(monitor.health(at: 1_010.1) == .unhealthy(.needsApproval))

        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_020)

        #expect(monitor.health(at: 1_020 + WatchdogMonitor.replyWait) == notResponding)
    }

    // MARK: One reading at a time

    @Test("a stalled read isn't started a second time while it's in flight, and reads go on once it finishes")
    func oneReadInFlight() {
        var stalled = stalling(at: 2)
        stalled.run(until: 300)
        #expect(stalled.reads == 2)
        #expect(stalled.mostReadsInFlight == 1)

        var late = HeartbeatLoop()
        late.read = { ($0 == 2 ? 60 : 0.1, HeartbeatLoop.enabled) }
        late.run(until: 120)
        #expect(late.mostReadsInFlight == 1)
        #expect(late.reads > 5)
    }

    // MARK: Turn-on and turn-off flows

    /// A loop whose second reading, started at about 10 s, is in flight.
    func midRead(finishing takes: Uptime?, says: WatchdogReading = HeartbeatLoop.enabled, then: WatchdogReading) -> HeartbeatLoop {
        var loop = HeartbeatLoop()
        loop.read = { n in
            switch n {
            case 1: (0.1, HeartbeatLoop.enabled)
            case 2: takes.map { ($0, says) }
            default: (0.1, then)
            }
        }
        loop.run(until: 20)
        return loop
    }

    @Test("a reading started before a turn-on registered and finished after it is ignored, and a fresh one is read at once")
    func turnOnIgnoresEarlierReading() {
        let off = WatchdogReading(registration: .notRegistered, bundled: nil)
        var loop = midRead(finishing: 30, says: off, then: HeartbeatLoop.enabled)
        loop.monitor.discardReplies()
        loop.run(until: 21)
        loop.monitor.registered(at: loop.now)
        loop.monitor.turnOnEnded(at: loop.now)
        loop.round()
        loop.run(until: 39)
        // Nothing read since the register: unknown, so fail closed, while
        // heartbeats go on to the watchdog just registered.
        #expect(loop.health == cannotRead)
        #expect(loop.reads == 2)
        #expect(!loop.heartbeats(after: 21).isEmpty)

        loop.run(until: loop.heartbeat(2) + 30.4)

        #expect(!loop.judged.contains { $0.health == .unhealthy(.notRegistered) })
        #expect(loop.reads == 3)
        #expect(loop.health == .healthy)
        #expect(loop.mostReadsInFlight == 1)
    }

    @Test("a reading started before a turn-off and finished after it is ignored: the watchdog stays off, with its own reason")
    func turnOffIgnoresEarlierReading() {
        let off = WatchdogReading(registration: .notRegistered, bundled: nil)
        var loop = midRead(finishing: 30, then: off)
        loop.monitor.discardReplies()
        loop.run(until: 21)
        loop.monitor.turnedOff(at: loop.now)
        loop.round()
        loop.run(until: 60)

        #expect(loop.judged.last { $0.at < 21 }?.health != cannotRead)
        #expect(loop.judged.filter { $0.at >= 21 }.allSatisfy { $0.health == .unhealthy(.notRegistered) })
        #expect(loop.health == .unhealthy(.notRegistered))
        #expect(loop.heartbeats(after: 21).isEmpty)
        #expect(loop.reads > 2)
    }

    @Test("a flow that failed before registering ignores a reading from before it ended")
    func failedFlowIgnoresEarlierReading() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010) == true)
        monitor.discardReplies()
        monitor.turnOnEnded(at: 1_012)

        #expect(monitor.readingFinished(HeartbeatLoop.enabled, recorded: nil, at: 1_013) == false)
        #expect(monitor.startReading(at: 1_013) == true)
        #expect(monitor.readingFinished(HeartbeatLoop.enabled, recorded: nil, at: 1_013.1) == true)
    }

    @Test("two flows in a row during one stalled read: it's ignored after both, never read twice at once, and the wait ends")
    func twoFlowsInARow() {
        var loop = midRead(finishing: 60, then: HeartbeatLoop.enabled)
        // Off, then on again.
        loop.monitor.discardReplies()
        loop.run(until: 22)
        loop.monitor.turnedOff(at: loop.now)
        loop.round()
        loop.run(until: 30)
        #expect(loop.health == .unhealthy(.notRegistered))
        loop.monitor.discardReplies()
        loop.run(until: 31)
        loop.monitor.registered(at: loop.now)
        loop.monitor.turnOnEnded(at: loop.now)
        loop.round()
        loop.run(until: 60)
        #expect(loop.health == cannotRead)
        // The watchdog just turned on hears from the app, though no reading
        // has said it's enabled.
        #expect(loop.heartbeats(after: 31).count >= 2)

        loop.run(until: 90)

        #expect(loop.health == .healthy)
        #expect(loop.mostReadsInFlight == 1)
        #expect(!gaps(loop.heartbeats(after: 31)).contains { $0 > 15.5 })
    }

    @Test("a reading from before the register stops counting even when it had finished")
    func registeredDropsFinishedReading() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.discardReplies()
        monitor.registered(at: 1_001)
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_002) == true)
        _ = monitor.heartbeatDue(armed: false, disarmFailed: false, at: 1_002)
        monitor.replied(canDisarm: true, at: 1_002.1)

        #expect(monitor.health(at: 1_002.1) == nil)
        #expect(monitor.health(at: 1_002 + WatchdogMonitor.readWait) == cannotRead)
    }

    /// The register drops the reading, and the round waiting then for its
    /// reply mustn't take that for one macOS won't give.
    @Test("registering while a round waits never says the registration can't be read, whether the new watchdog answers or not", arguments: [
        true, false,
    ])
    func registeredWhileRoundWaits(newAnswers: Bool) {
        var loop = HeartbeatLoop()
        loop.answers = { $0 < 15 || (newAnswers && $0 > 22) }
        loop.run(until: 20.5)
        #expect(loop.heartbeats.last.map { $0 > 20 } == true)
        loop.monitor.discardReplies()
        loop.run(until: 22)
        loop.registered()
        for second in stride(from: 22.2, to: 40, by: 2) {
            loop.run(until: second)
            loop.flowHeartbeat()
        }
        loop.monitor.turnOnEnded(at: loop.now)
        loop.round()
        loop.run(until: 60)

        #expect(!loop.judged.contains { $0.health == cannotRead })
        #expect(loop.health == (newAnswers ? .healthy : notResponding))
        #expect(loop.mostReadsInFlight == 1)
    }

    @Test("nor when an earlier read was still stalled at the register, unless macOS goes on not answering")
    func registeredWhileReadStalled() {
        var loop = HeartbeatLoop()
        loop.read = { ($0 == 3 ? 8 : 0.1, HeartbeatLoop.enabled) }
        loop.run(until: 24)
        loop.monitor.discardReplies()
        loop.registered()
        loop.run(until: 60)
        #expect(!loop.judged.contains { $0.health == cannotRead })
        #expect(loop.health == .healthy)

        var stalled = stalling(at: 3)
        stalled.run(until: 24)
        stalled.monitor.discardReplies()
        stalled.registered()
        stalled.run(until: 28.5)
        #expect(stalled.health == .healthy)
        stalled.run(until: 29.5)
        #expect(stalled.health == cannotRead)
    }

    /// The round's first heartbeat went to the watchdog the register
    /// replaced, so its silence says nothing about the new one.
    @Test("a watchdog registered between rounds is asked before it's judged")
    func registeredBetweenRounds() {
        var loop = HeartbeatLoop()
        loop.run(until: 27)
        loop.monitor.discardReplies()
        loop.registered()
        loop.run(until: 28)

        #expect(loop.heartbeats.last.map { $0 >= 27 } == true)
        #expect(loop.judged.map(\.health) == [.healthy])
    }

    @Test("the old watchdog's reply doesn't count as the new one's, so a new one that's silent is given its full wait")
    func registerRestartsRound() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.replied(canDisarm: true, at: 1_000.1)
        monitor.discardReplies()
        monitor.registered(at: 1_002)
        #expect(monitor.startReading(at: 1_002) == true)

        #expect(monitor.heartbeatDue(armed: false, disarmFailed: false, at: 1_002.1) == false)
        #expect(monitor.readingFinished(HeartbeatLoop.enabled, recorded: nil, at: 1_002.2) == true)

        #expect(monitor.health(at: 1_007) == nil)
        #expect(monitor.health(at: 1_007.1) == notResponding)
        #expect(monitor.nextRoundDue(at: 1_007.1) == 1_017.1)
    }

    @Test("a flow that fails while a round waits doesn't say so either")
    func flowFailsWhileRoundWaits() {
        var loop = HeartbeatLoop()
        loop.answers = { $0 < 15 || $0 > 23 }
        loop.run(until: 20.5)
        loop.monitor.discardReplies()
        loop.run(until: 22)
        loop.flowFailed()
        loop.run(until: 60)

        #expect(!loop.judged.contains { $0.health == cannotRead })
        #expect(loop.health == .healthy)
    }

    /// The status can lag the register, and the reading started right after
    /// it is the likeliest to see that.
    @MainActor
    @Test("a reading that still says not registered just after the register doesn't stop the flow's heartbeats or cause a retry")
    func laggingStatusDuringFlow() async {
        let calls = CallLog()
        let link = LaggingLink()
        let registrar = WatchdogRegistrar(
            service: FakeLaunchService(calls, bundled: .cdhash("5f1c0e2a")), defaults: InMemorySettingsStore(),
            sleep: { _ in link.pass() })

        await registrar.turnOn(offeredBy: .disarmed(.watchdogUnhealthy(.notRegistered)), link: link)

        #expect(calls.entries.filter { $0 == "register" }.count == 1)
        #expect(!calls.entries.contains("unregister"))
        #expect(link.heartbeats > 0)
        #expect(link.healthNow() == .healthy)
    }

    // MARK: The watchdog switched off and on in Login Items

    /// The reading finishes on its own queue a moment before the main actor
    /// hears of it.
    @Test("a reply to a heartbeat sent between a reading finding the watchdog off and the app hearing so doesn't vouch for the next one")
    func replyAcrossDelivery() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010) == true)
        #expect(monitor.heartbeatDue(armed: false, disarmFailed: false, at: 1_010.004) == false)
        #expect(
            monitor.readingFinished(
                WatchdogReading(registration: .notRegistered, bundled: nil), recorded: nil, finishedAt: 1_010.002,
                at: 1_010.006) == true)
        monitor.replied(canDisarm: true, heartbeatSentAt: 1_010.004, at: 1_010.01)

        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_020)

        #expect(monitor.health(at: 1_020 + WatchdogMonitor.replyWait) == notResponding)
    }

    @Test("the limit runs from when a reading finished, not from when the app heard")
    func limitFromFinish() {
        var monitor = WatchdogMonitor(journalFound: false)
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_000) == true)
        #expect(monitor.readingFinished(HeartbeatLoop.enabled, recorded: nil, finishedAt: 1_001, at: 1_004) == true)
        monitor.launched()
        _ = monitor.heartbeatDue(armed: false, disarmFailed: false, at: 1_115)
        monitor.replied(canDisarm: true, at: 1_115.1)

        #expect(monitor.health(at: 1_120.9) == .healthy)
        #expect(monitor.health(at: 1_121) == cannotRead)
    }

    // MARK: A reading between rounds, with the timer stretched

    @Test("a reading that arrives once the last reply is too old asks the watchdog before judging it")
    func staleReplyAsksFirst() {
        var loop = HeartbeatLoop()
        loop.read = { ($0 == 2 ? 30 : 0.1, HeartbeatLoop.enabled) }
        // App Nap, while disarmed.
        loop.timerLate = { $0 > 9 ? 60 : 0 }
        loop.run(until: 60)

        #expect(loop.judged.map(\.health) == [.healthy])
        // One when the reading arrived, with the timer still asleep.
        #expect(loop.heartbeats.count == 3)
        #expect(abs(loop.heartbeat(3) - loop.heartbeat(2) - 30) < 0.15)
    }

    @Test("and a watchdog that doesn't answer then isn't responding")
    func staleReplyUnanswered() {
        var loop = HeartbeatLoop()
        loop.read = { ($0 == 2 ? 30 : 0.1, HeartbeatLoop.enabled) }
        loop.timerLate = { $0 > 9 ? 60 : 0 }
        loop.answers = { $0 < 15 }
        loop.run(until: 60)

        #expect(loop.judged.map(\.health) == [.healthy, notResponding])
    }

    @Test("a reading is judged without a round while the last reply is recent enough, or when it finds the watchdog off")
    func noRoundNeeded() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        monitor.replied(canDisarm: true, at: 1_000.1)

        #expect(!monitor.needsRound(at: 1_025))
        #expect(monitor.needsRound(at: 1_025.2))

        #expect(monitor.startReading(at: 1_030) == true)
        #expect(
            monitor.readingFinished(WatchdogReading(registration: .notRegistered, bundled: nil), recorded: nil, at: 1_031)
                == true)
        #expect(!monitor.needsRound(at: 1_031))
        #expect(monitor.health(at: 1_031) == .unhealthy(.notRegistered))
    }

    @Test("slow reads never chain rounds, however slow, with a watchdog that answers or one that doesn't", arguments: [
        5.5, 6, 9, 12, 14.8, 16, 26, 40,
    ], [true, false])
    func slowReadsDontChainRounds(takes: Uptime, answered: Bool) {
        var loop = HeartbeatLoop()
        loop.read = { ($0 == 1 ? 0.1 : takes, HeartbeatLoop.enabled) }
        loop.answers = { answered || $0 < 15 }
        loop.run(until: 600)

        #expect(gaps(loop.heartbeats).allSatisfy { $0 > 9.9 })
        #expect(loop.health == (answered ? .healthy : notResponding))
        #expect(loop.mostReadsInFlight == 1)
    }

    @Test("nor with a late timer: a slow read adds a round only when the next heartbeat is overdue", arguments: [
        6, 12, 18, 26, 40,
    ], [true, false])
    func lateTimerDoesntChainRounds(takes: Uptime, answered: Bool) {
        var loop = HeartbeatLoop()
        loop.read = { ($0 == 1 ? 0.1 : takes, HeartbeatLoop.enabled) }
        loop.answers = { answered || $0 < 15 }
        loop.timerLate = { _ in 20 }
        loop.run(until: 600)

        // The late timer may still follow an added round closely, once.
        #expect(zip(loop.heartbeats.dropFirst(2), loop.heartbeats).allSatisfy { $0 - $1 > 17 })
        #expect(loop.heartbeats.count < 50)
    }

    // MARK: Quitting

    @Test("quitting during a stalled read still tells the watchdog it isn't armed, without waiting for the read")
    func quitDuringStall() {
        var loop = stalling(at: 2)
        loop.run(until: 40)

        #expect(loop.monitor.report(armed: false, disarmFailed: false) == false)
    }

    // MARK: The lid-guard hold (#70, #72)

    @Test("while the lid guard hasn't opened, a stalled read sends nothing; once it opens, heartbeats start on the last reading and the round ends")
    func lidGuardHold() {
        var monitor = WatchdogMonitor(journalFound: true, awaitingLidGuard: true)
        #expect(monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000) == nil)
        monitor.launched()
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_010) == true)
        #expect(monitor.heartbeatDue(armed: false, disarmFailed: true, at: 1_010) == nil)
        #expect(monitor.health(at: 1_015) == notResponding)

        monitor.lidGuardOpened()
        monitor.beginRound()

        #expect(monitor.startReading(at: 1_016) == false)
        #expect(monitor.heartbeatDue(armed: false, disarmFailed: true, at: 1_016) == true)
        #expect(monitor.health(at: 1_016.1) == nil)
        monitor.replied(canDisarm: true, at: 1_016.2)
        #expect(monitor.health(at: 1_016.2) == .healthy)
    }

    // MARK: Policy

    @Test("past the limit the app disarms for its own reason, with no watchdog fix, and arms again on the next good reading")
    func policy() {
        let busy = AgentActivity.read([BusyAgent(name: "Claude Code", pid: 48962)])
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let lost = Policy.decide(PolicySnapshot(agents: busy, watchdog: cannotRead, now: at))

        #expect(lost == .disarmed(.watchdogUnhealthy(.cannotReadRegistration)))
        #expect(lost.watchdogFix == nil)
        #expect("\(WatchdogProblem.cannotReadRegistration)" == "can't read the watchdog's registration")
        #expect(
            PermissionRow.watchdog(cannotRead, fix: lost.watchdogFix, checking: false)
                == PermissionRow(status: "Can't read the watchdog's registration", tone: .attention, fix: nil))
        #expect(
            Policy.decide(PolicySnapshot(agents: busy, watchdog: .healthy, now: at))
                == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    // MARK: Logging

    @Test("a read that never returns is logged once, 5 s in")
    func stalledReadLogged() {
        var loop = stalling(at: 2)
        loop.run(until: 12)
        #expect(loop.events == [])
        loop.run(until: 300)

        #expect(loop.events.map(\.text) == ["still reading the watchdog's registration after 5 s"])
    }

    @Test("a slow read that finishes is logged with how long it took, once, and a quick one never")
    func slowReadLogged() {
        var loop = HeartbeatLoop()
        loop.read = { ($0 == 2 ? 42 : $0 == 5 ? 4.9 : 0.1, HeartbeatLoop.enabled) }
        loop.run(until: 200)

        #expect(loop.events.map(\.text) == [
            "still reading the watchdog's registration after 5 s", "reading the watchdog's registration took 42 s",
        ])
    }

    @Test("reads that stay slow are logged for the first one only, until one is quick again")
    func slowEpisodeLoggedOnce() {
        var loop = HeartbeatLoop()
        loop.read = { (2...80).contains($0) || $0 == 90 ? (6, HeartbeatLoop.enabled) : (0.1, HeartbeatLoop.enabled) }
        loop.run(until: 1_200)
        let episode = [
            "still reading the watchdog's registration after 5 s", "reading the watchdog's registration took 6 s",
        ]

        #expect(loop.reads > 90)
        #expect(loop.events.map(\.text) == episode + episode)
    }

    @Test("in a run of slow reads, one that takes longer than any logged is logged too, even one that never returns")
    func slowerReadLogged() {
        var loop = HeartbeatLoop()
        loop.read = { n in
            switch n {
            case 1: (0.1, HeartbeatLoop.enabled)
            case 8: (33, HeartbeatLoop.enabled)
            case 12: nil
            default: (6, HeartbeatLoop.enabled)
            }
        }
        loop.run(until: 600)
        let texts = loop.events.map(\.text)

        #expect(texts.count == 5)
        #expect(texts.contains("reading the watchdog's registration took 33 s"))
        #expect(texts.last?.hasPrefix("still reading") == true)
    }

    @Test("a slow read whose start was logged always gets its finish, even one that finished just inside 5 s")
    func finishFollowsStart() {
        var monitor = WatchdogMonitor(journalFound: false)
        monitor.beginRound()
        #expect(monitor.startReading(at: 1_000) == true)
        #expect(monitor.takeEvents(at: 1_005.02).count == 1)

        #expect(monitor.readingFinished(HeartbeatLoop.enabled, recorded: nil, finishedAt: 1_004.98, at: 1_005.03) == true)

        #expect(monitor.takeEvents(at: 1_005.03).map(\.text) == ["reading the watchdog's registration took 5 s"])
    }

    @Test("a stalled first read is logged too")
    func stalledLaunchLogged() {
        var loop = stalling(at: 1)
        loop.run(until: 60)

        #expect(loop.events.map(\.text) == ["still reading the watchdog's registration after 5 s"])
    }

    @Test("a late heartbeat is logged once with its gap, and one whose predecessor got no answer isn't late for that")
    func lateHeartbeatLogged() {
        var loop = HeartbeatLoop()
        loop.run(until: 21)
        let last = (loop.heartbeats.last ?? .nan)
        loop.stuck = true
        loop.run(until: last + 18)
        loop.stuck = false
        loop.run(until: 100)

        #expect(loop.events.count == 1)
        guard case .heartbeatLate(let after)? = loop.events.first else {
            Issue.record("no late heartbeat logged: \(loop.events)")
            return
        }
        #expect(abs(after - 18) < 0.15)

        var unanswered = HeartbeatLoop()
        unanswered.answers = { $0 < 15 }
        unanswered.run(until: 300)
        #expect(unanswered.events == [])
    }

    @Test("replies that take almost 5 s don't put the next heartbeat off, so none is late")
    func slowRepliesAreOnSchedule() {
        var loop = HeartbeatLoop()
        loop.replyTakes = 4.9
        // The usual slack of a real timer.
        loop.timerLate = { _ in 0.3 }
        loop.run(until: 300)

        #expect(gaps(loop.heartbeats).allSatisfy { $0 < 10.5 })
        #expect(loop.judged.map(\.health) == [.healthy])
        #expect(loop.events == [])
    }

    @Test("a watchdog off for a single round and on again doesn't make the next heartbeat late")
    func offForOneRoundIsNotLate() {
        var loop = HeartbeatLoop()
        loop.read = { (4.5, $0 == 3 ? WatchdogReading(registration: .notRegistered, bundled: nil) : HeartbeatLoop.enabled) }
        loop.answers = { $0 < 24 || $0 > 35 }
        loop.run(until: 100)

        #expect(loop.judged.map(\.health) == [.healthy, .unhealthy(.notRegistered), .healthy])
        // The off round had sent one before its reading said so.
        #expect(gaps(loop.heartbeats).contains { $0 > HeartbeatPace.lateAfterUnanswered })
        #expect(loop.events == [])
    }

    /// The register clears the round's heartbeat, but not that it went
    /// unanswered, so the next one is still due after 15 s, not 10.
    @Test("registering between rounds after an unanswered heartbeat doesn't make the next one late", arguments: [
        // With 0.3 s of timer slack, then late in earnest.
        (1_015.3, false, nil), (1_017.5, false, 17.5),
        // An answered one leaves the usual limit.
        (1_015.3, true, 15.3),
    ] as [(Uptime, Bool, Uptime?)])
    func registeredAfterUnanswered(next: Uptime, answered: Bool, late: Uptime?) {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: 1_000)
        monitor.launched()
        if answered { monitor.replied(canDisarm: true, at: 1_000.1) }
        // A retry registers twice.
        for registeredAt in [1_012.0, 1_013] {
            monitor.discardReplies()
            monitor.registered(at: registeredAt)
        }
        #expect(monitor.startReading(at: 1_013) == true)

        monitor.beginRound()
        #expect(monitor.heartbeatDue(armed: false, disarmFailed: false, at: next) == false)

        #expect(monitor.takeEvents(at: next).map(\.text) == (late.map { [LogEvent.heartbeatLate(after: $0).text] } ?? []))
    }

    @Test("the time a watchdog was off isn't a late heartbeat once it's on again")
    func offIsNotLate() {
        var loop = HeartbeatLoop()
        loop.read = { (0.1, (3...6).contains($0) ? WatchdogReading(registration: .notRegistered, bundled: nil) : HeartbeatLoop.enabled) }
        loop.run(until: 100)

        #expect(gaps(loop.heartbeats).contains { $0 > 30 })
        #expect(loop.health == .healthy)
        #expect(loop.events == [])
    }
}
