import Foundation

/// A watched agent that is busy right now.
public struct BusyAgent: Sendable, Equatable {
    public var name: String
    public var pid: Int32
    /// Together with `pid`, identifies the process across readings: a reused
    /// pid has a later start time.
    public var startTime: Date
    /// The busy agents that can cover the agents they run
    /// (`RequestSignature.coversAgentsItRuns`), such as T3 Code, that this
    /// process was running under at the same reading, however far down. While
    /// the user's disarm holds one of them off, it covers this agent (#90).
    public var runBy: [BusyAgent]

    public init(name: String, pid: Int32, startTime: Date, runBy: [BusyAgent] = []) {
        self.name = name
        self.pid = pid
        self.startTime = startTime
        self.runBy = runBy
    }

    /// Whether `other` is the same process, by pid and start time.
    public func isSameProcess(as other: BusyAgent) -> Bool {
        pid == other.pid && startTime == other.startTime
    }
}

/// A process other than the app holding a keep-awake request, for the menu's
/// "Also keeping the Mac awake".
public struct KeepAwakeHolder: Sendable, Equatable, CustomStringConvertible {
    public var pid: Int32
    /// The executable's name, the watched agent's name when it's the agent
    /// itself, or "process <pid>" when it isn't in the process list.
    public var name: String
    /// The watched agent that launched it, if one did.
    public var agent: String?

    public init(pid: Int32, name: String, agent: String? = nil) {
        self.pid = pid
        self.name = name
        self.agent = agent
    }

    /// "caffeinate (Claude Code)".
    public var description: String {
        agent.map { "\(name) (\($0))" } ?? name
    }
}

/// Turns system snapshots into the set of busy watched agents (ADR-0009).
///
/// Stateful only to apply each agent's hold-off: it remembers when each agent
/// process last showed a keep-awake request or a tool command, and each
/// Codex app-server's last reaped-children time.
public struct AgentDetector: Sendable {
    public var watched: [WatchedAgent]
    private var lastActive: [ProcessID: Date] = [:]
    private var lastReaped: [ProcessID: UInt64] = [:]

    public init(watched: [WatchedAgent]) {
        self.watched = watched
    }

    public mutating func busyAgents(in snapshot: SystemSnapshot, at now: Date) -> [BusyAgent] {
        let tree = ProcessTree(snapshot.processes)
        var busy: [BusyAgent] = []
        // The busy agents that can cover the agents they run.
        var covering: [BusyAgent] = []
        var stillRunning: [ProcessID: Date] = [:]
        var reaped: [ProcessID: UInt64] = [:]
        for agent in watched {
            for process in snapshot.processes where agent.process.matches(process) {
                let id = ProcessID(process)
                let holders = requestHolders(agent.requestSignature, agentPID: process.pid, in: tree)
                let holdsRequest = snapshot.assertions.contains { $0.isKeepAwakeRequest && holders.contains($0.pid) }
                // Called ahead of the short-circuiting checks so every host's
                // reading is kept as the next baseline.
                let finishedCommand = finishedToolCommand(
                    agent.commandSignature, agentPID: process.pid, in: tree, readings: &reaped)
                let active =
                    holdsRequest || finishedCommand
                    || runsToolCommand(agent.commandSignature, agentPID: process.pid, in: tree)
                if active {
                    stillRunning[id] = now
                } else if let last = lastActive[id] {
                    stillRunning[id] = last
                }
                // The hold-off only starts once activity stops.
                let holdingOff = !active && lastActive[id].map { now.timeIntervalSince($0) < agent.holdOff } == true
                if active || holdingOff {
                    let found = BusyAgent(name: agent.name, pid: process.pid, startTime: process.startTime)
                    busy.append(found)
                    if agent.requestSignature?.coversAgentsItRuns == true { covering.append(found) }
                }
            }
        }
        for runner in covering {
            let below = Set(tree.descendants(of: runner.pid))
            for index in busy.indices where below.contains(busy[index].pid) {
                busy[index].runBy.append(runner)
            }
        }
        // Agents and hosts that have exited are forgotten, so a reused pid
        // starts fresh.
        lastActive = stillRunning
        lastReaped = reaped
        return busy
    }

    /// Every process holding a keep-awake request except `ownPID`, once
    /// each, sorted by name. Watched agents' requests are included.
    public func otherKeepAwakeRequests(in snapshot: SystemSnapshot, excluding ownPID: Int32) -> [KeepAwakeHolder] {
        let tree = ProcessTree(snapshot.processes)
        let byPID = Dictionary(snapshot.processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let holders = Set(snapshot.assertions.filter { $0.isKeepAwakeRequest && $0.pid != ownPID }.map(\.pid))
        return holders.map { pid in
            guard let process = byPID[pid] else { return KeepAwakeHolder(pid: pid, name: "process \(pid)") }
            if let agent = watched.first(where: { $0.process.matches(process) }) {
                return KeepAwakeHolder(pid: pid, name: agent.name)
            }
            let launchedBy = watched.first { agent in
                snapshot.processes.contains { agent.process.matches($0) && tree.descendants(of: $0.pid).contains(pid) }
            }
            let name = URL(fileURLWithPath: process.executablePath).lastPathComponent
            return KeepAwakeHolder(pid: pid, name: name.isEmpty ? "process \(pid)" : name, agent: launchedBy?.name)
        }
        .sorted { ($0.description.lowercased(), $0.pid) < ($1.description.lowercased(), $1.pid) }
    }

    /// The processes whose keep-awake request shows the agent working.
    private func requestHolders(_ signature: RequestSignature?, agentPID: Int32, in tree: ProcessTree) -> Set<Int32> {
        switch signature {
        case nil:
            Set(tree.descendants(of: agentPID) + [agentPID])
        case .caffeinateWaitingOnAgent:
            Set(
                tree.children(of: agentPID)
                    .filter {
                        $0.executablePath == "/usr/bin/caffeinate"
                            && CaffeinateArguments.waitedPID(in: $0.arguments) == agentPID
                    }
                    .map(\.pid))
        }
    }

    private func runsToolCommand(_ signature: CommandSignature, agentPID: Int32, in tree: ProcessTree) -> Bool {
        switch signature {
        case .namedCommands(let commands, let helpers):
            tree.children(of: agentPID).contains { child in
                commands.contains { $0.matches(child) } && helpers?.contains { $0.matches(child) } != true
            }
        case .everyChildExceptHelpers(let host, let helpers):
            tree.family(of: agentPID)
                .filter { host.matches($0) }
                .contains { host in
                    tree.children(of: host.pid).contains { child in !helpers.contains { $0.matches(child) } }
                }
        }
    }

    /// Whether a tool command ended since the last snapshot: a host's
    /// reaped-children time grew since its last reading, however short the
    /// command was (ADR-0009's #42 amendment). Only the "every child except
    /// helpers" signature reads it. A host's first reading is only a baseline,
    /// and one that can't be read counts nothing and starts a new baseline.
    /// Stores each host's reading in `readings`.
    private func finishedToolCommand(
        _ signature: CommandSignature, agentPID: Int32, in tree: ProcessTree,
        readings: inout [ProcessID: UInt64]
    ) -> Bool {
        guard case .everyChildExceptHelpers(let host, _) = signature else { return false }
        var finished = false
        for process in tree.family(of: agentPID) where host.matches(process) {
            guard let value = process.reapedChildrenElapsed else { continue }
            let id = ProcessID(process)
            if let last = lastReaped[id], value > last { finished = true }
            readings[id] = value
        }
        return finished
    }
}

/// One process across snapshots. The start time tells a reused pid apart.
private struct ProcessID: Hashable, Sendable {
    let pid: Int32
    let startTime: Date

    init(_ process: ProcessRecord) {
        pid = process.pid
        startTime = process.startTime
    }
}

/// Parent-to-children lookup over one snapshot's processes.
struct ProcessTree {
    private let children: [Int32: [ProcessRecord]]
    private let byPID: [Int32: ProcessRecord]

    init(_ processes: [ProcessRecord]) {
        children = Dictionary(grouping: processes.filter { $0.pid != $0.parentPID }, by: \.parentPID)
        byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The process and all its descendants.
    func family(of pid: Int32) -> [ProcessRecord] {
        ([pid] + descendants(of: pid)).compactMap { byPID[$0] }
    }

    func children(of pid: Int32) -> [ProcessRecord] {
        children[pid] ?? []
    }

    /// Every process below `pid`, each listed once, without `pid` itself.
    /// A snapshot can hold a parent cycle when a pid is reused mid-read, so
    /// the walk visits each pid at most once and always ends.
    func descendants(of pid: Int32) -> [Int32] {
        var found: [Int32] = []
        var visited: Set<Int32> = [pid]
        var pending = [pid]
        while let next = pending.popLast() {
            for child in children(of: next) where visited.insert(child.pid).inserted {
                found.append(child.pid)
                pending.append(child.pid)
            }
        }
        return found
    }
}
