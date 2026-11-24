import Foundation
import os

/// One lid-closed session as the session log keeps it.
public struct LidClosedSession: Sendable, Equatable, Codable {
    public var start: Date
    /// When a disarm that isn't fail closed ended it, or when a reading
    /// showed the lid open. For a session dropped at launch, its open
    /// session's last journaling.
    public var end: Date
    /// What the app first armed for in the session; nil when unknown.
    public var armingReason: ArmingReason?
    /// The disarm in effect when the session ended; nil when the lid opened
    /// while the app was armed.
    public var disarm: SessionDisarm?
    /// The battery's charge at the session's first and last readable
    /// reading; nil when none could be read.
    public var batteryAtStart: Int?
    public var batteryAtEnd: Int?
    /// The hottest thermal state read during the session; nil when none
    /// could be read.
    public var peakThermal: ThermalLevel?
    /// Network gaps and switches, oldest first; of more than 100, the
    /// session log keeps the first 10 and the last 90. Hotspot failover
    /// (#17, #18) adds them; empty until then.
    public var networkEvents: [NetworkEvent]
    /// How many network events the session log didn't keep, between the
    /// first 10 and the last 90; 0 when it kept them all.
    public var networkEventsDropped: Int
    /// In desk mode throughout, so it gets no lid-open summary.
    public var deskMode: Bool

    public init(
        start: Date, end: Date, armingReason: ArmingReason?, disarm: SessionDisarm?, batteryAtStart: Int?,
        batteryAtEnd: Int?, peakThermal: ThermalLevel?, networkEvents: [NetworkEvent] = [],
        networkEventsDropped: Int = 0, deskMode: Bool
    ) {
        self.start = start
        self.end = end
        self.armingReason = armingReason
        self.disarm = disarm
        self.batteryAtStart = batteryAtStart
        self.batteryAtEnd = batteryAtEnd
        self.peakThermal = peakThermal
        self.networkEvents = networkEvents
        self.networkEventsDropped = networkEventsDropped
        self.deskMode = deskMode
    }

    /// Percentage points used; negative when it charged. Nil when either end
    /// couldn't be read.
    public var batteryUsed: Int? {
        guard let batteryAtStart, let batteryAtEnd else { return nil }
        return batteryAtStart - batteryAtEnd
    }

    private enum CodingKeys: String, CodingKey {
        case start, end, armingReason, disarm, batteryAtStart, batteryAtEnd, peakThermal, networkEvents,
            networkEventsDropped, deskMode
    }

    /// A session an earlier version recorded has no `networkEventsDropped`,
    /// and reads as having dropped none, as does a count below 0.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(Date.self, forKey: .start)
        end = try container.decode(Date.self, forKey: .end)
        armingReason = try container.decodeIfPresent(ArmingReason.self, forKey: .armingReason)
        disarm = try container.decodeIfPresent(SessionDisarm.self, forKey: .disarm)
        batteryAtStart = try container.decodeIfPresent(Int.self, forKey: .batteryAtStart)
        batteryAtEnd = try container.decodeIfPresent(Int.self, forKey: .batteryAtEnd)
        peakThermal = try container.decodeIfPresent(ThermalLevel.self, forKey: .peakThermal)
        networkEvents = try container.decode([NetworkEvent].self, forKey: .networkEvents)
        let dropped = try container.decodeIfPresent(Int.self, forKey: .networkEventsDropped) ?? 0
        networkEventsDropped = max(0, dropped)
        deskMode = try container.decode(Bool.self, forKey: .deskMode)
    }
}

/// Why the app was disarmed when a lid-closed session ended, and since when.
public struct SessionDisarm: Sendable, Equatable, Codable {
    /// The disarm reason in the menu's words; a safety rule's own text.
    public var reason: String
    /// The safety rule that disarmed the app, if one did.
    public var rule: SafetyRule?
    /// When the app first disarmed in this disarmed stretch; a later change
    /// of reason doesn't move it.
    public var at: Date
    /// The first time macOS was seen going to sleep after the disarm; nil
    /// when no sleep was seen.
    public var sleptAt: Date?
    /// The app stopped (a crash, a quit or a restart) during the session,
    /// and `at` is the last time it was known to be running.
    public var appStopped: Bool

    public init(_ reason: DisarmReason, at: Date, sleptAt: Date? = nil) {
        switch reason {
        case .safetyRule(let rule), .latched(let rule):
            self.init(reason: rule.description, rule: rule, at: at, sleptAt: sleptAt)
        case .noBusyAgent, .overrideExpired, .userDisarmed, .agentsUnreadable, .keepAwakeRequestFailed,
            .lidGuardFailed, .lidGuardUnavailable, .journalUnwritable, .guardCannotConfirm, .watchdogUnhealthy, .quit,
            .recoveredAfterCrash, .powerUnreadable, .thermalUnreadable, .safetySettingsUnreadable,
            .safetyLatchUnreadable:
            self.init(reason: reason.description, rule: nil, at: at, sleptAt: sleptAt)
        }
    }

    private init(reason: String, rule: SafetyRule?, at: Date, sleptAt: Date?, appStopped: Bool = false) {
        self.reason = reason
        self.rule = rule
        self.at = at
        self.sleptAt = sleptAt
        self.appStopped = appStopped
    }

    /// The app stopped (a crash, a quit or a restart) during the session,
    /// after `at`, its open session's last journaling.
    public static func appStopped(at: Date) -> SessionDisarm {
        SessionDisarm(reason: "the app stopped during the session", rule: nil, at: at, sleptAt: nil, appStopped: true)
    }

    /// Takes on a new reason within the same disarmed stretch, keeping when
    /// it began and when the Mac slept.
    func withReason(_ reason: DisarmReason) -> SessionDisarm {
        SessionDisarm(reason, at: at, sleptAt: sleptAt)
    }
}

/// A network gap or switch during a lid-closed session.
public struct NetworkEvent: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Equatable, Codable {
        case wentOffline, cameBackOnline, joinedHotspot, switchedBack
    }

    public var kind: Kind
    public var at: Date

    public init(kind: Kind, at: Date) {
        self.kind = kind
        self.at = at
    }
}

/// Where finished lid-closed sessions are kept, for the lid-open summary, the
/// History window and `wns log`.
public protocol SessionLog: Sendable {
    /// The kept sessions, oldest first.
    func read() throws(JournalError) -> [LidClosedSession]
    /// Adds a finished session as `recording(_:resumed:)` says, to the kept
    /// sessions read through `recordedAgain` first, so a log an earlier
    /// version wrote heals. False when it's declined.
    @discardableResult
    func record(_ session: LidClosedSession, resumed: Bool) throws(JournalError) -> Bool
}

extension [LidClosedSession] {
    /// The log with `session` recorded: added, dropping the oldest beyond
    /// the last 50. One with the same start as any kept session replaces it
    /// where it is, even once a later session was recorded: the same session
    /// recorded again, with when the Mac slept, or a record of the app
    /// having stopped replaced by a session a relaunch resumed from its
    /// open-session journal, still there. So a log whose starts
    /// are unique keeps them unique; `recordedAgain` makes them so in one an
    /// earlier version wrote. Nil when it's declined: a complete record, one
    /// that isn't of the app having stopped, is replaced only by the same
    /// run's re-record of it, with when the Mac slept. So neither a record
    /// of the app having stopped nor one of a session `resumed` at launch,
    /// or dropped there, from its open-session journal replaces it: that
    /// session had ended, so the journal was stale. Either still replaces a
    /// record of the app having stopped.
    /// Of more than 100 network events, the session keeps its first 10 and
    /// last 90, adding how many it dropped to `networkEventsDropped`; one
    /// already capped is kept as it is.
    public func recording(_ session: LidClosedSession, resumed: Bool = false) -> [LidClosedSession]? {
        var session = session
        let events = session.networkEvents
        let dropped = events.count - FileSessionLog.retainedNetworkEvents
        if dropped > 0 {
            let head = FileSessionLog.retainedNetworkEventsFirst
            let tail = FileSessionLog.retainedNetworkEvents - head
            session.networkEvents = [NetworkEvent](events.prefix(head) + events.suffix(tail))
            session.networkEventsDropped += dropped
        }
        var sessions = self
        if let index = sessions.firstIndex(where: { $0.start == session.start }) {
            if session.disarm?.appStopped == true || resumed, sessions[index].disarm?.appStopped != true { return nil }
            sessions[index] = session
            return sessions
        }
        sessions.append(session)
        return Array(sessions.suffix(FileSessionLog.retained))
    }

    /// The log as if its sessions were recorded again, oldest first, so a
    /// log an earlier version wrote with a start repeated has each start
    /// once, and every session its network events capped. Recording, the
    /// History read and the launch menu line all read the log through it.
    public var recordedAgain: [LidClosedSession] {
        reduce(into: []) { sessions, session in
            if let recorded = sessions.recording(session, resumed: false) { sessions = recorded }
        }
    }
}

/// The session log as a JSON file of the last 50 sessions, replaced
/// atomically on each record.
public final class FileSessionLog: SessionLog {
    public static let retained = 50
    /// A session's network events kept: of more, the first
    /// `retainedNetworkEventsFirst` and the last of them. It bounds the
    /// `log` answer (`docs/cli.md`).
    public static let retainedNetworkEvents = 100
    /// Of a session's network events kept, how many are its first; the
    /// rest are its last.
    public static let retainedNetworkEventsFirst = 10
    private nonisolated static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "sessions")

    private let store: JSONFileStore<[LidClosedSession]>

    public var url: URL { store.url }

    public convenience init(url: URL) {
        self.init(store: JSONFileStore(url: url))
    }

    private init(store: JSONFileStore<[LidClosedSession]>) {
        self.store = store
    }

    /// `~/Library/Application Support/who-needs-sleep/session-log.json`.
    public static func standard() -> FileSessionLog {
        FileSessionLog(store: .standard(named: "session-log.json"))
    }

    public func read() throws(JournalError) -> [LidClosedSession] {
        try store.read() ?? []
    }

    /// A log that can't be read is replaced by a new one: it's a record for
    /// the user, and no safety decision reads it.
    @discardableResult
    public func record(_ session: LidClosedSession, resumed: Bool) throws(JournalError) -> Bool {
        let sessions: [LidClosedSession]
        do {
            sessions = try read()
        } catch {
            Self.logger.error("couldn't read the session log; starting a new one")
            sessions = []
        }
        let kept = sessions.recordedAgain
        guard let recorded = kept.recording(session, resumed: resumed) else {
            // Still heals a log an earlier version wrote; a declined record
            // stays declined whether or not that's written.
            if kept != sessions {
                do {
                    try store.write(kept)
                } catch {
                    Self.logger.error("couldn't write the healed session log; keeping the old one")
                }
            }
            return false
        }
        try store.write(recorded)
        return true
    }
}
