import Foundation

/// Where the polling gets its readings of the running processes and their
/// keep-awake requests.
@MainActor
public protocol SnapshotReader: AnyObject {
    /// Starts a reading and returns at once. `onFinish` gets the snapshot, or
    /// nil when it couldn't be read, and when the reading finished
    /// (`UptimeClock` seconds); it's never called for one that never returns.
    func start(onFinish: @escaping @MainActor @Sendable (SystemSnapshot?, Uptime) -> Void)
}

/// What the polling asks of the app.
@MainActor
public protocol AgentPollingApp: AnyObject {
    /// Read the settings again, before each decision, so they take effect
    /// without relaunching (#19).
    func readSettings()
    /// The first reading since launch has completed: ask the watchdog, which
    /// sends the first heartbeat, and then call `launch(watchdog:)`. Called
    /// once.
    func firstReadingCompleted()
    /// A decision was made: show it.
    func publish()
    /// A slow reading, or the limit passing.
    func record(_ event: LogEvent)
}

/// Polls the running processes and drives the arming path from them.
///
/// macOS can stall a reading for good, so nothing waits for one (#92,
/// ADR-0009). At most one is in flight. While it is, each poll decides again
/// on the last answer about which agents are busy, with the settings and
/// safety readings as they are now, so everything but agent activity stays
/// live. The old reading itself isn't evaluated again: that would restart
/// hold-offs, or run them down, on old evidence.
///
/// The last answer counts for `readingLimit`. After that agent activity is
/// unreadable, as when a reading fails, until a new reading is used. One that
/// was stalled past the limit isn't: it may describe the Mac as it was minutes
/// ago, so another starts at once and decides.
///
/// Until the launch pass, which waits for the watchdog, readings are only
/// read, and the launch pass decides on them.
@MainActor
public final class AgentPolling {
    /// How often the app calls `poll()`: "arms within a few seconds" of an
    /// agent getting busy.
    public nonisolated static let interval: Duration = .seconds(2)
    /// How long the last answer counts once its reading has completed, while
    /// later ones don't finish. In uptime, so time asleep doesn't count. As
    /// long as `WatchdogMonitor.readingLimit`, and for the same reason: a
    /// brief macOS stall mustn't put a lid-closed Mac to sleep.
    public nonisolated static let readingLimit: Uptime = 2 * 60

    private let arming: AgentArming
    private let reader: any SnapshotReader
    private weak var app: (any AgentPollingApp)?
    private let uptime: () -> Uptime
    private let date: () -> Date

    private var slot = ReadingSlot()
    /// When a reading last completed, used or dropped; nil before the first.
    private var completedAt: Uptime?
    /// The limit has passed, and no reading has been used since.
    private var limitPassed = false
    private var launched = false
    private var stopped = false

    /// `uptime` and `date` are the clocks, replaced in tests.
    public init(
        arming: AgentArming, reader: any SnapshotReader, app: any AgentPollingApp,
        uptime: @escaping () -> Uptime = UptimeClock.now, date: @escaping () -> Date = { Date() }
    ) {
        self.arming = arming
        self.reader = reader
        self.app = app
        self.uptime = uptime
        self.date = date
    }

    /// Starts a reading, or, while one is still in flight, decides without it.
    public func poll() {
        guard !stopped, !startReading(), let startedAt = slot.startedAt else { return }
        let now = uptime()
        if let sofar = slot.slowSoFar(at: now) { app?.record(.agentReadSlow(after: sofar)) }
        app?.readSettings()
        if isStalledPastLimit(startedAt: startedAt, at: now) { passLimit() }
        decideWithoutReading(at: now)
    }

    /// The launch pass, once the app has the watchdog's health. It goes by the
    /// agent activity read by then, hold-offs included, within the limit.
    /// Before the first reading it does nothing.
    public func launch(watchdog: WatchdogHealth) {
        guard !stopped, !launched, completedAt != nil else { return }
        if isPastLimit(at: uptime()) { passLimit() }
        launched = true
        arming.launch(watchdog: watchdog, at: date())
    }

    /// The app is quitting: no reading starts from now on, and one that
    /// finishes changes nothing.
    public func stop() {
        stopped = true
    }

    /// False while a reading is in flight.
    private func startReading() -> Bool {
        guard slot.start(at: uptime()) else { return false }
        reader.start { [weak self] snapshot, finishedAt in self?.readingFinished(snapshot, at: finishedAt) }
        return true
    }

    private func readingFinished(_ snapshot: SystemSnapshot?, at finishedAt: Uptime) {
        guard !stopped, let reading = slot.finish(at: finishedAt) else { return }
        let now = uptime()
        let tooLate = isStalledPastLimit(startedAt: reading.startedAt, at: now)
        if tooLate { passLimit() }
        if let took = reading.slowTook { app?.record(.agentReadFinished(after: took)) }
        let isFirst = completedAt == nil
        completedAt = finishedAt
        app?.readSettings()
        if tooLate {
            decideWithoutReading(at: now)
            _ = startReading()
            return
        }
        limitPassed = false
        guard launched else {
            arming.readAgents(from: snapshot, at: date())
            if isFirst { app?.firstReadingCompleted() }
            return
        }
        arming.update(with: snapshot, at: date())
        app?.publish()
    }

    /// Before the launch pass there's nothing to decide.
    private func decideWithoutReading(at now: Uptime) {
        guard launched else { return }
        if limitPassed {
            arming.update(with: nil, at: date())
        } else if isPastLimit(at: now) {
            // The last answer is too old to arm on, and the reading in flight
            // isn't stalled yet, so only the safety rules are looked after.
            arming.recheckPolicy(at: date())
        } else {
            arming.updateWithoutReading(at: date())
        }
        app?.publish()
    }

    /// False before the first reading since launch, which is waited for
    /// however long it takes.
    private func isPastLimit(at now: Uptime) -> Bool {
        guard let completedAt else { return false }
        return now - completedAt >= Self.readingLimit
    }

    /// Whether the reading started at `startedAt` is stalled and the limit has
    /// passed. One that isn't slow isn't stalled, however long ago the last
    /// one completed: macOS can stretch the app's timer while it's disarmed.
    private func isStalledPastLimit(startedAt: Uptime, at now: Uptime) -> Bool {
        isPastLimit(at: now) && now - startedAt >= ReadingSlot.slowAfter
    }

    private func passLimit() {
        guard !limitPassed else { return }
        limitPassed = true
        // For the launch pass; after it, the decision that follows does this.
        if !launched { arming.readAgents(from: nil, at: date()) }
        app?.record(.agentReadLimitPassed)
    }
}
