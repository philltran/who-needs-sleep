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
    private var registration = WatchdogRegistration.notRegistered
    private var recorded: WatchdogIdentity?
    private var bundled: WatchdogIdentity?
    private var lastReply: WatchdogReply?
    /// When the current round's heartbeat went out; nil when none did.
    private var roundStartedAt: Uptime?

    /// `journalFound` is whether the journal says an earlier run armed, which
    /// stands in for "armed" until the launch pass has run.
    public init(journalFound: Bool) {
        self.journalFound = journalFound
    }

    /// The launch pass ran; from now on heartbeats report the arming state.
    public mutating func launched() {
        launchPassed = true
    }

    /// What a heartbeat says now: armed, or a failed clear that may have left
    /// the flag set. Nil when there's no enabled watchdog to send it to.
    public func report(armed: Bool, disarmFailed: Bool) -> Bool? {
        guard registration == .enabled else { return nil }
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
        self.recorded = recorded
        self.bundled = bundled
        roundStartedAt = registration == .enabled ? now : nil
        return report(armed: armed, disarmFailed: disarmFailed)
    }

    public mutating func replied(canDisarm: Bool, at now: Uptime) {
        lastReply = WatchdogReply(at: now, canDisarm: canDisarm)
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
