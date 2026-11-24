import Foundation

/// The durable record that the app armed, written before the flag is set and
/// cleared once it is cleared. A journal found at launch means an earlier run
/// ended without disarming (ADR-0007).
public struct JournalEntry: Sendable, Equatable, Codable {
    public var armedAt: Date
    public var reason: ArmingReason
    /// When the arming should end on its own; nil while it lasts as long as
    /// its reason, as agent-armed does.
    public var expectedEnd: Date?
    /// The manual override that hasn't ended, even while a busy agent is the
    /// reason, so a relaunch after a crash can restore it.
    public var override: ManualOverride?
    /// The lid-closed session the app is armed in, if any, as the safety
    /// clocks had it. A re-arm after a fail-closed disarm mid-session has a
    /// later `armedAt` than the session's start, so a relaunch with no open
    /// session journaled resumes from the earlier of the two. Optional, so
    /// older files still read.
    public var sessionStart: Date?

    public init(
        armedAt: Date, reason: ArmingReason, expectedEnd: Date? = nil, override: ManualOverride? = nil,
        sessionStart: Date? = nil
    ) {
        self.armedAt = armedAt
        self.reason = reason
        self.expectedEnd = expectedEnd
        self.override = override
        self.sessionStart = sessionStart
    }
}

public protocol ArmingJournal: Sendable {
    /// The stored entry, or nil when there is none.
    func read() throws(JournalError) -> JournalEntry?
    func write(_ entry: JournalEntry) throws(JournalError)
    func clear() throws(JournalError)
}

public enum JournalError: Error, Equatable {
    case unreadable
    case unwritable
}

/// What launch found in the journal.
public enum LaunchJournal: Sendable, Equatable {
    case empty
    /// An earlier run ended without disarming.
    case found(JournalEntry)
    /// Something is there but can't be read; treated as stale.
    case unreadable
}

extension LaunchJournal {
    /// The journaled manual override, if it was chosen in this boot (since
    /// `bootedAt`) and still arms at `now`; launch resumes it. Nothing
    /// resumes when the boot time can't be read (fail closed).
    public func unexpiredOverride(at now: Date, bootedAt: Date?) -> ManualOverride? {
        guard case .found(let entry) = self, let override = entry.override, override.isActive(at: now),
            let bootedAt, let chosenAt = override.chosenAt, chosenAt >= bootedAt
        else { return nil }
        return override
    }
}

/// What launch does about a possibly leftover flag.
public enum LaunchAction: Sendable, Equatable {
    /// Arms through the normal path without clearing the flag first.
    case arm(ArmingReason, since: Date)
    /// Clears the flag unconditionally.
    case disarm(DisarmReason)
}

/// Launch-time cleanup (ADR-0007): with no valid arming reason right now,
/// disarm unconditionally; with one, re-arm through the normal path. The
/// flag's state isn't consulted.
public enum LaunchReconciliation {
    /// A re-arm keeps when the journaled arming began if it began in this
    /// boot (since `bootedAt`), so a relaunch shows one continuous arming.
    /// One from an earlier boot ended with the restart, so the re-arm starts
    /// now. When the boot time can't be read, the journaled time is kept: an
    /// earlier start can only make a resumed session's battery cap fire
    /// sooner (fail closed).
    public static func decide(
        journal: LaunchJournal, decision: Decision, bootedAt: Date? = nil, at now: Date
    ) -> LaunchAction {
        switch (decision, journal) {
        case (.armed(let reason), .found(let stale)):
            if let bootedAt, stale.armedAt < bootedAt {
                .arm(reason, since: now)
            } else {
                .arm(reason, since: stale.armedAt)
            }
        case (.armed(let reason), _):
            .arm(reason, since: now)
        case (.disarmed(.noBusyAgent), .found), (.disarmed(.noBusyAgent), .unreadable):
            .disarm(.recoveredAfterCrash)
        case (.disarmed(let reason), _):
            .disarm(reason)
        }
    }
}

extension ArmingJournal {
    /// Whether the journal says the app armed. One that can't be read counts,
    /// so callers err towards treating the flag as possibly set.
    public func recordsArming() -> Bool {
        do {
            return try read() != nil
        } catch {
            return true
        }
    }
}
