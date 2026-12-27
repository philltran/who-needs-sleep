import Foundation

/// The lid-closed session in progress, journaled when it starts and again
/// whenever one of its fields changes, so a crash, a watchdog relaunch or a
/// quit and relaunch in the same boot carries its battery cap on
/// (ADR-0013).
public struct OpenSession: Sendable, Equatable, Codable {
    public var start: Date
    /// Out of desk mode at any reading so far.
    public var leftDeskMode: Bool
    /// The last switch from power to battery a reading showed, stamped at
    /// the last reading that showed AC (#50), which the battery cap counts
    /// from when it's later than the start.
    public var switchedToBattery: Date?
    /// Since when the Mac has been warm, for the hot bag. A relaunch keeps
    /// it only if its first reading is warm too.
    public var warmSince: Date?
    /// When this was last journaled. The journal is written only when a
    /// field changes, not at every reading, so the app may have run well
    /// past it; a session the app stopped during is taken to have stopped
    /// then, unless it journaled a disarm that isn't fail closed, which
    /// gives its true end.
    public var savedAt: Date
    /// What the app first armed for in the session; nil when unknown.
    public var armingReason: ArmingReason?
    public var batteryAtStart: Int?
    /// The latest battery reading in the session, so a session the app
    /// stopped during ends with the last reading at or before `savedAt`; nil
    /// while none has been read, and in a journal an earlier version wrote.
    public var batteryAtEnd: Int?
    public var peakThermal: ThermalLevel?
    /// Only a bound is known: `start` is the earliest the session can have
    /// started, after a journal couldn't be read. Its clocks resume from it,
    /// but it's never recorded, as nothing else true is known of it.
    public var startUnknown: Bool
    /// The disarmed stretch in effect, so a session the app stops during
    /// still gets its true record; nil while armed, and in a journal an
    /// earlier version wrote.
    public var disarm: OpenSessionDisarm?

    public init(
        start: Date, leftDeskMode: Bool, switchedToBattery: Date? = nil, warmSince: Date? = nil, savedAt: Date,
        armingReason: ArmingReason?, batteryAtStart: Int?, batteryAtEnd: Int? = nil, peakThermal: ThermalLevel?,
        startUnknown: Bool = false, disarm: OpenSessionDisarm? = nil
    ) {
        self.start = start
        self.leftDeskMode = leftDeskMode
        self.switchedToBattery = switchedToBattery
        self.warmSince = warmSince
        self.savedAt = savedAt
        self.armingReason = armingReason
        self.batteryAtStart = batteryAtStart
        self.batteryAtEnd = batteryAtEnd
        self.peakThermal = peakThermal
        self.startUnknown = startUnknown
        self.disarm = disarm
    }

    /// A start-unknown session, journaled so its bound survives later
    /// relaunches.
    static func unknown(earliestStart: Date) -> OpenSession {
        OpenSession(
            start: earliestStart, leftDeskMode: true, savedAt: earliestStart, armingReason: nil, batteryAtStart: nil,
            peakThermal: nil, startUnknown: true)
    }
}

/// The disarmed stretch of an open lid-closed session, journaled when it
/// starts, when its reason changes and when the Mac is seen sleeping in it.
public struct OpenSessionDisarm: Sendable, Equatable, Codable {
    /// The stretch as the session log records it: its reason, its rule when
    /// that's a safety rule, when it began and when the Mac was seen
    /// sleeping.
    public var stretch: SessionDisarm
    /// When the app took on its current reason, or first did for a safety
    /// latch's that a failure interrupted: the session's end, unless that
    /// reason is fail closed.
    public var since: Date
    /// The current reason is fail closed, which doesn't end the session, so
    /// its true end isn't known if the app stops during it.
    public var failClosed: Bool
    /// The session's latest battery reading at `since`, its battery at the
    /// end unless the reason is fail closed. Later readings don't move it;
    /// nil when none had been read, and in a journal an earlier version
    /// wrote.
    public var batteryAtSince: Int?

    public init(stretch: SessionDisarm, since: Date, failClosed: Bool, batteryAtSince: Int? = nil) {
        self.stretch = stretch
        self.since = since
        self.failClosed = failClosed
        self.batteryAtSince = batteryAtSince
    }

    /// How the session ended if the app stopped during this stretch: at
    /// `since`, with the stretch and the battery reading then; nil when
    /// that's unknown.
    var ending: (end: Date, disarm: SessionDisarm, batteryAtEnd: Int?)? {
        failClosed ? nil : (since, stretch, batteryAtSince)
    }
}

/// Where the open lid-closed session survives the app.
public protocol OpenSessionJournal: Sendable {
    /// The stored session, or nil when there is none.
    func read() throws(JournalError) -> OpenSession?
    func write(_ session: OpenSession) throws(JournalError)
    func clear() throws(JournalError)
}

/// What launch carries on from an earlier run's lid-closed session.
public enum ResumedSession: Sendable, Equatable {
    /// The journaled session, from this boot, a start-unknown one included;
    /// or, with none journaled, one that started when the arming journal
    /// says the app armed in this boot.
    case known(OpenSession)
    /// A journal couldn't be read, so the session counts as started at the
    /// earliest time it can have: the boot (fail closed). Its battery cap
    /// can only fire sooner than the real one. Journaled as start-unknown.
    case unknown(earliestStart: Date)
}

/// What launch makes of an earlier run's lid-closed session.
public struct SessionAtLaunch: Sendable, Equatable {
    /// The session that carries on; nil when none does.
    public var resumed: ResumedSession?
    /// A journaled session that doesn't carry on, from an earlier boot or
    /// found with the lid open, to clear, and to record unless its start is
    /// unknown: as ended when the app stopped, unless it journaled a disarm
    /// that isn't fail closed, which gives its true end.
    public var dropped: OpenSession?

    public init(resumed: ResumedSession? = nil, dropped: OpenSession? = nil) {
        self.resumed = resumed
        self.dropped = dropped
    }
}

extension OpenSessionJournal {
    /// What launch resumes, with the lid closed or not (nil when unknown,
    /// which counts as closed), and `armingJournal` as launch read it.
    /// - Nothing resumes with the lid open, or from a session that started
    ///   before `bootedAt`, since the restart ended it; either is dropped.
    /// - With no session journaled in this boot, an arming the arming
    ///   journal records in this boot resumes one from when the app armed,
    ///   or the session start journaled with it if that's earlier. That is
    ///   at or before the session's start, so its battery cap can only fire
    ///   sooner. It covers a session whose journal couldn't be written, and a
    ///   crash before the session's first reading. An arming that began with
    ///   the lid open makes the session longer than it was, which errs the
    ///   same way.
    /// - A journal that can't be read, either one, resumes a start-unknown
    ///   session from the boot, or, when the boot time can't be read either,
    ///   from the distant past, so the battery cap fires at the first reading
    ///   on battery. A session kept when the boot time can't be read errs the
    ///   same way.
    public func sessionAtLaunch(bootedAt: Date?, lidClosed: Bool?, armingJournal: LaunchJournal) -> SessionAtLaunch {
        let lidOpen = lidClosed == false
        let session: OpenSession?
        do {
            session = try read()
        } catch {
            return SessionAtLaunch(resumed: lidOpen ? nil : .unknown(earliestStart: bootedAt ?? .distantPast))
        }
        // From this boot, or kept when the boot time can't be read.
        let current = session.flatMap { session in bootedAt.map { session.start < $0 } == true ? nil : session }
        let resumed: ResumedSession? =
            if lidOpen {
                nil
            } else if let current {
                .known(current)
            } else {
                armingJournal.resumed(since: bootedAt)
            }
        return SessionAtLaunch(resumed: resumed, dropped: lidOpen || current == nil ? session : nil)
    }
}

extension LaunchJournal {
    /// The session an arming in this boot resumes, when no open session
    /// was journaled.
    fileprivate func resumed(since bootedAt: Date?) -> ResumedSession? {
        switch self {
        case .empty:
            return nil
        case .unreadable:
            return .unknown(earliestStart: bootedAt ?? .distantPast)
        case .found(let entry):
            if let bootedAt, entry.armedAt < bootedAt { return nil }
            // A start-unknown session's bound, as nothing else can start at
            // the boot instant or in the distant past: still start-unknown.
            if let sessionStart = entry.sessionStart, sessionStart == bootedAt || sessionStart == .distantPast {
                return .unknown(earliestStart: sessionStart)
            }
            let start = min(entry.armedAt, entry.sessionStart ?? entry.armedAt)
            // Nothing seen yet takes it out of desk mode; the first reading
            // after the relaunch does that.
            return .known(
                OpenSession(
                    start: start, leftDeskMode: false, savedAt: entry.armedAt, armingReason: entry.reason,
                    batteryAtStart: nil, peakThermal: nil))
        }
    }
}

/// The open session as a small JSON file, replaced atomically on each write.
public final class FileOpenSessionJournal: OpenSessionJournal {
    private let store: JSONFileStore<OpenSession>

    public convenience init(url: URL) {
        self.init(store: JSONFileStore(url: url))
    }

    private init(store: JSONFileStore<OpenSession>) {
        self.store = store
    }

    /// `~/Library/Application Support/who-needs-sleep/open-session.json`.
    public static func standard() -> FileOpenSessionJournal {
        FileOpenSessionJournal(store: .standard(named: "open-session.json"))
    }

    public func read() throws(JournalError) -> OpenSession? {
        try store.read()
    }

    public func write(_ session: OpenSession) throws(JournalError) {
        try store.write(session)
    }

    public func clear() throws(JournalError) {
        try store.clear()
    }
}
