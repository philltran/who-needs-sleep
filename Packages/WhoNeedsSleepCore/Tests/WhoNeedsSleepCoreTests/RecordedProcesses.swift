import Foundation
import WhoNeedsSleepCore

/// Process shapes recorded on the dev Macs (#3 tests 7 and 7b, and live
/// `ps`/`lsof` captures for issue #7), with home directories replaced by
/// `/Users/dev` and temporary paths shortened.
enum Recorded {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static let home = "/Users/dev"

    static func process(
        _ pid: Int32, parent: Int32, _ executablePath: String, _ arguments: [String] = [],
        startedAt startTime: Date = start.addingTimeInterval(-3600)
    ) -> ProcessRecord {
        ProcessRecord(
            pid: pid, parentPID: parent, startTime: startTime,
            executablePath: executablePath, arguments: arguments)
    }

    // MARK: Claude Code

    static let loginShell = process(61031, parent: 61030, "/bin/zsh")

    /// The native installer's binary; `~/.local/bin/claude` is a symlink to it.
    static let claudeCode = process(
        48962, parent: 61031, "\(home)/.local/share/claude/versions/2.1.311", ["--resume", "5c60a8be"])

    static func caffeinate(parent: ProcessRecord, pid: Int32 = 36350) -> ProcessRecord {
        process(pid, parent: parent.pid, "/usr/bin/caffeinate", ["-i", "-t", "300"])
    }

    /// How Claude Code runs every tool command: `zsh -c` sourcing its shell
    /// snapshot, then evaluating the command.
    static func claudeShell(parent: ProcessRecord, command: String, pid: Int32 = 37763) -> ProcessRecord {
        process(
            pid, parent: parent.pid, "/bin/zsh",
            ["-c", "source \(home)/.claude/shell-snapshots/snapshot-zsh-1.sh 2>/dev/null || true && eval '\(command)'"])
    }

    /// A long-lived MCP server: held by one Claude Code CLI for 6 days in #3.
    static func mcpServer(parent: ProcessRecord, pid: Int32 = 27476) -> ProcessRecord {
        process(
            pid, parent: parent.pid, "\(home)/.nvm/versions/node/v24.14.1/bin/node",
            ["\(home)/.nvm/versions/node/v24.14.1/bin/npm", "exec", "@shopify/dev-mcp@1.17.0"])
    }

    // MARK: Codex (#3 test 7b, Codex CLI 0.167.0 updating itself to 0.169.0)

    static func codexBinary(_ version: String, _ name: String = "codex") -> String {
        "\(home)/.codex/packages/standalone/releases/\(version)-aarch64-apple-darwin/bin/\(name)"
    }

    static let codexCLI = process(81000, parent: loginShell.pid, codexBinary("0.167.0"))

    static let codexAppServer = process(
        81010, parent: codexCLI.pid, codexBinary("0.167.0"),
        ["app-server", "--listen", "unix://", "--managed-daemon"])

    static let codexUpdateLoop = process(
        81011, parent: codexCLI.pid, codexBinary("0.167.0"), ["app-server", "daemon", "pid-update-loop"])

    static func codexCodeModeHost(parent: ProcessRecord, pid: Int32 = 81021) -> ProcessRecord {
        process(pid, parent: parent.pid, codexBinary("0.167.0", "codex-code-mode-host"))
    }

    static func codexNodeREPL(parent: ProcessRecord, pid: Int32 = 81020) -> ProcessRecord {
        process(pid, parent: parent.pid, "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl")
    }

    /// Codex at its prompt: the CLI, its app-server with both helpers, and the
    /// update loop.
    static let idleCodex = [
        codexCLI, codexAppServer, codexUpdateLoop,
        codexNodeREPL(parent: codexAppServer), codexCodeModeHost(parent: codexAppServer),
    ]

    /// Codex runs tool commands bare, as direct children of its app-server.
    static func bareCommand(parent: ProcessRecord, pid: Int32 = 81030) -> ProcessRecord {
        process(pid, parent: parent.pid, "/bin/sleep", ["120"])
    }

    // MARK: Desktop agent apps

    static let claudeDesktop = process(3793, parent: 1, "/Applications/Claude.app/Contents/MacOS/Claude")

    static let chatGPTDesktop = process(72810, parent: 1, "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT")

    /// The ChatGPT app's own `codex app-server`.
    static let chatGPTAppServer = process(
        73262, parent: chatGPTDesktop.pid,
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
        ["-c", "features.code_mode_host=true", "app-server", "--analytics-default-enabled"])
}
