import Foundation
import WhoNeedsSleepCore

/// Process shapes recorded on the dev Macs (#3 tests 7 and 7b, and live
/// `ps`/`lsof` captures for issues #7, #22, #83 and #88), with home directories
/// replaced by `/Users/dev` and temporary paths shortened.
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

    /// A background shell (`run_in_background`) still running a long command,
    /// such as a dev server: the same `zsh -c` child of the native `claude`
    /// binary as a foreground tool command. This returns only the shell;
    /// callers add the command's own child under it, and a `caffeinate` if
    /// they want one. The snapshot and cwd ids are placeholders, not the
    /// recorded ids. This is ADR-0009's known limitation: the shape can't be
    /// told from a foreground command.
    static func claudeBackgroundShell(parent: ProcessRecord, command: String = "sleep 90", pid: Int32 = 58113)
        -> ProcessRecord
    {
        process(
            pid, parent: parent.pid, "/bin/zsh",
            [
                "-c",
                "source \(home)/.claude/shell-snapshots/snapshot-zsh-1-bg40.sh 2>/dev/null || true"
                    + " && \\builtin setopt NO_EXTENDED_GLOB NO_BARE_GLOB_QUAL NO_BRACE_CCL NO_MAGIC_EQUAL_SUBST NO_EQUALS 2>/dev/null || true"
                    + " && { \\builtin unalias -- 'which'; \\builtin unset -f -- 'which'; } >/dev/null 2>&1 || true"
                    + " && { \\builtin unalias -- 'unsetenv'; \\builtin unset -f -- 'unsetenv'; } >/dev/null 2>&1 || true"
                    + " && eval '\(command)' < /dev/null && pwd -P >| /tmp/claude-bg40-cwd",
            ])
    }

    // MARK: Claude Code's helper shells (issue #83, macOS 15.7.4)

    /// The script Claude Code wraps its git fsmonitor daemon in, the same in
    /// every copy recorded.
    static let fsmonitorScript =
        #"exec 3<&0; "$@" & watcher=$!; (read -r _ <&3; kill 0) & stopper=$!; wait $watcher; kill $stopper"#

    /// The git command the wrapper runs. Most of its `-c` settings are left out.
    static let fsmonitorGit = [
        "/opt/homebrew/bin/git", "-c", "protocol.ext.allow=never", "-c", "core.safecrlf=false",
        "fsmonitor--daemon", "run",
    ]

    /// Claude Code's long-lived git fsmonitor wrapper: the `/bin/sh` child,
    /// which runs as `/bin/bash`, then its own children, the daemon and the
    /// fork that waits to stop it.
    static func fsmonitorHelper(parent: ProcessRecord, pid: Int32 = 50100) -> [ProcessRecord] {
        let arguments = ["-c", fsmonitorScript, "sh"] + fsmonitorGit
        return [
            process(pid, parent: parent.pid, "/bin/bash", arguments),
            process(pid + 1, parent: pid, fsmonitorGit[0], Array(fsmonitorGit.dropFirst())),
            process(pid + 2, parent: pid, "/bin/bash", arguments),
        ]
    }

    /// The script T3 Code starts a Claude Code session with, in its `sh`.
    static let t3SupervisorScript = #"""
        read -r _ <&4 || exit 1
        exec 4<&-
        { trap '' TERM; PATH=/usr/bin:/bin${PATH:+:$PATH}; read -r _ <&3; kill -TERM 0; sleep 5; kill -KILL 0; } </dev/null >/dev/null 2>&1 &
        cd -P -- "$1" || exit 125
        shift
        exec "$@" 3<&-
        """#

    /// T3 Code's supervisor shell in a Claude Code session it started. The
    /// shell that ran the script became `claude` itself, so this, its
    /// background fork with the same arguments, is `claude`'s child, for as
    /// long as the session lasts. Some of the session's options are left out.
    static func t3SupervisorShell(parent: ProcessRecord, pid: Int32 = 50200) -> ProcessRecord {
        process(
            pid, parent: parent.pid, "/bin/bash",
            [
                "-c", t3SupervisorScript, "t3-claude", "\(home)/src/site", "claude", "--output-format", "stream-json",
                "--verbose", "--input-format", "stream-json", "--permission-prompt-tool=stdio",
            ])
    }

    // MARK: Claude Code installed with npm (issue #22, 2.1.325)

    static let nodeBin = "\(home)/.nvm/versions/node/v24.14.1/bin"
    static let npmPackage = "\(home)/.nvm/versions/node/v24.14.1/lib/node_modules/@anthropic-ai/claude-code"

    static let npmLoginShell = process(56802, parent: 56801, "/bin/zsh")

    /// The package's native binary. Its `argv[0]` is the `bin/claude` link it
    /// was launched through, so it has no other arguments.
    static let npmClaudeCode = process(82715, parent: npmLoginShell.pid, "\(npmPackage)/bin/claude.exe")

    /// The recorded tool command shell, with its full shell-snapshot preamble.
    static func npmClaudeShell(parent: ProcessRecord, command: String, pid: Int32 = 87395) -> ProcessRecord {
        process(
            pid, parent: parent.pid, "/bin/zsh",
            [
                "-c",
                "source \(home)/.claude/shell-snapshots/snapshot-zsh-1794700181036-rrjxqo.sh 2>/dev/null || true"
                    + " && \\builtin setopt NO_EXTENDED_GLOB NO_BARE_GLOB_QUAL NO_BRACE_CCL NO_MAGIC_EQUAL_SUBST 2>/dev/null || true"
                    + " && { \\builtin unalias -- 'which'; \\builtin unset -f -- 'which'; } >/dev/null 2>&1 || true"
                    + " && { \\builtin unalias -- 'unsetenv'; \\builtin unset -f -- 'unsetenv'; } >/dev/null 2>&1 || true"
                    + " && eval '\(command)' < /dev/null && pwd -P >| /tmp/claude-44eb-cwd",
            ])
    }

    /// The package's fallback launcher, used when npm skipped its install
    /// script: `node` runs `cli-wrapper.cjs`, which starts the platform binary
    /// as its child. Started through the `bin/claude` link's shebang, node's
    /// argument is likely the link's path, `…/bin/claude`, rather than
    /// `…/cli-wrapper.cjs`; neither form matches. Read from the installed
    /// wrapper, not recorded.
    static let npmFallbackWrapper = process(82800, parent: npmLoginShell.pid, "\(nodeBin)/node", ["\(npmPackage)/cli-wrapper.cjs"])

    static let npmFallbackClaudeCode = process(
        82801, parent: npmFallbackWrapper.pid, "\(npmPackage)/node_modules/@anthropic-ai/claude-code-darwin-arm64/claude")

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

    // MARK: T3 Code (issue #88, T3 Code (Beta) 0.1.17 on macOS 15.7.4)

    static func t3CodeBinary(_ app: String = "T3 Code (Beta)") -> String {
        "/Applications/\(app).app/Contents/MacOS/\(app)"
    }

    static let t3CodeApp = process(74000, parent: 1, t3CodeBinary())

    /// The app's server, running the app's own executable. Its agents,
    /// terminals and keep-awake request are its children.
    static let t3CodeServer = process(
        74010, parent: t3CodeApp.pid, t3CodeBinary(),
        [
            "--require",
            "/Applications/T3 Code (Beta).app/Contents/Resources/app.asar/apps/desktop/dist-electron/compileCache.cjs",
            "/Applications/T3 Code (Beta).app/Contents/Resources/app.asar/apps/server/dist/bin.mjs", "--bootstrap-fd", "3",
        ])

    /// A tool the server started, running the app's executable too.
    static let t3CodeServerTool = process(
        74020, parent: t3CodeServer.pid, t3CodeBinary(),
        ["\(home)/.t3/tools/expo-device-hub/0.26.1/node_modules/expo-device-hub/dist/server/cli.mjs"])

    /// A helper that outlived the process that started it, running the app's
    /// executable too.
    static let t3CodeOrphanedHelper = process(
        74030, parent: 1, t3CodeBinary(),
        ["\(home)/.t3/tools/agent-device/0.22.0/node_modules/agent-device/dist/src/internal/daemon.js"])

    static let t3CodeTerminal = process(74040, parent: t3CodeServer.pid, "/bin/zsh")

    /// T3 Code open with no agent working.
    static let idleT3Code = [
        t3CodeApp,
        process(
            74001, parent: t3CodeApp.pid,
            "/Applications/T3 Code (Beta).app/Contents/Frameworks/T3 Code (Beta) Helper.app/Contents/MacOS/T3 Code (Beta) Helper"),
        t3CodeServer,
        process(
            74011, parent: t3CodeServer.pid,
            "/Applications/T3 Code (Beta).app/Contents/Resources/resource-monitor/t3-resource-monitor"),
        t3CodeServerTool, t3CodeOrphanedHelper, t3CodeTerminal,
    ]

    /// T3 Code's own request while agents work: `caffeinate -i -w <the
    /// server's pid>`, a direct child of the server.
    static let t3CodeRequest = process(
        74050, parent: t3CodeServer.pid, "/usr/bin/caffeinate", ["-i", "-w", "\(t3CodeServer.pid)"])

    // MARK: Desktop agent apps

    static let claudeDesktop = process(3793, parent: 1, "/Applications/Claude.app/Contents/MacOS/Claude")

    static let chatGPTDesktop = process(72810, parent: 1, "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT")

    /// The ChatGPT app's own `codex app-server`.
    static let chatGPTAppServer = process(
        73262, parent: chatGPTDesktop.pid,
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
        ["-c", "features.code_mode_host=true", "app-server", "--analytics-default-enabled"])
}

extension BusyAgent {
    /// A busy agent started when the recorded processes were, for tests
    /// where the start time doesn't matter.
    init(name: String, pid: Int32) {
        self.init(name: name, pid: pid, startTime: Recorded.start.addingTimeInterval(-3600))
    }
}
