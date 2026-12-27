import Foundation

/// One running process, as AgentDetector sees it.
public struct ProcessRecord: Sendable, Equatable {
    public var pid: Int32
    public var parentPID: Int32
    /// Together with `pid`, identifies the process across snapshots: a reused
    /// pid has a later start time.
    public var startTime: Date
    /// The resolved path of the running executable, not `argv[0]`. Once its file
    /// has been deleted, it's the path the process was started by, with links
    /// resolved. Empty when the first can't be read and the second can't be
    /// read or placed: it's relative, its links lead in a circle or can't be
    /// read, or it leads to another volume.
    public var executablePath: String
    /// The command-line arguments after `argv[0]`.
    public var arguments: [String]
    /// The total elapsed time of the process's children that have ended and
    /// been reaped, in Mach absolute time units, or nil when it can't be read.
    /// Only compared between readings: growth means a child ended in between.
    public var reapedChildrenElapsed: UInt64?

    public init(
        pid: Int32, parentPID: Int32, startTime: Date, executablePath: String, arguments: [String],
        reapedChildrenElapsed: UInt64? = nil
    ) {
        self.pid = pid
        self.parentPID = parentPID
        self.startTime = startTime
        self.executablePath = executablePath
        self.arguments = arguments
        self.reapedChildrenElapsed = reapedChildrenElapsed
    }
}

/// A power assertion and the process that holds it.
public struct PowerAssertion: Sendable, Equatable {
    public var pid: Int32
    /// The IOKit assertion type, e.g. `PreventUserIdleSystemSleep`.
    public var type: String

    public init(pid: Int32, type: String) {
        self.pid = pid
        self.type = type
    }

    /// The assertion types that keep macOS from idle-sleeping, including the
    /// legacy names `pmset -g assertions` still reports. Keeping the display
    /// awake keeps the system awake too.
    static let keepAwakeTypes: Set<String> = [
        "PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep",
        "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion",
    ]

    /// Whether this is a keep-awake request.
    public var isKeepAwakeRequest: Bool {
        Self.keepAwakeTypes.contains(type)
    }
}

/// Everything AgentDetector reads from the system at one moment.
public struct SystemSnapshot: Sendable, Equatable {
    public var processes: [ProcessRecord]
    public var assertions: [PowerAssertion]

    public init(processes: [ProcessRecord], assertions: [PowerAssertion]) {
        self.processes = processes
        self.assertions = assertions
    }
}
