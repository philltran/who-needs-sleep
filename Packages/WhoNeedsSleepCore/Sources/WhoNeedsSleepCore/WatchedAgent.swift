import Darwin
import Foundation

/// A coding-agent program whose activity can arm the app (ADR-0009).
public struct WatchedAgent: Sendable, Equatable, Codable {
    /// Shown in the arming reason, e.g. "Claude Code".
    public var name: String
    /// Recognises the agent's own process.
    public var process: ProcessPattern
    /// Which of the agent's processes are tool commands.
    public var commandSignature: CommandSignature
    /// Which keep-awake request counts, for an agent whose tree holds others
    /// that don't show it working. Nil, as in every definition stored before
    /// #88, counts any request held by the agent or anything it launched.
    public var requestSignature: RequestSignature?
    /// Seconds the agent must show no keep-awake request and no tool command
    /// before it stops being busy.
    public var holdOff: TimeInterval

    /// Every key a stored full definition can have; WatchedAgentSettings
    /// refuses any other.
    enum CodingKeys: String, CodingKey {
        case name, process, commandSignature, requestSignature, holdOff
    }

    public init(
        name: String, process: ProcessPattern, commandSignature: CommandSignature,
        requestSignature: RequestSignature? = nil, holdOff: TimeInterval
    ) {
        self.name = name
        self.process = process
        self.commandSignature = commandSignature
        self.requestSignature = requestSignature
        self.holdOff = holdOff
    }
}

/// How to tell a watched agent's tool commands from its long-lived helpers.
public enum CommandSignature: Sendable, Equatable, Codable {
    /// Only the agent's own children that match one of `commands`, and none of
    /// `helpers`, count. Claude Code runs each tool command as a
    /// `sh`/`bash`/`zsh -c` child, and some helpers have that shape too. Nil
    /// helpers, as in every definition stored before #83, leave none out.
    case namedCommands(commands: [ProcessPattern], helpers: [ProcessPattern]? = nil)
    /// Every child of a `host` process counts, except `helpers`. Hosts are
    /// found by pattern anywhere in the agent's tree, not by position. Codex
    /// runs tool commands bare under its `codex app-server`, which a self-update
    /// moves under its update loop. A child of a host that ended since the last
    /// snapshot counts too, read from the host's reaped-children time.
    case everyChildExceptHelpers(host: ProcessPattern, helpers: [ProcessPattern])

    /// Every key a stored `namedCommands` can have; WatchedAgentSettings
    /// refuses any other.
    enum NamedCommandsCodingKeys: String, CodingKey {
        case commands, helpers
    }
}

/// How to tell the one keep-awake request that shows a watched agent working
/// from the others in its tree.
public enum RequestSignature: Sendable, Equatable, Codable {
    /// Only a request held by a `caffeinate` that is the agent process's own
    /// child and waits on that same process, `caffeinate -w <its pid>`. How
    /// T3 Code's server says its agents are working.
    case caffeinateWaitingOnAgent

    /// Whether the request says the agents this one runs are working, so a
    /// disarm that holds it off also covers the watched agents running under
    /// it (#90, ADR-0010).
    var coversAgentsItRuns: Bool {
        switch self {
        case .caffeinateWaitingOnAgent: true
        }
    }
}

/// Matches a process by its executable path and arguments, never by a
/// substring of its command line.
public struct ProcessPattern: Sendable, Equatable, Codable {
    /// Globs (`fnmatch`, where `*` also crosses `/`). The executable path must
    /// match one.
    public var executablePaths: [String]
    /// Globs the executable path must not match, e.g. `*.app/*` to leave out
    /// desktop apps.
    public var excludedExecutablePaths: [String]
    /// Globs that must each match at least one argument.
    public var requiredArguments: [String]
    /// Globs that no argument may match.
    public var forbiddenArguments: [String]

    public init(
        executablePaths: [String], excludedExecutablePaths: [String] = [],
        requiredArguments: [String] = [], forbiddenArguments: [String] = []
    ) {
        self.executablePaths = executablePaths
        self.excludedExecutablePaths = excludedExecutablePaths
        self.requiredArguments = requiredArguments
        self.forbiddenArguments = forbiddenArguments
    }

    public func matches(_ process: ProcessRecord) -> Bool {
        executablePaths.contains { glob($0, matches: process.executablePath) }
            && !excludedExecutablePaths.contains { glob($0, matches: process.executablePath) }
            && requiredArguments.allSatisfy { pattern in
                process.arguments.contains { glob(pattern, matches: $0) }
            }
            && !forbiddenArguments.contains { pattern in
                process.arguments.contains { glob(pattern, matches: $0) }
            }
    }

    private func glob(_ pattern: String, matches string: String) -> Bool {
        fnmatch(pattern, string, 0) == 0
    }
}

extension WatchedAgent {
    /// The default watched-agent list: the Claude Code and Codex command-line
    /// tools, and T3 Code. Other desktop agent apps are left out, since their
    /// requests don't show whether they're working. T3 Code comes last, so
    /// a built-in agent it runs is named as itself.
    public static let defaults: [WatchedAgent] = [claudeCode, codex, t3Code]

    public static let claudeCode = WatchedAgent(
        name: "Claude Code",
        // The native installer names its binary after the version, and the npm
        // package's is `bin/claude.exe`. Other installs run a binary named
        // `claude`, as does the npm package's fallback launcher; the `node`
        // running that launcher never matches. The desktop app's embedded copy
        // sits inside a bundle, so it is left out.
        process: ProcessPattern(
            executablePaths: [
                "*/.local/share/claude/versions/*", "*/node_modules/@anthropic-ai/claude-code/bin/claude.exe",
                "*/claude",
            ],
            excludedExecutablePaths: ["*.app/*"]),
        commandSignature: .namedCommands(
            commands: [ProcessPattern(executablePaths: shells, requiredArguments: ["-c"])],
            // Its known long-lived helper shells (ADR-0009's #83
            // amendment). Each pattern needs the helper's own script and, as
            // whole arguments of their own, the words after it. A tool command
            // is one script argument, so one that only mentions those words
            // still counts. A helper whose script changes counts again, the
            // safe direction.
            helpers: [
                // The wrapper around Claude Code's git fsmonitor daemon.
                ProcessPattern(
                    executablePaths: shells,
                    requiredArguments: [
                        "-c",
                        #"exec 3<&0; "$@" & watcher=$!; (read -r _ <&3; kill 0) & stopper=$!; wait $watcher; kill $stopper"#,
                        "*/git", "fsmonitor--daemon", "run",
                    ]),
                // T3 Code's supervisor shell, in the sessions it starts. Only
                // its script's first line is matched, since the rest holds
                // timings T3 Code may tune.
                ProcessPattern(
                    executablePaths: shells, requiredArguments: ["-c", "read -r _ <&4 || exit 1\n*", "t3-claude"]),
            ]),
        holdOff: 90)

    private static let shells = ["*/sh", "*/bash", "*/zsh"]

    public static let codex = WatchedAgent(
        name: "Codex",
        // The CLI itself, not its app-server or update loop, and not the
        // ChatGPT app's bundled copy.
        process: ProcessPattern(
            executablePaths: ["*/codex"], excludedExecutablePaths: ["*.app/*"], forbiddenArguments: ["app-server"]),
        commandSignature: .everyChildExceptHelpers(
            host: ProcessPattern(
                executablePaths: ["*/codex"], requiredArguments: ["app-server"], forbiddenArguments: ["daemon"]),
            // Long-lived helpers (#3 test 7b). The REPL helper has also been
            // seen as the ChatGPT app's bundled node running `cua-repl.mjs`
            // (ADR-0009's amendment): the same helper in a second shape.
            helpers: [
                ProcessPattern(executablePaths: ["*/codex-code-mode-host"]),
                ProcessPattern(executablePaths: ["*/node_repl"]),
                ProcessPattern(
                    executablePaths: ["*/cua_node/bin/node"], requiredArguments: ["*/cua-repl/bin/cua-repl.mjs"]),
            ]),
        holdOff: 300)

    public static let t3Code = WatchedAgent(
        name: "T3 Code",
        // The app and its server run the same executable, as do some helpers;
        // the request signature picks out the server. The bundle can have any
        // name, since Finder renames a copy it replaces or trashes.
        process: ProcessPattern(executablePaths: [
            "*.app/Contents/MacOS/T3 Code", "*.app/Contents/MacOS/T3 Code (Alpha)",
            "*.app/Contents/MacOS/T3 Code (Beta)", "*.app/Contents/MacOS/T3 Code (Nightly)",
        ]),
        // None: its children are terminals, dev servers and agent sessions,
        // and its request already covers its agents' commands.
        commandSignature: .namedCommands(commands: []),
        requestSignature: .caffeinateWaitingOnAgent,
        holdOff: 90)
}
