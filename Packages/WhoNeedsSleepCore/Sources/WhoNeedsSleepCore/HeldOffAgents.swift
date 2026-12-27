import Foundation

/// Why a process the user's disarm held off was released (#80).
public enum HeldOffRelease: String, Sendable, Equatable {
    /// A reading showed it no longer busy.
    case idle
    /// A reading no longer listed it.
    case exited
    /// A reading showed the lid open after one showed it closed or unknown.
    case lidOpened
    /// The user chose "Allow Agents Again".
    case allowedAgain
}

/// What the app logs about the processes a manual disarm holds off: the
/// disarm with the processes it holds off, and each release with its cause.
public enum HeldOffEvent: Sendable, Equatable, CustomStringConvertible {
    /// The user's disarm, holding off the watched processes busy at its
    /// reading.
    case disarmed(holdingOff: [BusyAgent])
    /// The user's disarm, when agent activity couldn't be read, so the next
    /// reading that can says what's held off.
    case disarmedAwaitingReading
    /// What that next reading held off.
    case heldOffAtFirstReading([BusyAgent])
    case released(BusyAgent, because: HeldOffRelease)

    public var description: String {
        switch self {
        case .disarmed(let held) where held.isEmpty:
            "disarm chosen; no watched agent is busy to hold off"
        case .disarmed(let held):
            "disarm chosen; holding off \(held.map(\.logName).joined(separator: ", "))"
        case .disarmedAwaitingReading:
            "disarm chosen; agent activity can't be read, so the next reading that can says what's held off"
        case .heldOffAtFirstReading(let held) where held.isEmpty:
            "no watched agent busy to hold off at the first reading since the disarm"
        case .heldOffAtFirstReading(let held):
            "holding off \(held.map(\.logName).joined(separator: ", ")), busy at the first reading since the disarm"
        case .released(let agent, let cause):
            "no longer holding off \(agent.logName): \(cause.spoken)"
        }
    }
}

extension HeldOffRelease {
    var spoken: String {
        switch self {
        case .idle: "it's idle"
        case .exited: "it exited"
        case .lidOpened: "the lid opened"
        case .allowedAgain: "you chose Allow Agents Again"
        }
    }
}

extension BusyAgent {
    /// "Claude Code (48962)".
    var logName: String { "\(name) (\(pid))" }
}

/// The user's disarm and the watched processes it holds off (#80, ADR-0010):
/// those busy at the disarm's reading, each released once a reading shows it
/// idle or gone, and all of them once a reading shows the lid open after one
/// showed it closed or unknown, or the user chooses "Allow Agents Again".
/// Nothing else releases them: not the lid closing, and not time. While a
/// T3 Code process is held off, it covers the watched agents running under it
/// (#90): they have no hold here, as Policy works the cover out from `held`
/// and each reading. In memory only, as a disarm clears the arming journal.
struct HeldOffAgents: Sendable, Equatable {
    /// The processes still held off.
    private(set) var held: [BusyAgent] = []
    /// No agent activity had been read when the user disarmed, so the next
    /// reading that can read it records what's held off.
    private(set) var awaitingReading: Bool
    /// A reading since the disarm, its own included, showed the lid closed
    /// or unknown, so the next one showing it open releases every process.
    private var lidSeenClosed = false
    /// The app has armed since the disarm, so once nothing is held off, the
    /// disarm is no longer the reason.
    var armedSince = false

    /// Holds off `busy`, the busy processes at the disarm's reading, or nil
    /// when that reading couldn't read agent activity.
    init(holdingOff busy: [BusyAgent]?) {
        held = busy ?? []
        awaitingReading = busy == nil
    }

    /// The disarm as Policy sees it: nil once the app has armed since and
    /// nothing is held off, so its reason no longer applies.
    var userDisarm: UserDisarm? {
        armedSince && held.isEmpty && !awaitingReading ? nil : UserDisarm(holdingOff: held, armedSince: armedSince)
    }

    /// The disarm's own log entry.
    var disarmEvent: HeldOffEvent {
        awaitingReading ? .disarmedAwaitingReading : .disarmed(holdingOff: held)
    }

    /// A reading that could read agent activity: records the held processes
    /// if the disarm had none to go on, and otherwise releases each held one
    /// that's idle or gone.
    mutating func read(busy: [BusyAgent], processes: [ProcessRecord]) -> [HeldOffEvent] {
        if awaitingReading {
            awaitingReading = false
            held = busy
            return [.heldOffAtFirstReading(busy)]
        }
        var events: [HeldOffEvent] = []
        held.removeAll { agent in
            guard !busy.contains(where: { $0.isSameProcess(as: agent) }) else { return false }
            let running = processes.contains { $0.pid == agent.pid && $0.startTime == agent.startTime }
            events.append(.released(agent, because: running ? .idle : .exited))
            return true
        }
        return events
    }

    /// Releases each held process whose agent is no longer watched, by name,
    /// when there's no new reading to do it (#92). As at a reading, that's
    /// because it no longer reads busy.
    mutating func releaseUnwatched(watching names: Set<String>) -> [HeldOffEvent] {
        let unwatched = held.filter { !names.contains($0.name) }
        held.removeAll { !names.contains($0.name) }
        return unwatched.map { .released($0, because: .idle) }
    }

    /// A safety reading of the lid, nil when it can't be read, which counts
    /// as closed.
    mutating func lid(closed: Bool?) -> [HeldOffEvent] {
        guard closed == false else {
            lidSeenClosed = true
            return []
        }
        guard lidSeenClosed else { return [] }
        lidSeenClosed = false
        return releaseAll(because: .lidOpened)
    }

    /// Releases every held process. One still awaiting the reading that
    /// says what's held off holds nothing off once it comes.
    mutating func releaseAll(because cause: HeldOffRelease) -> [HeldOffEvent] {
        defer {
            held = []
            awaitingReading = false
        }
        return held.map { .released($0, because: cause) }
    }
}
