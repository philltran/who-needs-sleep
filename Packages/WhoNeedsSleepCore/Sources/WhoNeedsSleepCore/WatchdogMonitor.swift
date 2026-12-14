/// The app's side of the watchdog check. Each round reads the registration,
/// sends a heartbeat and waits briefly for that heartbeat's own reply before
/// health is read, so a round is never judged on the previous round's reply.
/// Times are `UptimeClock` seconds.
public struct WatchdogMonitor: Sendable {
    /// How long a round waits for its reply: at launch, before deciding, so an
    /// app the watchdog relaunched doesn't disarm before it hears back; and on
    /// every later round.
    public static let replyWait: Uptime = 5

    private let journalFound: Bool
    private var launchPassed = false
    /// No heartbeat goes out until the app's lid guard has opened once since
    /// launch (#70), so a relaunched app that can't reach macOS power
    /// management stays silent and the watchdog's grace disarm clears the
    /// flag with its own connection.
    private var awaitingLidGuard: Bool
    private var registration = WatchdogRegistration.notRegistered
    private var recorded: WatchdogIdentity?
    private var bundled: WatchdogIdentity?
    private var lastReply: WatchdogReply?
    /// Replies to heartbeats sent before this don't count. Infinite while a
    /// turn-on flow hasn't registered yet, so none do.
    private var repliesCountFrom: Uptime = -.infinity
    /// Whether the watchdog registered last has replied. Unlike the reply
    /// health is read from, a round reading the registration as not enabled
    /// doesn't clear it, so a status that lags the register can't trigger a
    /// needless retry.
    public private(set) var heardSinceRegistered = false
    /// When the current round's heartbeat went out; nil when none did.
    private var roundStartedAt: Uptime?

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
    /// the flag set. Nil when there's no enabled watchdog to send it to, or
    /// the lid guard hasn't opened yet.
    public func report(armed: Bool, disarmFailed: Bool) -> Bool? {
        guard registration == .enabled else { return nil }
        return heartbeatSays(armed: armed, disarmFailed: disarmFailed)
    }

    /// What a heartbeat says, whatever registration the last round read. A
    /// turn-on flow sends it as is, since it has just registered the
    /// watchdog. Nil, to send none, until the lid guard has opened.
    public func heartbeatSays(armed: Bool, disarmFailed: Bool) -> Bool? {
        guard !awaitingLidGuard else { return nil }
        return launchPassed ? armed || disarmFailed : journalFound
    }

    /// Starts a round with the registration just read, the identity recorded
    /// when the watchdog was turned on, and the bundled watchdog's identity
    /// just read. Returns what its heartbeat says, or nil to send none.
    public mutating func beginRound(
        registration: WatchdogRegistration, recorded: WatchdogIdentity?, bundled: WatchdogIdentity?,
        armed: Bool, disarmFailed: Bool, at now: Uptime
    ) -> Bool? {
        self.registration = registration
        // A watchdog read as not enabled has stopped, so its replies mustn't
        // vouch for the next one, as after switching it off and on in Login
        // Items. A toggle between two rounds isn't seen: its old replies then
        // count until the reply window passes, as after a crash.
        if registration != .enabled {
            lastReply = nil
        }
        self.recorded = recorded
        self.bundled = bundled
        let heartbeat = report(armed: armed, disarmFailed: disarmFailed)
        // A round with no heartbeat has no reply to wait for.
        roundStartedAt = heartbeat == nil ? nil : now
        return heartbeat
    }

    /// A reply to the heartbeat sent at `sentAt`. Ignored when that heartbeat
    /// went out before the latest registration, since it may have reached the
    /// watchdog that registration replaced.
    public mutating func replied(canDisarm: Bool, heartbeatSentAt sentAt: Uptime, at now: Uptime) {
        guard sentAt >= repliesCountFrom else { return }
        lastReply = WatchdogReply(at: now, canDisarm: canDisarm)
        heardSinceRegistered = true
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
    /// from now on count, so a second registration discards the first's.
    public mutating func registered(at now: Uptime) {
        lastReply = nil
        repliesCountFrom = now
        heardSinceRegistered = false
    }

    /// The flow ended, a turn-on or a turn-off. If it never registered,
    /// replies to heartbeats sent from now on count again, so a failed flow
    /// doesn't leave the app deaf to the watchdog still registered; earlier
    /// ones still don't.
    public mutating func turnOnEnded(at now: Uptime) {
        if repliesCountFrom == .infinity {
            repliesCountFrom = now
        }
    }

    /// The round's health once its reply has arrived or `replyWait` has
    /// passed; nil while it's still waiting.
    public func health(at now: Uptime) -> WatchdogHealth? {
        if let start = roundStartedAt, now < start + Self.replyWait, (lastReply?.at ?? -.infinity) < start {
            return nil
        }
        return WatchdogHealth(
            registration: registration, recorded: recorded, bundled: bundled, lastReply: lastReply, at: now)
    }
}
