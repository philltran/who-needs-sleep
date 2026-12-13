/// Seconds of uptime from a clock that pauses while the Mac sleeps, so a wake
/// never looks like a missed heartbeat.
public typealias Uptime = Double

/// The watchdog's state machine (ADR-0003). It watches the app's heartbeat and
/// relaunches, kills or disarms; it holds no policy.
public struct Watchdog: Sendable {
    /// How often the app sends its heartbeat.
    public static let heartbeatInterval: Uptime = 10
    /// No heartbeat for this long while armed means the app hung. Two and a
    /// half intervals, so timer coalescing alone can't trip it. From an app
    /// that said it isn't armed, it's when the journal is first checked.
    public static let missedHeartbeat: Uptime = 25
    /// How long a killed app gets to be seen exiting. With no exit seen by
    /// then, it's relaunched regardless, since the journal can't tell a quit
    /// from a hang.
    public static let killWait: Uptime = 2
    /// How long a relaunched app, or an app the watchdog started without
    /// hearing, gets to heartbeat before the watchdog disarms. After a
    /// relaunch it runs from the first relaunch, retry or not.
    public static let grace: Uptime = 20
    /// How long after a relaunch, with no heartbeat, the relaunch is issued
    /// once more, inside the same grace (#76). LaunchServices can hand back
    /// the dying app instead of starting a new one. The start-up grace has no
    /// relaunch behind it, so it has no retry.
    public static let relaunchRetry: Uptime = 10
    /// How soon a failed disarm is tried again.
    public static let disarmRetry: Uptime = 1
    /// Relaunches allowed within `crashLoopWindow`. The next one due is a
    /// crash loop, so the watchdog disarms instead.
    public static let crashLoopLimit = 3
    public static let crashLoopWindow: Uptime = 5 * 60

    public enum Event: Sendable, Equatable {
        /// The app's heartbeat. `pid` comes from the connection, not the app.
        case heartbeat(armed: Bool, pid: Int32)
        /// The app's process ended. `journalFound` is whether the journal
        /// still says it armed (or can't be read).
        case appExited(pid: Int32, journalFound: Bool)
        /// The timer reached `nextDeadline`, or any other moment.
        case tick
        /// The last disarm couldn't clear the flag.
        case disarmFailed
        /// The answer to `checkJournal`: whether the journal says the app
        /// armed (or can't be read).
        case journalChecked(journalFound: Bool)
    }

    /// What the watchdog made of a heartbeat.
    public enum Hearing: Sendable, Equatable {
        /// It tracks the app that sent it.
        case heard
        /// It isn't tracking the app that sent it: a late heartbeat from an
        /// exited app or one being killed, or another app while an armed one
        /// is watched. A new app with a reused pid lands here too (#71).
        case dropped
    }

    public enum Action: Sendable, Equatable {
        /// SIGKILL the hung app.
        case kill(pid: Int32)
        /// Open the app. `retry` says it's the grace's second relaunch, issued
        /// because the first brought no heartbeat (#76), for the log.
        case relaunch(retry: Bool)
        /// Clear the lid-sleep flag, unconditionally (ADR-0007), for `cause`.
        case disarm(DisarmCause)
        /// Read the journal and answer with `journalChecked`.
        case checkJournal
    }

    /// Why the watchdog disarmed, so the log can tell its disarms apart (#75).
    public enum DisarmCause: Sendable, Equatable, CaseIterable {
        /// No heartbeat within the grace after a relaunch.
        case relaunchGrace
        /// A 4th relaunch was due within 5 minutes.
        case crashLoop
        /// The watchdog started, found the journal saying the app armed, and
        /// heard no heartbeat within the grace. Nothing was relaunched.
        case startUpGrace
        /// The retry of a disarm that couldn't clear the flag.
        case disarmRetry
    }

    private enum State: Sendable {
        case idle
        case watching(lastHeartbeat: Uptime)
        /// The app said it isn't armed. It heartbeats armed or not, so
        /// silence means it hung. That's a hang to act on only if the
        /// journal says it armed (or can't be read): the journal is written
        /// before the flag, so the app may have armed unheard.
        case heardDisarmed(lastHeartbeat: Uptime)
        /// The app went silent after saying it isn't armed, and the journal
        /// didn't say it armed. It's checked again every heartbeat interval
        /// until the app is heard.
        case checkingJournal(since: Uptime)
        /// The hung app was killed. Its exit is read like any other: it's
        /// relaunched if the journal says it armed (or can't be read), and
        /// not if it's cleared. With no exit seen, it's relaunched after the
        /// kill wait regardless.
        case killing(pid: Int32, since: Uptime)
        /// Waiting for a heartbeat before disarming, `since` the first
        /// relaunch (or the watchdog's start).
        case grace(since: Uptime, retry: GraceRetry)
        case retryingDisarm(since: Uptime)
    }

    /// Whether a grace has its relaunch retry still to come (#76).
    private enum GraceRetry: Sendable {
        /// After a relaunch, until the retry is issued or the app is heard.
        case due
        /// The retry was issued; the grace runs on to its end.
        case spent
        /// The start-up grace: nothing was relaunched, so nothing is retried.
        case never
    }

    private var state = State.idle
    /// The app's process, from its latest heartbeat, armed or not; an armed
    /// one keeps it until it exits. Nil after a relaunch or crash loop until
    /// the app is heard again, so nothing is relaunched until then. The
    /// adapter watches this process for its exit.
    public private(set) var appPID: Int32?
    /// The process whose exit was handled last, and when. A heartbeat takes
    /// one more queue hop than an exit, so its last one can arrive after the
    /// exit; that heartbeat is dropped. Only for a heartbeat interval, so a
    /// reused pid is heard after that. Forgotten once a heartbeat is heard.
    private var exited: (pid: Int32, at: Uptime)?
    /// When recent relaunches happened, for spotting a crash loop.
    private var relaunches: [Uptime] = []

    /// `journalFound` is whether the journal says the app armed (or can't be
    /// read): the app may be armed without the watchdog having heard, so it
    /// gets the grace before the watchdog disarms.
    public init(journalFound: Bool, at now: Uptime) {
        if journalFound { state = .grace(since: now, retry: .never) }
    }

    /// When a tick next has something to do; nil while there's nothing to
    /// time.
    public var nextDeadline: Uptime? {
        switch state {
        case .idle: nil
        case .watching(let last), .heardDisarmed(let last): last + Self.missedHeartbeat
        case .checkingJournal(let since): since + Self.heartbeatInterval
        case .killing(_, let since): since + Self.killWait
        case .grace(let since, .due): since + Self.relaunchRetry
        case .grace(let since, _): since + Self.grace
        case .retryingDisarm(let since): since + Self.disarmRetry
        }
    }

    public mutating func handle(_ event: Event, at now: Uptime) -> [Action] {
        switch (event, state) {
        case (.heartbeat(let armed, let pid), _):
            _ = hear(armed: armed, pid: pid, at: now)
            return []
        case (.appExited(let pid, let journalFound), _):
            guard pid == appPID else { return [] }
            exited = (pid, now)
            appPID = nil
            state = .idle
            // A cleared journal means the app disarmed before it went, whatever
            // its last heartbeat said; one left behind means it may be armed.
            // That holds for an app being killed too, whether the kill found
            // it gone or SIGKILL landed: only the journal tells a quit from a
            // crash or hang.
            return journalFound ? relaunch(at: now) : []
        case (.tick, _):
            return tick(at: now)
        case (.disarmFailed, _):
            state = .retryingDisarm(since: now)
            return []
        case (.journalChecked(let journalFound), .checkingJournal):
            // Silent and armed (or unknowable) is a hang, the same as while
            // watching. Not armed, a hung app is harmless.
            guard journalFound, let pid = appPID else { return [] }
            state = .killing(pid: pid, since: now)
            return [.kill(pid: pid)]
        case (.journalChecked, _):
            // Only a check the silence asked for counts.
            return []
        }
    }

    /// The app's heartbeat, as `handle(.heartbeat)`, saying whether it was
    /// heard or dropped. A heartbeat never leads to an action.
    public mutating func hear(armed: Bool, pid: Int32, at now: Uptime) -> Hearing {
        // Sent before an exit that's already been handled.
        if isLate(pid, at: now) { return .dropped }
        switch state {
        case .killing(let killed, _) where pid == killed:
            // Too late: it's being killed.
            return .dropped
        case .watching where pid != appPID:
            // The armed app keeps the watch until it exits or is killed for
            // missing its own heartbeat (fail closed). A kill that finds it
            // gone counts as its exit.
            return .dropped
        default:
            break
        }
        exited = nil
        appPID = pid
        state = armed ? .watching(lastHeartbeat: now) : .heardDisarmed(lastHeartbeat: now)
        return .heard
    }

    /// The reply to a heartbeat: whether the watchdog could disarm, said only
    /// to an app it heard. A dropped heartbeat is answered "can't disarm" so
    /// an app the watchdog isn't tracking doesn't arm (fail closed, #71).
    public static func reply(to hearing: Hearing, canDisarm: Bool) -> Bool {
        hearing == .heard && canDisarm
    }

    private mutating func tick(at now: Uptime) -> [Action] {
        guard let deadline = nextDeadline, now >= deadline else { return [] }
        switch state {
        case .idle:
            return []
        case .watching:
            guard let pid = appPID else { return relaunch(at: now) }
            state = .killing(pid: pid, since: now)
            return [.kill(pid: pid)]
        case .heardDisarmed, .checkingJournal:
            state = .checkingJournal(since: now)
            return [.checkJournal]
        case .killing(let pid, _):
            // Relaunched without the exit seen; the killed app's last
            // heartbeat may still come.
            exited = (pid, now)
            return relaunch(at: now)
        case .grace(let since, .due) where now < since + Self.grace:
            // Relaunched once more inside the same grace, which still ends
            // 20 s after the first relaunch. Part of the same recovery, so
            // it isn't counted toward the crash loop.
            state = .grace(since: since, retry: .spent)
            return [.relaunch(retry: true)]
        case .grace(_, .never):
            state = .idle
            return [.disarm(.startUpGrace)]
        case .grace:
            state = .idle
            return [.disarm(.relaunchGrace)]
        case .retryingDisarm:
            state = .idle
            return [.disarm(.disarmRetry)]
        }
    }

    /// Whether a heartbeat from `pid` was sent before its exit was handled.
    private func isLate(_ pid: Int32, at now: Uptime) -> Bool {
        guard let exited else { return false }
        return pid == exited.pid && now < exited.at + Self.heartbeatInterval
    }

    private mutating func relaunch(at now: Uptime) -> [Action] {
        appPID = nil
        relaunches.removeAll { now - $0 >= Self.crashLoopWindow }
        guard relaunches.count < Self.crashLoopLimit else {
            state = .idle
            return [.disarm(.crashLoop)]
        }
        relaunches.append(now)
        state = .grace(since: now, retry: .due)
        return [.relaunch(retry: false)]
    }
}
