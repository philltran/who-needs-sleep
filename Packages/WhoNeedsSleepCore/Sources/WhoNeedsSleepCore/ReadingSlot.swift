/// The one reading of its kind that may be in flight, so a stalled one isn't
/// piled onto, and what's worth logging about slow ones. What a late reading
/// is worth is its owner's call: `WatchdogMonitor` uses it, `AgentPolling` may
/// drop it. Times are `UptimeClock` seconds.
struct ReadingSlot: Sendable {
    /// A reading that takes this long is slow, and logged. It's more than a
    /// logging threshold, so changing it changes when the app disarms: it's
    /// also how long the watchdog's health waits for a reading in flight
    /// (`WatchdogMonitor.readWait`), and how long `AgentPolling` lets one go on
    /// before it can count as stalled past the limit, or be dropped for it.
    static let slowAfter: Uptime = 5

    /// When the reading in flight started; nil when none is.
    private(set) var startedAt: Uptime?
    /// The reading in flight was logged as slow.
    private var slowLogged = false
    /// The longest slow reading logged since one last finished within
    /// `slowAfter`; nil when none has been.
    private var longestSlow: Uptime?

    /// Whether to start a reading now: false while one is in flight. True
    /// counts it as started.
    mutating func start(at now: Uptime) -> Bool {
        guard startedAt == nil else { return false }
        startedAt = now
        slowLogged = false
        return true
    }

    /// The reading in flight finished: when it started, and how long it took
    /// when that's worth logging: always when it was logged as slow, and
    /// otherwise when it was slow and slower than any logged. Nil when none
    /// was in flight.
    mutating func finish(at finishedAt: Uptime) -> (startedAt: Uptime, slowTook: Uptime?)? {
        guard let startedAt else { return nil }
        self.startedAt = nil
        let took = finishedAt - startedAt
        let slow = took > Self.slowAfter
        let logs = slowLogged || (slow && took > longestSlow ?? 0)
        longestSlow = slow ? max(took, longestSlow ?? 0) : nil
        return (startedAt, logs ? took : nil)
    }

    /// How long the reading in flight has been going, once, when that's worth
    /// logging. While readings go on being slow, only one that takes longer
    /// than any logged is.
    mutating func slowSoFar(at now: Uptime) -> Uptime? {
        guard let startedAt, !slowLogged, now >= startedAt + Self.slowAfter, now - startedAt > longestSlow ?? 0
        else { return nil }
        slowLogged = true
        return now - startedAt
    }
}
