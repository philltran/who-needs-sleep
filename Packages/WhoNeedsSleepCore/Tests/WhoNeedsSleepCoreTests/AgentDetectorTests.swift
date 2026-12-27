import Foundation
import Testing
import WhoNeedsSleepCore

/// The AgentDetector seam: recorded snapshots plus the watched-agent list and
/// a clock in, busy agents out (ADR-0009).
@Suite("Agent detector")
struct AgentDetectorTests {
    @Test("a keep-awake request held by a Claude Code child makes it busy")
    func requestHeldByChild() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.claudeCode, Recorded.caffeinate(parent: Recorded.claudeCode)],
            assertions: [PowerAssertion(pid: 36350, type: "PreventUserIdleSystemSleep")])

        let busy = detector.busyAgents(in: snapshot, at: Recorded.start)

        #expect(busy == [BusyAgent(name: "Claude Code", pid: 48962)])
    }

    @Test("only assertions that keep macOS from idle-sleeping are keep-awake requests")
    func onlySleepPreventingAssertionsCount() {
        let processes = [
            Recorded.loginShell, Recorded.claudeCode, Recorded.mcpServer(parent: Recorded.claudeCode),
        ]
        for type in ["PreventDiskIdle", "BackgroundTask", "UserIsActive"] {
            var detector = AgentDetector(watched: WatchedAgent.defaults)
            let snapshot = SystemSnapshot(processes: processes, assertions: [PowerAssertion(pid: 27476, type: type)])
            #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [], "\(type)")
        }
        for type in [
            "PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep",
            "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion",
        ] {
            var detector = AgentDetector(watched: WatchedAgent.defaults)
            let snapshot = SystemSnapshot(processes: processes, assertions: [PowerAssertion(pid: 27476, type: type)])
            #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 48962)], "\(type)")
        }
    }

    @Test("a Claude Code tool command makes it busy with no request held")
    func toolCommandWithoutRequest() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])

        let busy = detector.busyAgents(in: snapshot, at: Recorded.start)

        #expect(busy == [BusyAgent(name: "Claude Code", pid: 48962)])
    }

    @Test("Claude Code stays busy just inside its 90 s hold-off and stops just past it")
    func claudeCodeHoldOff() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let working = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
        let idle = SystemSnapshot(processes: [Recorded.loginShell, Recorded.claudeCode], assertions: [])
        let claudeCode = [BusyAgent(name: "Claude Code", pid: 48962)]

        #expect(detector.busyAgents(in: working, at: Recorded.start) == claudeCode)
        #expect(detector.busyAgents(in: idle, at: Recorded.start + 60) == claudeCode)
        #expect(detector.busyAgents(in: idle, at: Recorded.start + 89) == claudeCode)
        #expect(detector.busyAgents(in: idle, at: Recorded.start + 91) == [])
    }

    @Test(
        "KNOWN LIMITATION (ADR-0009): a Claude Code background shell left running reads busy on every reading, with or without a keep-awake request",
        arguments: [false, true])
    func backgroundShellIsKnownLimitation(withCaffeinate: Bool) {
        // KNOWN LIMITATION, pinned as existing behaviour, not wanted behaviour
        // (ADR-0009): a background shell has the same shape as a tool command,
        // so it looks busy for as long as it runs. The fix is ADR-0009's
        // planned lifecycle hooks.
        // The withCaffeinate: false case is the pin: busy comes from the shell
        // alone. The withCaffeinate: true case passes on the keep-awake request
        // by itself, so it documents "with or without" and doesn't pin the shell.
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let shell = Recorded.claudeBackgroundShell(parent: Recorded.claudeCode)
        let sleep = Recorded.process(58114, parent: shell.pid, "/bin/sleep", ["90"])
        let caffeinate = Recorded.caffeinate(parent: Recorded.claudeCode)
        let base = [Recorded.loginShell, Recorded.claudeCode, shell, sleep]
        let working = SystemSnapshot(
            processes: withCaffeinate ? base + [caffeinate] : base,
            assertions: withCaffeinate ? [PowerAssertion(pid: caffeinate.pid, type: "PreventUserIdleSystemSleep")] : [])
        let claudeCode = [BusyAgent(name: "Claude Code", pid: 48962)]

        // Every reading while the shell is present stays busy, far past the 90 s hold-off.
        for seconds in [0, 91, 600, 3600] {
            #expect(detector.busyAgents(in: working, at: Recorded.start + TimeInterval(seconds)) == claudeCode, "\(seconds) s")
        }
        // Once the shell exits, the hold-off counts from its last busy reading.
        let idle = SystemSnapshot(processes: [Recorded.loginShell, Recorded.claudeCode], assertions: [])
        #expect(detector.busyAgents(in: idle, at: Recorded.start + 3600 + 89) == claudeCode)
        #expect(detector.busyAgents(in: idle, at: Recorded.start + 3600 + 91) == [])
    }

    @Test("Codex stays busy just inside its 5 min hold-off and stops just past it")
    func codexHoldOff() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let working = SystemSnapshot(
            processes: [Recorded.loginShell] + Recorded.idleCodex + [Recorded.bareCommand(parent: Recorded.codexAppServer)],
            assertions: [])
        let idle = SystemSnapshot(processes: [Recorded.loginShell] + Recorded.idleCodex, assertions: [])
        let codex = [BusyAgent(name: "Codex", pid: 81000)]

        #expect(detector.busyAgents(in: working, at: Recorded.start) == codex)
        #expect(detector.busyAgents(in: idle, at: Recorded.start + 91) == codex)
        #expect(detector.busyAgents(in: idle, at: Recorded.start + 299) == codex)
        #expect(detector.busyAgents(in: idle, at: Recorded.start + 301) == [])
    }

    @Test("with a zero hold-off, current activity is busy and stopping is idle at once")
    func zeroHoldOff() {
        var claudeCode = WatchedAgent.claudeCode
        claudeCode.holdOff = 0
        var detector = AgentDetector(watched: [claudeCode])
        let working = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "make"),
            ],
            assertions: [])
        let idle = SystemSnapshot(processes: [Recorded.loginShell, Recorded.claudeCode], assertions: [])

        #expect(detector.busyAgents(in: working, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 48962)])
        #expect(detector.busyAgents(in: idle, at: Recorded.start) == [])
    }

    @Test("a new process reusing a finished agent's pid doesn't inherit its hold-off")
    func reusedPIDStartsFresh() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let working = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "make"),
            ],
            assertions: [])
        var relaunched = Recorded.claudeCode
        relaunched.startTime = Recorded.start + 20

        #expect(detector.busyAgents(in: working, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 48962)])
        #expect(detector.busyAgents(in: SystemSnapshot(processes: [Recorded.loginShell], assertions: []), at: Recorded.start + 10) == [])
        #expect(detector.busyAgents(in: SystemSnapshot(processes: [Recorded.loginShell, relaunched], assertions: []), at: Recorded.start + 30) == [])
    }

    @Test("an idle Claude Code CLI with a long-lived MCP server child isn't busy")
    func idleCLIWithMCPServer() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.mcpServer(parent: Recorded.claudeCode),
                Recorded.process(27480, parent: 27476, "\(Recorded.home)/.nvm/versions/node/v24.14.1/bin/node", ["dev-mcp"]),
            ],
            assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [])
        #expect(detector.busyAgents(in: snapshot, at: Recorded.start + 600) == [])
    }

    // MARK: Claude Code's helper shells (#83)

    @Test("an idle Claude Code with only its git fsmonitor helper isn't busy")
    func idleWithFsmonitorHelper() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.claudeCode]
                + Recorded.fsmonitorHelper(parent: Recorded.claudeCode),
            assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [])
    }

    @Test("an idle Claude Code with only T3 Code's supervisor shell isn't busy")
    func idleWithT3SupervisorShell() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode, Recorded.t3SupervisorShell(parent: Recorded.claudeCode),
            ],
            assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [])
    }

    @Test("a tool command next to both helper shells is busy, and its hold-off runs out with the helpers still there")
    func toolCommandNextToHelpers() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let idle =
            [Recorded.loginShell, Recorded.claudeCode, Recorded.t3SupervisorShell(parent: Recorded.claudeCode)]
            + Recorded.fsmonitorHelper(parent: Recorded.claudeCode)
        let working = idle + [Recorded.claudeShell(parent: Recorded.claudeCode, command: "make test")]
        let claudeCode = [BusyAgent(name: "Claude Code", pid: 48962)]

        #expect(detector.busyAgents(in: SystemSnapshot(processes: working, assertions: []), at: Recorded.start) == claudeCode)
        let after = SystemSnapshot(processes: idle, assertions: [])
        #expect(detector.busyAgents(in: after, at: Recorded.start + 89) == claudeCode)
        #expect(detector.busyAgents(in: after, at: Recorded.start + 91) == [])
        #expect(detector.busyAgents(in: after, at: Recorded.start + 3600) == [])
    }

    @Test(
        "a tool command next to one helper shell is busy, whichever helper it is and whichever comes first",
        arguments: [false, true], [false, true])
    func toolCommandNextToOneHelper(isT3: Bool, helperFirst: Bool) {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let helper =
            isT3
            ? [Recorded.t3SupervisorShell(parent: Recorded.claudeCode)]
            : Recorded.fsmonitorHelper(parent: Recorded.claudeCode)
        let command = [Recorded.claudeShell(parent: Recorded.claudeCode, command: "make test")]
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.claudeCode] + (helperFirst ? helper + command : command + helper),
            assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 48962)])
    }

    @Test(
        "a tool command that mentions or runs what the helpers run still counts",
        arguments: [
            "git fsmonitor--daemon run", "git fsmonitor--daemon status", "grep -rn fsmonitor--daemon .",
            "fsmonitor--daemon", "pgrep -fl t3-claude", "t3-claude", "claude -p t3-claude",
            "open -a \"T3 Code (Beta)\"",
            // The helpers' own command lines, quoted into a tool command.
            "/bin/sh -c '\(Recorded.fsmonitorScript)' sh \(Recorded.fsmonitorGit.joined(separator: " "))",
            "/bin/sh -c '\(Recorded.t3SupervisorScript)' t3-claude /tmp claude",
        ])
    func toolCommandMentioningHelpers(command: String) {
        for shell in [
            Recorded.claudeShell(parent: Recorded.claudeCode, command: command),
            Recorded.npmClaudeShell(parent: Recorded.claudeCode, command: command),
            Recorded.claudeBackgroundShell(parent: Recorded.claudeCode, command: command),
            // The bare command as the whole script, with no snapshot preamble.
            Recorded.process(37763, parent: Recorded.claudeCode.pid, "/bin/bash", ["-c", command]),
        ] {
            var detector = AgentDetector(watched: WatchedAgent.defaults)
            let snapshot = SystemSnapshot(processes: [Recorded.loginShell, Recorded.claudeCode, shell], assertions: [])
            #expect(
                detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 48962)],
                "\(shell.arguments)")
        }
    }

    @Test(
        "a shell that has only part of a helper's shape still counts",
        arguments: [
            // The git wrapper's script around something else.
            ["-c", Recorded.fsmonitorScript, "sh", "/usr/bin/make", "test"],
            ["-c", Recorded.fsmonitorScript, "sh", "/opt/homebrew/bin/git", "fetch"],
            ["-c", Recorded.fsmonitorScript, "sh", "/opt/homebrew/bin/git", "fsmonitor--daemon", "status"],
            ["-c", Recorded.fsmonitorScript, "sh", "/usr/bin/pgrep", "fsmonitor--daemon", "run"],
            // Another script given the git wrapper's arguments.
            ["-c", "\"$@\"; make test", "sh"] + Recorded.fsmonitorGit,
            ["-c", Recorded.fsmonitorScript + "; make test", "sh"] + Recorded.fsmonitorGit,
            // T3 Code's script under another name, and its name on another script.
            ["-c", Recorded.t3SupervisorScript, "sh", "/tmp", "claude"],
            ["-c", Recorded.t3SupervisorScript, "t3-claude-tool", "/tmp", "claude"],
            ["-c", "make test", "t3-claude", "/tmp", "claude"],
        ])
    func partialHelperShape(arguments: [String]) {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let shell = Recorded.process(37763, parent: Recorded.claudeCode.pid, "/bin/bash", arguments)
        let snapshot = SystemSnapshot(processes: [Recorded.loginShell, Recorded.claudeCode, shell], assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 48962)])
    }

    @Test("a tool command that starts a Claude Code session with helpers of its own is busy; that idle session isn't")
    func toolCommandStartingAgent() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let shell = Recorded.claudeShell(parent: Recorded.claudeCode, command: "claude -p hello")
        var inner = Recorded.claudeCode
        inner.pid = 60000
        inner.parentPID = shell.pid
        let snapshot = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode, shell, inner, Recorded.t3SupervisorShell(parent: inner),
            ] + Recorded.fsmonitorHelper(parent: inner),
            assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 48962)])
    }

    @Test("a shell whose arguments can't be read isn't a tool command, helper or not, and doesn't hide one")
    func unreadableHelperArguments() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let unreadable = Recorded.process(50100, parent: Recorded.claudeCode.pid, "/bin/bash", [])
        let base = [Recorded.loginShell, Recorded.claudeCode, unreadable]

        #expect(detector.busyAgents(in: SystemSnapshot(processes: base, assertions: []), at: Recorded.start) == [])
        let working = base + [Recorded.claudeShell(parent: Recorded.claudeCode, command: "make")]
        #expect(
            detector.busyAgents(in: SystemSnapshot(processes: working, assertions: []), at: Recorded.start + 2)
                == [BusyAgent(name: "Claude Code", pid: 48962)])
    }

    @Test("a keep-awake request next to the helper shells, or held under one, still makes Claude Code busy")
    func requestWithHelpers() {
        let fsmonitor = Recorded.fsmonitorHelper(parent: Recorded.claudeCode)
        let supervisor = Recorded.t3SupervisorShell(parent: Recorded.claudeCode)
        for holder in [Recorded.claudeCode, fsmonitor[0], supervisor] {
            var detector = AgentDetector(watched: WatchedAgent.defaults)
            let caffeinate = Recorded.caffeinate(parent: holder)
            let snapshot = SystemSnapshot(
                processes: [Recorded.loginShell, Recorded.claudeCode, supervisor, caffeinate] + fsmonitor,
                assertions: [PowerAssertion(pid: caffeinate.pid, type: "PreventUserIdleSystemSleep")])
            #expect(
                detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 48962)],
                "under \(holder.pid)")
        }
    }

    @Test("helper shells that start and end between snapshots add no activity")
    func helpersComingAndGoing() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var claudeCode = Recorded.claudeCode
        claudeCode.reapedChildrenElapsed = 1_000
        let without = SystemSnapshot(processes: [Recorded.loginShell, claudeCode], assertions: [])
        let with = SystemSnapshot(
            processes: [Recorded.loginShell, claudeCode, Recorded.t3SupervisorShell(parent: claudeCode)]
                + Recorded.fsmonitorHelper(parent: claudeCode),
            assertions: [])
        claudeCode.reapedChildrenElapsed = 900_000
        let after = SystemSnapshot(processes: [Recorded.loginShell, claudeCode], assertions: [])

        for (step, snapshot) in [without, with, without, with, after].enumerated() {
            #expect(detector.busyAgents(in: snapshot, at: Recorded.start + TimeInterval(step * 2)) == [], "step \(step)")
        }
    }

    @Test("an idle Claude Code session in an idle T3 Code, with both helper shells, leaves neither busy")
    func idleSessionInT3Code() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var session = Recorded.claudeCode
        session.parentPID = Recorded.t3CodeServer.pid
        let snapshot = SystemSnapshot(
            processes: Recorded.idleT3Code + [session, Recorded.t3SupervisorShell(parent: session)]
                + Recorded.fsmonitorHelper(parent: session),
            assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [])
    }

    @Test("desktop agent apps' long-lived requests and embedded agents don't count")
    func desktopAppsExcluded() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let embeddedClaudeCode = Recorded.process(
            4501, parent: Recorded.claudeDesktop.pid,
            "\(Recorded.home)/Library/Application Support/Claude/claude-code/2.1.325/485fdac4332e/claude.app/Contents/MacOS/claude")
        let snapshot = SystemSnapshot(
            processes: [
                Recorded.claudeDesktop, embeddedClaudeCode,
                Recorded.claudeShell(parent: embeddedClaudeCode, command: "make test", pid: 4502),
                Recorded.chatGPTDesktop, Recorded.chatGPTAppServer,
                Recorded.process(63400, parent: Recorded.chatGPTAppServer.pid, "/bin/sleep", ["120"]),
            ],
            assertions: [
                PowerAssertion(pid: Recorded.claudeDesktop.pid, type: "NoIdleSleepAssertion"),
                PowerAssertion(pid: Recorded.chatGPTDesktop.pid, type: "PreventUserIdleSystemSleep"),
            ])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [])
    }

    @Test("an npm-installed Claude Code running a tool command is busy")
    func npmToolCommand() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let shell = Recorded.npmClaudeShell(parent: Recorded.npmClaudeCode, command: "sleep 60")
        let snapshot = SystemSnapshot(
            processes: [
                Recorded.npmLoginShell, Recorded.npmClaudeCode, shell,
                Recorded.process(87396, parent: shell.pid, "/bin/sleep", ["60"]),
            ],
            assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 82715)])
    }

    @Test("an npm-installed Claude Code holding its caffeinate request is busy")
    func npmKeepAwakeRequest() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [
                Recorded.npmLoginShell, Recorded.npmClaudeCode,
                Recorded.caffeinate(parent: Recorded.npmClaudeCode, pid: 87681),
            ],
            assertions: [PowerAssertion(pid: 87681, type: "PreventUserIdleSystemSleep")])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 82715)])
    }

    @Test(
        "an npm-installed Claude Code idle at its prompt stops being busy once its hold-off passes",
        arguments: [false, true])
    func npmIdleAfterHoldOff(withMCPServer: Bool) {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let helpers = withMCPServer ? [Recorded.mcpServer(parent: Recorded.npmClaudeCode)] : []
        let idle = [Recorded.npmLoginShell, Recorded.npmClaudeCode] + helpers
        let shell = Recorded.npmClaudeShell(parent: Recorded.npmClaudeCode, command: "sleep 60")
        let working = SystemSnapshot(
            processes: idle + [
                Recorded.caffeinate(parent: Recorded.npmClaudeCode, pid: 87286), shell,
                Recorded.process(87396, parent: shell.pid, "/bin/sleep", ["60"]),
            ],
            assertions: [PowerAssertion(pid: 87286, type: "PreventUserIdleSystemSleep")])
        // Just after the command, its request is renewed with nothing else running.
        let renewed = SystemSnapshot(
            processes: idle + [Recorded.caffeinate(parent: Recorded.npmClaudeCode, pid: 87681)],
            assertions: [PowerAssertion(pid: 87681, type: "PreventUserIdleSystemSleep")])
        let claudeCode = [BusyAgent(name: "Claude Code", pid: 82715)]

        #expect(detector.busyAgents(in: working, at: Recorded.start) == claudeCode)
        #expect(detector.busyAgents(in: renewed, at: Recorded.start + 60) == claudeCode)
        #expect(detector.busyAgents(in: SystemSnapshot(processes: idle, assertions: []), at: Recorded.start + 149) == claudeCode)
        #expect(detector.busyAgents(in: SystemSnapshot(processes: idle, assertions: []), at: Recorded.start + 151) == [])
        #expect(detector.busyAgents(in: SystemSnapshot(processes: idle, assertions: []), at: Recorded.start + 600) == [])
    }

    @Test("the npm fallback launcher's platform binary is Claude Code and the node wrapping it isn't")
    func npmFallbackLauncher() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let idle = [Recorded.npmLoginShell, Recorded.npmFallbackWrapper, Recorded.npmFallbackClaudeCode]
        let working = SystemSnapshot(
            processes: idle + [
                Recorded.caffeinate(parent: Recorded.npmFallbackClaudeCode, pid: 82802),
                Recorded.npmClaudeShell(parent: Recorded.npmFallbackClaudeCode, command: "make", pid: 82803),
            ],
            assertions: [PowerAssertion(pid: 82802, type: "PreventUserIdleSystemSleep")])

        #expect(detector.busyAgents(in: working, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 82801)])
        #expect(detector.busyAgents(in: SystemSnapshot(processes: idle, assertions: []), at: Recorded.start + 91) == [])
    }

    @Test("node processes that aren't Claude Code don't count, even with claude in their arguments")
    func nodeLookalikes() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let node = "\(Recorded.nodeBin)/node"
        let lookalikes = [
            Recorded.mcpServer(parent: Recorded.npmLoginShell, pid: 90001),
            Recorded.process(90002, parent: Recorded.npmLoginShell.pid, node, ["\(Recorded.home)/src/site/node_modules/.bin/vite"]),
            // Orphans like the ones seen beside the recorded npm install.
            Recorded.process(
                90003, parent: 1, node,
                ["\(Recorded.home)/.claude/plugins/marketplaces/example/scripts/server.mjs", "--claude-session", "abc"]),
            // The pre-native npm releases' Node-script shape, run through the
            // `bin/claude` link: deliberately unmatched, since node never
            // counts (ADR-0009's #22 amendment).
            Recorded.process(90004, parent: 1, node, ["\(Recorded.nodeBin)/claude"]),
            Recorded.process(90005, parent: 1, node, ["\(Recorded.npmPackage)/cli-wrapper.cjs"]),
            // node, and the npm package's binary, inside app bundles.
            Recorded.process(
                90006, parent: Recorded.claudeDesktop.pid, "/Applications/Claude.app/Contents/Resources/node/bin/node",
                ["\(Recorded.home)/Library/Application Support/Claude/extensions/claude-tools/server/index.js"]),
            Recorded.process(
                90007, parent: Recorded.claudeDesktop.pid,
                "/Applications/Claude.app/Contents/Resources/app/node_modules/@anthropic-ai/claude-code/bin/claude.exe"),
        ]
        let snapshot = SystemSnapshot(
            processes: [Recorded.npmLoginShell, Recorded.claudeDesktop] + lookalikes
                + lookalikes.map { Recorded.claudeShell(parent: $0, command: "make", pid: $0.pid + 100) },
            assertions: lookalikes.map { PowerAssertion(pid: $0.pid, type: "PreventUserIdleSystemSleep") })

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [])
    }

    @Test("Codex running a bare tool command under its app-server is busy with no request")
    func codexBareCommand() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell] + Recorded.idleCodex + [Recorded.bareCommand(parent: Recorded.codexAppServer)],
            assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Codex", pid: 81000)])
    }

    @Test("an idle Codex whose app-server has only its helpers isn't busy")
    func idleCodexHelpers() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(processes: [Recorded.loginShell] + Recorded.idleCodex, assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [])
    }

    @Test("the ChatGPT app's REPL helper, seen as node running cua-repl, isn't a tool command")
    func codexNodeREPLViaNode() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let replViaNode = Recorded.process(
            81022, parent: Recorded.codexAppServer.pid,
            "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node",
            [
                "--import", "file://\(Recorded.home)/.codex/plugins/cache/openai-bundled/require-browser-access.mjs",
                "/Applications/ChatGPT.app/Contents/Resources/cua_node/lib/node_modules/@oai/cua-repl/bin/cua-repl.mjs",
            ])
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell] + Recorded.idleCodex + [replViaNode], assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [])
    }

    @Test("Codex updating itself isn't busy: the update loop's sh and curl don't count")
    func codexSelfUpdate() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let updater = Recorded.process(81040, parent: Recorded.codexUpdateLoop.pid, "/bin/sh", ["-s"])
        let download = Recorded.process(
            81041, parent: updater.pid, "/usr/bin/curl",
            ["-fsSL", "https://github.com/openai/codex/releases/download/rust-v0.169.0/codex.tar.gz"])
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell] + Recorded.idleCodex + [updater, download], assertions: [])

        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [])
    }

    @Test("processes that merely mention codex don't count as Codex")
    func codexLookalikes() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let companionShell = Recorded.claudeShell(
            parent: Recorded.claudeCode,
            command: "CODEX_COMPANION_SESSION=abc node \(Recorded.home)/.claude/plugins/codex/scripts/codex-companion.mjs task")
        let broker = Recorded.process(
            463, parent: 1, "\(Recorded.home)/.nvm/versions/node/v24.14.1/bin/node",
            [
                "\(Recorded.home)/.claude/plugins/marketplaces/openai-codex/plugins/codex/scripts/app-server-broker.mjs",
                "serve", "--endpoint", "unix:/tmp/cxc-beD8gB/broker.sock",
            ])
        let pluginAppServer = Recorded.process(465, parent: broker.pid, Recorded.codexBinary("0.160.0"), ["app-server"])
        let snapshot = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode, companionShell,
                broker, pluginAppServer, Recorded.bareCommand(parent: pluginAppServer, pid: 470),
                Recorded.codexCodeModeHost(parent: pluginAppServer, pid: 1924),
                Recorded.chatGPTDesktop, Recorded.chatGPTAppServer,
                Recorded.process(63400, parent: Recorded.chatGPTAppServer.pid, "/bin/sleep", ["120"]),
            ],
            assertions: [])

        // The companion shell is Claude Code's own tool command, so only
        // Claude Code is busy.
        #expect(detector.busyAgents(in: snapshot, at: Recorded.start) == [BusyAgent(name: "Claude Code", pid: 48962)])
    }

    @Test("after a self-update the app-server sits under the update loop and still counts")
    func codexAppServerMovedUnderUpdateLoop() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let updatedAppServer = Recorded.process(
            81050, parent: Recorded.codexUpdateLoop.pid, Recorded.codexBinary("0.169.0"),
            ["app-server", "--listen", "unix://", "--managed-daemon"])
        let afterUpdate = [
            Recorded.loginShell, Recorded.codexCLI, Recorded.codexUpdateLoop, updatedAppServer,
            Recorded.codexNodeREPL(parent: updatedAppServer, pid: 81051),
        ]

        #expect(detector.busyAgents(in: SystemSnapshot(processes: afterUpdate, assertions: []), at: Recorded.start) == [])

        let working = afterUpdate + [Recorded.bareCommand(parent: updatedAppServer, pid: 81060)]
        #expect(
            detector.busyAgents(in: SystemSnapshot(processes: working, assertions: []), at: Recorded.start + 10)
                == [BusyAgent(name: "Codex", pid: 81000)])
    }

    // MARK: A tool command that ended between snapshots (#42)

    @Test("a Codex app-server whose reaped-children time grows, with no child seen, is busy through the hold-off")
    func codexCommandEndedBetweenSnapshots() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let codex = [BusyAgent(name: "Codex", pid: 81000)]

        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: 1_000), at: Recorded.start) == [])
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: 1_001), at: Recorded.start + 2) == codex)
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: 1_001), at: Recorded.start + 2 + 299) == codex)
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: 1_001), at: Recorded.start + 2 + 301) == [])
    }

    @Test("an app-server's first reading is only a baseline, whatever its value")
    func codexFirstReadingIsBaseline() {
        for value: UInt64 in [0, 514_000, 175_000_000_000_000] {
            var detector = AgentDetector(watched: WatchedAgent.defaults)
            #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: value), at: Recorded.start) == [], "\(value)")
        }
    }

    @Test("a new app-server on a reused pid starts a new baseline instead of reading as growth")
    func codexReusedHostPIDIsBaseline() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var relaunched = Recorded.codexAppServer
        relaunched.startTime = Recorded.start + 1
        relaunched.reapedChildrenElapsed = 5_000
        let afterRelaunch = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.codexCLI, relaunched, Recorded.codexUpdateLoop], assertions: [])

        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: 1_000), at: Recorded.start) == [])
        #expect(detector.busyAgents(in: afterRelaunch, at: Recorded.start + 2) == [])
    }

    @Test(
        "an unchanged or unreadable reaped-children time adds no activity",
        arguments: [
            [1_000, 1_000, 1_000],
            [1_000, nil, nil],
            [nil, 1_000, 1_000],
            [nil, nil, nil],
            // A nil between two readings breaks the pair, so the next reading is a new baseline.
            [1_000, nil, 2_000],
        ] as [[UInt64?]])
    func codexNoGrowthAddsNothing(readings: [UInt64?]) {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        for (index, value) in readings.enumerated() {
            let busy = detector.busyAgents(in: Self.idleCodex(appServerReaped: value), at: Recorded.start + TimeInterval(2 * index))
            #expect(busy == [], "reading \(index)")
        }
    }

    @Test("an unreadable reading doesn't end a hold-off a running command started")
    func codexUnreadableKeepsHoldOff() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let codex = [BusyAgent(name: "Codex", pid: 81000)]

        #expect(
            detector.busyAgents(
                in: Self.idleCodex(appServerReaped: nil, extra: [Recorded.bareCommand(parent: Recorded.codexAppServer)]),
                at: Recorded.start) == codex)
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: nil), at: Recorded.start + 299) == codex)
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: nil), at: Recorded.start + 301) == [])
    }

    @Test("growth on the Codex CLI or its update loop adds no activity: only the app-server's counts")
    func codexOnlyHostCounts() {
        func snapshot(cli: UInt64, updateLoop loopValue: UInt64) -> SystemSnapshot {
            var codexCLI = Recorded.codexCLI
            codexCLI.reapedChildrenElapsed = cli
            var updateLoop = Recorded.codexUpdateLoop
            updateLoop.reapedChildrenElapsed = loopValue
            var appServer = Recorded.codexAppServer
            appServer.reapedChildrenElapsed = 1_000
            return SystemSnapshot(processes: [Recorded.loginShell, codexCLI, appServer, updateLoop], assertions: [])
        }
        var detector = AgentDetector(watched: WatchedAgent.defaults)

        #expect(detector.busyAgents(in: snapshot(cli: 1_000, updateLoop: 1_000), at: Recorded.start) == [])
        #expect(detector.busyAgents(in: snapshot(cli: 9_000, updateLoop: 1_000), at: Recorded.start + 2) == [])
        #expect(detector.busyAgents(in: snapshot(cli: 9_000, updateLoop: 9_000), at: Recorded.start + 4) == [])
    }

    @Test("Claude Code is unchanged: growth on its own reaped-children time adds no activity")
    func claudeCodeIgnoresReapedChildren() {
        func snapshot(_ value: UInt64) -> SystemSnapshot {
            var claudeCode = Recorded.claudeCode
            claudeCode.reapedChildrenElapsed = value
            return SystemSnapshot(processes: [Recorded.loginShell, claudeCode], assertions: [])
        }
        var detector = AgentDetector(watched: WatchedAgent.defaults)

        #expect(detector.busyAgents(in: snapshot(1_000), at: Recorded.start) == [])
        #expect(detector.busyAgents(in: snapshot(9_000), at: Recorded.start + 2) == [])
    }

    @Test("a Codex turn of commands that all end between snapshots stays busy while one ends within each hold-off")
    func codexTurnOfShortCommands() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let codex = [BusyAgent(name: "Codex", pid: 81000)]
        var reaped: UInt64 = 175_000_000_000_000

        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: reaped), at: Recorded.start) == [])
        // A short command ends just before the next snapshot, then every
        // 250 s; no snapshot ever sees one running.
        for seconds in stride(from: 2, through: 1_500, by: 2) {
            if seconds == 2 || seconds % 250 == 0 { reaped += 514_000 }
            let busy = detector.busyAgents(in: Self.idleCodex(appServerReaped: reaped), at: Recorded.start + TimeInterval(seconds))
            #expect(busy == codex, "\(seconds) s")
        }
        // Once commands stop ending, the hold-off runs out as usual.
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: reaped), at: Recorded.start + 1_500 + 299) == codex)
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: reaped), at: Recorded.start + 1_500 + 301) == [])
    }

    @Test("a reading taken while a command is seen running is still kept as the next baseline")
    func codexReadingKeptWhileCommandRuns() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let codex = [BusyAgent(name: "Codex", pid: 81000)]
        let running = Self.idleCodex(appServerReaped: 1_000, extra: [Recorded.bareCommand(parent: Recorded.codexAppServer)])

        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: 1_000), at: Recorded.start) == [])
        #expect(detector.busyAgents(in: running, at: Recorded.start + 2) == codex)
        // The command ended between readings: growth over the +2 s reading.
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: 2_000), at: Recorded.start + 4) == codex)
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: 2_000), at: Recorded.start + 4 + 299) == codex)
        #expect(detector.busyAgents(in: Self.idleCodex(appServerReaped: 2_000), at: Recorded.start + 4 + 301) == [])
    }

    @Test("with two app-servers in Codex's tree, growth on either one counts")
    func codexSecondHostCounts() {
        func snapshot(first: UInt64, second: UInt64) -> SystemSnapshot {
            var appServer = Recorded.codexAppServer
            appServer.reapedChildrenElapsed = first
            // A self-update's new app-server under the update loop, beside the old one.
            var updatedAppServer = Recorded.process(
                81050, parent: Recorded.codexUpdateLoop.pid, Recorded.codexBinary("0.169.0"),
                ["app-server", "--listen", "unix://", "--managed-daemon"])
            updatedAppServer.reapedChildrenElapsed = second
            return SystemSnapshot(
                processes: [Recorded.loginShell, Recorded.codexCLI, appServer, Recorded.codexUpdateLoop, updatedAppServer],
                assertions: [])
        }
        var detector = AgentDetector(watched: WatchedAgent.defaults)

        #expect(detector.busyAgents(in: snapshot(first: 1_000, second: 1_000), at: Recorded.start) == [])
        #expect(
            detector.busyAgents(in: snapshot(first: 1_000, second: 2_000), at: Recorded.start + 2)
                == [BusyAgent(name: "Codex", pid: 81000)])
    }

    /// Codex at its prompt, its app-server reporting `appServerReaped` as its
    /// reaped children's elapsed time.
    static func idleCodex(appServerReaped: UInt64?, extra: [ProcessRecord] = []) -> SystemSnapshot {
        let processes = Recorded.idleCodex.map { process in
            var process = process
            if process == Recorded.codexAppServer { process.reapedChildrenElapsed = appServerReaped }
            return process
        }
        return SystemSnapshot(processes: [Recorded.loginShell] + processes + extra, assertions: [])
    }

    // MARK: Also keeping the Mac awake

    @Test("other processes' keep-awake requests are listed once per process, named by executable, without our own")
    func otherRequests() {
        let detector = AgentDetector(watched: WatchedAgent.defaults)
        let ours = Recorded.process(90001, parent: 1, "/Applications/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleep")
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.claudeDesktop, Recorded.chatGPTDesktop, ours],
            assertions: [
                PowerAssertion(pid: 3793, type: "PreventUserIdleSystemSleep"),
                PowerAssertion(pid: 3793, type: "PreventUserIdleDisplaySleep"),
                PowerAssertion(pid: 72810, type: "BackgroundTask"),
                PowerAssertion(pid: 90001, type: "PreventUserIdleSystemSleep"),
            ])

        let holders = detector.otherKeepAwakeRequests(in: snapshot, excluding: 90001)

        #expect(holders == [KeepAwakeHolder(pid: 3793, name: "Claude")])
        #expect(holders.map(\.description) == ["Claude"])
    }

    @Test("a request a watched agent launched is listed too, with the agent that launched it")
    func agentsRequestListed() {
        let detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.claudeCode, Recorded.caffeinate(parent: Recorded.claudeCode)],
            assertions: [PowerAssertion(pid: 36350, type: "PreventUserIdleSystemSleep")])

        let holders = detector.otherKeepAwakeRequests(in: snapshot, excluding: 90001)

        #expect(holders == [KeepAwakeHolder(pid: 36350, name: "caffeinate", agent: "Claude Code")])
        #expect(holders.map(\.description) == ["caffeinate (Claude Code)"])
    }

    @Test("a watched agent holding a request itself is named as the agent")
    func agentItselfNamed() {
        let detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.claudeCode],
            assertions: [PowerAssertion(pid: 48962, type: "NoIdleSleepAssertion")])

        #expect(
            detector.otherKeepAwakeRequests(in: snapshot, excluding: 90001).map(\.description) == ["Claude Code"])
    }

    @Test("a holder missing from the process list is named by its pid, and the list is sorted by name")
    func unknownHolder() {
        let detector = AgentDetector(watched: WatchedAgent.defaults)
        let snapshot = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.claudeDesktop],
            assertions: [
                PowerAssertion(pid: 4242, type: "PreventSystemSleep"),
                PowerAssertion(pid: 3793, type: "PreventUserIdleSystemSleep"),
            ])

        #expect(
            detector.otherKeepAwakeRequests(in: snapshot, excluding: 90001).map(\.description) == [
                "Claude", "process 4242",
            ])
    }
}
