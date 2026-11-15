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

    public init(armedAt: Date, reason: ArmingReason, expectedEnd: Date? = nil) {
        self.armedAt = armedAt
        self.reason = reason
        self.expectedEnd = expectedEnd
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
    public static func decide(journal: LaunchJournal, decision: Decision, at now: Date) -> LaunchAction {
        switch (decision, journal) {
        case (.armed(let reason), .found(let stale)):
            .arm(reason, since: stale.armedAt)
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
