/// What one read of the watchdog's registration found: its status with macOS
/// and the bundled watchdog's identity.
public struct WatchdogReading: Sendable, Equatable {
    public var registration: WatchdogRegistration
    /// Nil when it can't be read.
    public var bundled: WatchdogIdentity?

    public init(registration: WatchdogRegistration, bundled: WatchdogIdentity?) {
        self.registration = registration
        self.bundled = bundled
    }
}

/// The app's side of the watchdog check. Each round starts a reading of the
/// registration, sends a heartbeat beside it, and waits briefly for both that
/// reading and that heartbeat's own reply before health is read, so a round
/// is never judged on the previous round's reply. Times are `UptimeClock`
/// seconds.
///
/// A heartbeat says the app is alive, not that macOS answered, so it never
/// waits for the reading beside it: macOS can stall that for good, and the
/// watchdog would kill a working app (#86). It goes by the last reading, and
/// so does health, for `readingLimit`. Only the first reading since launch is
/// waited for however long it takes: until it completes no heartbeat goes
/// out, so the watchdog's grace disarm still covers a relaunched app that
/// can't get going.
///
/// The app drives it: `beginRound()` and `startReading(at:)`, then, until
/// `health(at:)` answers, `heartbeatDue(armed:disarmFailed:at:)` and
/// `takeEvents(at:)`. The next round starts at `nextRoundDue(at:)`. A reading
/// that finishes between rounds is judged at once, the same way, unless
/// `needsRound(at:)` says to run a round first.
public struct WatchdogMonitor: Sendable {
    /// How long a round waits for its reply: at launch, before deciding, so an
    /// app the watchdog relaunched doesn't disarm before it hears back; and on
    /// every later round.
    public static let replyWait: Uptime = 5
    /// How long health waits for a reading in flight before going by the last
    /// one. A reading that takes this long is logged.
    public static let readWait: Uptime = 5
    /// How long health may go by a completed reading while later ones don't
    /// finish. Long enough that a brief macOS stall doesn't put a lid-closed
    /// Mac to sleep; the watchdog's replies are checked throughout.
    public static let readingLimit: Uptime = 2 * 60

    /// A reading that has started and not finished.
    private struct ReadingInFlight {
        var startedAt: Uptime
        var slowLogged = false
    }

    /// The last completed reading that counts.
    private struct CompletedReading {
        var reading: WatchdogReading
        /// The identity recorded when the watchdog was turned on.
        var recorded: WatchdogIdentity?
        var at: Uptime
    }

    private struct Round {
        /// The last heartbeat before this round's got no reply in time, so
        /// this one comes later.
        var afterUnanswered: Bool
        /// When this round's heartbeat went out; nil when none has, or a flow
        /// has changed the registration since, so another is due.
        var heartbeatSentAt: Uptime?
        /// When its first reply arrived.
        var repliedAt: Uptime?

        var unanswered: Bool {
            guard let heartbeatSentAt else { return afterUnanswered }
            guard let repliedAt else { return true }
            return repliedAt >= heartbeatSentAt + WatchdogMonitor.replyWait
        }
    }

    private let journalFound: Bool
    private var launchPassed = false
    /// No heartbeat goes out until the app's lid guard has opened once since
    /// launch (#70), so a relaunched app that can't reach macOS power
    /// management stays silent and the watchdog's grace disarm clears the
    /// flag with its own connection.
    private var awaitingLidGuard: Bool
    /// At most one: a stalled reading isn't started again (#86).
    private var inFlight: ReadingInFlight?
    private var completed: CompletedReading?
    /// A reading has completed since launch, counted or not.
    private var hasRead = false
    /// Readings started before this don't count: a turn-on or turn-off flow
    /// has changed the registration since.
    private var readingsCountFrom: Uptime = -.infinity
    /// The watchdog was enabled at the last reading, or a turn-on flow has
    /// registered it since, so there's one to heartbeat. It outlasts the
    /// reading: heartbeats go on past `readingLimit`.
    private var expectsWatchdog = false {
        // Heartbeats stop, so the next one has no gap to measure.
        didSet { if !expectsWatchdog { pace = HeartbeatPace() } }
    }
    private var round: Round?
    private var pace = HeartbeatPace()
    private var events: [LogEvent] = []
    /// The longest slow reading logged since one last finished within
    /// `readWait`; nil when none has been.
    private var longestSlowReading: Uptime?
    private var lastReply: WatchdogReply?
    /// When the app last heard that the watchdog isn't enabled. A reply to a
    /// heartbeat sent before that came from a watchdog that has stopped.
    private var lastFoundOff: Uptime = -.infinity
    /// Replies to heartbeats sent before this don't count. Infinite while a
    /// turn-on flow hasn't registered yet, so none do.
    private var repliesCountFrom: Uptime = -.infinity
    /// Whether the watchdog registered last has replied. Unlike the reply
    /// health is read from, a round reading the registration as not enabled
    /// doesn't clear it, so a status that lags the register can't trigger a
    /// needless retry.
    public private(set) var heardSinceRegistered = false

    /// `journalFound` is whether the journal says an earlier run armed, which
    /// stands in for "armed" until the launch pass has run.
    /// `awaitingLidGuard` holds every heartbeat until `lidGuardOpened()`.
    public init(journalFound: Bool, awaitingLidGuard: Bool = false) {
        self.journalFound = journalFound
        self.awaitingLidGuard = awaitingLidGuard
    }

    /// The app's lid guard has opened a connection: heartbeats go out from
    /// now on, even after that connection is lost.
    public mutating func lidGuardOpened() {
        awaitingLidGuard = false
    }

    /// Ends the hold once `lidGuard` has opened. True only for the call that
    /// ends it: the watchdog was never asked while heartbeats were held, so
    /// its health is stale, and the app runs a round at once and waits for
    /// it before applying a decision (`AgentArming.awaitWatchdog()`).
    @discardableResult
    public mutating func checkLidGuard(_ lidGuard: ReconnectingLidGuard) -> Bool {
        guard awaitingLidGuard, lidGuard.hasOpened else { return false }
        lidGuardOpened()
        return true
    }

    /// The launch pass ran; from now on heartbeats report the arming state.
    public mutating func launched() {
        launchPassed = true
    }

    /// What a heartbeat says now: armed, or a failed clear that may have left
    /// the flag set. Nil when there's no enabled watchdog to send it to, none
    /// has been read since launch, or the lid guard hasn't opened yet.
    public func report(armed: Bool, disarmFailed: Bool) -> Bool? {
        guard expectsWatchdog else { return nil }
        return heartbeatSays(armed: armed, disarmFailed: disarmFailed)
    }

    /// What a heartbeat says, whatever registration the last round read. A
    /// turn-on flow sends it as is, since it has just registered the
    /// watchdog. Nil, to send none, until the lid guard has opened.
    public func heartbeatSays(armed: Bool, disarmFailed: Bool) -> Bool? {
        guard !awaitingLidGuard else { return nil }
        return launchPassed ? armed || disarmFailed : journalFound
    }

    /// Starts a round. Its reading starts beside it, unless one is still in
    /// flight.
    public mutating func beginRound() {
        round = Round(afterUnanswered: round?.unanswered ?? false)
    }

    /// Whether to start a reading now: false while one is in flight, so a
    /// stalled one isn't piled onto. True counts it as started.
    public mutating func startReading(at now: Uptime) -> Bool {
        guard inFlight == nil else { return false }
        inFlight = ReadingInFlight(startedAt: now)
        return true
    }

    /// The reading in flight finished at `finishedAt` on its own queue, and
    /// reaches the app now, with the identity `recorded` when the watchdog was
    /// turned on as it is now. False when it doesn't count, because a turn-on
    /// or turn-off flow changed the registration after it started: the app
    /// then starts another at once.
    public mutating func readingFinished(
        _ reading: WatchdogReading, recorded: WatchdogIdentity?, finishedAt: Uptime, at now: Uptime
    ) -> Bool {
        guard let started = inFlight else { return false }
        inFlight = nil
        hasRead = true
        noteFinished(started, took: finishedAt - started.startedAt)
        guard started.startedAt >= readingsCountFrom else { return false }
        completed = CompletedReading(reading: reading, recorded: recorded, at: finishedAt)
        expectsWatchdog = reading.registration == .enabled
        // A watchdog read as not enabled has stopped, so its replies mustn't
        // vouch for the next one, as after switching it off and on in Login
        // Items. A toggle between two rounds isn't seen: its old replies then
        // count until the reply window passes, as after a crash.
        if !expectsWatchdog {
            lastReply = nil
            lastFoundOff = now
        }
        return true
    }

    /// Logs how long a slow reading took: always when its start was logged,
    /// and otherwise unless one as slow already was.
    private mutating func noteFinished(_ reading: ReadingInFlight, took: Uptime) {
        let slow = took > Self.readWait
        if reading.slowLogged || (slow && took > longestSlowReading ?? 0) {
            events.append(.registrationReadFinished(after: took))
        }
        longestSlowReading = slow ? max(took, longestSlowReading ?? 0) : nil
    }

    /// What this round's heartbeat says, once a round, when it's due: at
    /// once, or as soon as a reading finds the watchdog enabled. Once more
    /// when a flow changes the registration during the round, since the first
    /// went to the watchdog before. Nil to send none.
    public mutating func heartbeatDue(armed: Bool, disarmFailed: Bool, at now: Uptime) -> Bool? {
        guard let round, round.heartbeatSentAt == nil, let says = report(armed: armed, disarmFailed: disarmFailed)
        else { return nil }
        if let late = pace.round(at: now, afterUnanswered: round.afterUnanswered) { events.append(late) }
        self.round?.heartbeatSentAt = now
        return says
    }

    /// A reply to the heartbeat sent at `sentAt`. Ignored when that heartbeat
    /// went out before the latest registration, since it may have reached the
    /// watchdog that registration replaced.
    public mutating func replied(canDisarm: Bool, heartbeatSentAt sentAt: Uptime, at now: Uptime) {
        guard sentAt >= repliesCountFrom else { return }
        heardSinceRegistered = true
        guard sentAt >= lastFoundOff else { return }
        lastReply = WatchdogReply(at: now, canDisarm: canDisarm)
        if round?.heartbeatSentAt != nil, round?.repliedAt == nil { round?.repliedAt = now }
    }

    /// A turn-on flow is starting, or about to retry, before its unregister
    /// or register: every reply so far stops counting, and none counts until
    /// it registers. The old watchdog can still answer, and the record about
    /// to match the bundled watchdog would otherwise let its replies arm the
    /// app.
    /// A turn-off flow starts the same way, so the watchdog it unregisters
    /// can't keep the app healthy while it goes.
    public mutating func discardReplies() {
        lastReply = nil
        repliesCountFrom = .infinity
        heardSinceRegistered = false
    }

    /// The flow just registered the watchdog: only replies to heartbeats sent
    /// from now on count, so a second registration discards the first's. No
    /// reading so far counts either, so the app starts another at once.
    /// Heartbeats go to the new watchdog without waiting for it.
    public mutating func registered(at now: Uptime) {
        lastReply = nil
        repliesCountFrom = now
        heardSinceRegistered = false
        discardReadings(at: now)
        expectsWatchdog = true
    }

    /// The flow ended, a turn-on or a failed turn-off. If it never registered,
    /// replies to heartbeats sent from now on count again, so a failed flow
    /// doesn't leave the app deaf to the watchdog still registered; earlier
    /// ones still don't, and nor do earlier readings, since the flow may have
    /// unregistered it: the app starts another at once.
    public mutating func turnOnEnded(at now: Uptime) {
        guard repliesCountFrom == .infinity else { return }
        repliesCountFrom = now
        discardReadings(at: now)
    }

    /// A turn-off flow has unregistered the watchdog. That's known without a
    /// reading, so it stands in for one, and no earlier reading counts.
    public mutating func turnedOff(at now: Uptime) {
        turnOnEnded(at: now)
        completed = CompletedReading(
            reading: WatchdogReading(registration: .notRegistered, bundled: nil), recorded: nil, at: now)
        expectsWatchdog = false
        lastFoundOff = now
    }

    private mutating func discardReadings(at now: Uptime) {
        completed = nil
        readingsCountFrom = now
        // The round's heartbeat, if any, went out too early to count, but the
        // next one is still timed from it.
        if let unanswered = round?.unanswered { round?.afterUnanswered = unanswered }
        round?.heartbeatSentAt = nil
        round?.repliedAt = nil
    }

    /// Health now, or nil while it's still waiting:
    /// - for the first reading since launch, however long it takes;
    /// - for a later one, until it has taken `readWait`. A stalled reading is
    ///   so waited for once, not again by every round. The wait starts over
    ///   when a flow changes the registration;
    /// - for the reply to the round's heartbeat, until `replyWait` has passed.
    ///
    /// Ask `heartbeatDue(armed:disarmFailed:at:)` first: a round isn't waiting
    /// for a reply to a heartbeat that hasn't gone out.
    public func health(at now: Uptime) -> WatchdogHealth? {
        guard hasRead else { return nil }
        if let inFlight, now < max(inFlight.startedAt, readingsCountFrom) + Self.readWait { return nil }
        // A watchdog that isn't enabled has no reply to wait for.
        if expectsWatchdog, let sent = round?.heartbeatSentAt, now < sent + Self.replyWait,
            (lastReply?.at ?? -.infinity) < sent
        {
            return nil
        }
        guard let completed, now - completed.at < Self.readingLimit else { return .unhealthy(.cannotReadRegistration) }
        return WatchdogHealth(
            registration: completed.reading.registration, recorded: completed.recorded,
            bundled: completed.reading.bundled, lastReply: lastReply, at: now)
    }

    /// When the next round is due, asked as this one ends: a heartbeat
    /// interval after this round's heartbeat went out, or after now when it
    /// got no reply in time or none went out. Neither a slow reading nor a
    /// slow reply pushes it back.
    public func nextRoundDue(at now: Uptime) -> Uptime {
        guard let round, let sent = round.heartbeatSentAt, !round.unanswered else {
            return now + Watchdog.heartbeatInterval
        }
        return sent + Watchdog.heartbeatInterval
    }

    /// Whether a reading that has just finished between rounds needs a round
    /// of its own before it's judged. macOS can stretch the app's timer while
    /// it's disarmed, so the last reply may be too old by then through no
    /// fault of the watchdog, which hasn't been asked since. Only once the
    /// next heartbeat is overdue, so with the timer on time a slow reading
    /// never adds a round.
    public func needsRound(at now: Uptime) -> Bool {
        guard expectsWatchdog, let sent = round?.heartbeatSentAt,
            now - sent > HeartbeatPace.lateAfterUnanswered
        else { return false }
        return now - (lastReply?.at ?? -.infinity) >= WatchdogHealth.replyWindow
    }

    /// What to log since the last call: a reading that's still going after
    /// `readWait`, once; how long a slow one took, when it finishes; and a
    /// late heartbeat. While readings go on being slow, only one that takes
    /// longer than any logged is logged.
    public mutating func takeEvents(at now: Uptime) -> [LogEvent] {
        if let reading = inFlight, !reading.slowLogged, now >= reading.startedAt + Self.readWait,
            now - reading.startedAt > longestSlowReading ?? 0
        {
            inFlight?.slowLogged = true
            events.append(.registrationReadSlow(after: now - reading.startedAt))
        }
        defer { events = [] }
        return events
    }
}
