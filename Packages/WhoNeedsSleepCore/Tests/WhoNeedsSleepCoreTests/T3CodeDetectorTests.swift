import Foundation
import Testing
import WhoNeedsSleepCore

/// The AgentDetector seam for T3 Code (ADR-0009's #88 amendment): busy only
/// while it holds its own "agents are working" request.
@Suite("Agent detector: T3 Code")
struct T3CodeDetectorTests {
    private let t3Code = [BusyAgent(name: "T3 Code", pid: Recorded.t3CodeServer.pid)]

    /// T3 Code open, plus `extra`; `holding` are the pids holding a
    /// keep-awake request.
    private func snapshot(_ extra: [ProcessRecord] = [], holding: [Int32] = []) -> SystemSnapshot {
        SystemSnapshot(
            processes: Recorded.idleT3Code + extra,
            assertions: holding.map { PowerAssertion(pid: $0, type: "PreventUserIdleSystemSleep") })
    }

    @Test("T3 Code holding its own request is busy, once, as the server that holds it")
    func requestHeld() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)

        let busy = detector.busyAgents(
            in: snapshot([Recorded.t3CodeRequest], holding: [Recorded.t3CodeRequest.pid]), at: Recorded.start)

        #expect(busy == t3Code)
    }

    @Test("T3 Code open with no request is idle")
    func openWithNoRequest() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)

        #expect(detector.busyAgents(in: snapshot(), at: Recorded.start) == [])
    }

    @Test("the server's caffeinate for some other pid, or for none, leaves T3 Code idle", arguments: [
        ["-i"], ["-i", "-t", "300"], ["-i", "-w", "74000"], ["-i", "-w", "740100"], ["-i", "-w", "7401"],
        ["-i", "-w", ""], ["-i", "-w"], ["-i", "74010"], ["-i", "-t", "74010"],
        // Its arguments couldn't be read.
        [],
        // With a command to run, caffeinate ignores -w, and an argument after
        // the command is the command's own.
        ["-i", "-w", "74010", "make"], ["-i", "make", "-w", "74010"], ["-i", "--", "make", "-w", "74010"],
        // Taken as -t's value, not as an option.
        ["-t", "-w", "74010"],
        // Not options caffeinate has: it exits instead of holding a request.
        ["-x", "-w", "74010"], ["--wait", "74010"],
    ])
    func requestForSomethingElse(arguments: [String]) {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var request = Recorded.t3CodeRequest
        request.arguments = arguments

        #expect(detector.busyAgents(in: snapshot([request], holding: [request.pid]), at: Recorded.start) == [])
    }

    @Test("the request counts however caffeinate's options are written", arguments: [
        ["-w", "74010"], ["-w", "74010", "-i"], ["-w74010"], ["-i", "-w74010"], ["-iw", "74010"], ["-iw74010"],
        ["-dis", "-t", "300", "-w", "74010"], ["-t300", "-w", "74010"], ["-i", "-w", "74010", "--"],
    ])
    func requestWrittenOtherWays(arguments: [String]) {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var request = Recorded.t3CodeRequest
        request.arguments = arguments

        #expect(detector.busyAgents(in: snapshot([request], holding: [request.pid]), at: Recorded.start) == t3Code)
    }

    @Test("every release channel's app, and a copy Finder renamed, are T3 Code too", arguments: [
        Recorded.t3CodeBinary("T3 Code"), Recorded.t3CodeBinary("T3 Code (Alpha)"),
        Recorded.t3CodeBinary("T3 Code (Nightly)"),
        "\(Recorded.home)/.Trash/T3 Code (Beta) 10.22.33 AM.app/Contents/MacOS/T3 Code (Beta)",
    ])
    func otherAppPaths(path: String) {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var server = Recorded.t3CodeServer
        server.executablePath = path

        let busy = detector.busyAgents(
            in: SystemSnapshot(
                processes: [Recorded.t3CodeApp, server, Recorded.t3CodeRequest],
                assertions: [PowerAssertion(pid: Recorded.t3CodeRequest.pid, type: "PreventUserIdleSystemSleep")]),
            at: Recorded.start)

        #expect(busy == t3Code)
    }

    @Test("a server that outlived the app still counts while it holds the request")
    func serverOutlivesApp() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var server = Recorded.t3CodeServer
        server.parentPID = 1

        let busy = detector.busyAgents(
            in: SystemSnapshot(
                processes: [server, Recorded.t3CodeRequest],
                assertions: [PowerAssertion(pid: Recorded.t3CodeRequest.pid, type: "PreventUserIdleSystemSleep")]),
            at: Recorded.start)

        #expect(busy == t3Code)
    }

    @Test("a caffeinate started in one of its terminals leaves T3 Code idle, even one waiting on the server")
    func requestFromTerminal() {
        for arguments in [["-i"], ["-i", "-w", "74040"], ["-i", "-w", "74010"]] {
            var detector = AgentDetector(watched: WatchedAgent.defaults)
            let request = Recorded.process(74060, parent: Recorded.t3CodeTerminal.pid, "/usr/bin/caffeinate", arguments)

            #expect(
                detector.busyAgents(in: snapshot([request], holding: [request.pid]), at: Recorded.start) == [],
                "\(arguments)")
        }
    }

    @Test("a caffeinate started by a Claude Code session in T3 Code makes only Claude Code busy")
    func requestFromAgentSession() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var session = Recorded.claudeCode
        session.parentPID = Recorded.t3CodeServer.pid
        let request = Recorded.caffeinate(parent: session)

        #expect(
            detector.busyAgents(in: snapshot([session, request], holding: [request.pid]), at: Recorded.start)
                == [BusyAgent(name: "Claude Code", pid: session.pid)])
    }

    @Test("a busy session anywhere under a busy T3 Code says which T3 Code runs it, and one outside doesn't")
    func sessionRunByT3Code() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var session = Recorded.claudeCode
        session.pid = 74100
        session.parentPID = Recorded.t3CodeServer.pid
        var inTerminal = session
        inTerminal.pid = 74200
        inTerminal.parentPID = Recorded.t3CodeTerminal.pid
        let sessions = [session, inTerminal, Recorded.claudeCode]
        let commands = sessions.enumerated().map { index, agent in
            Recorded.claudeShell(parent: agent, command: "make", pid: 37763 + Int32(index))
        }

        let busy = detector.busyAgents(
            in: snapshot(sessions + commands + [Recorded.t3CodeRequest], holding: [Recorded.t3CodeRequest.pid]),
            at: Recorded.start)

        #expect(busy.map(\.pid) == [74100, 74200, Recorded.claudeCode.pid, Recorded.t3CodeServer.pid])
        #expect(busy.map(\.runBy) == [t3Code, t3Code, [], []])
    }

    @Test("a request held by the app, the server, a dev server or an orphaned helper leaves T3 Code idle")
    func otherRequestsInTree() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let devServer = Recorded.process(74070, parent: Recorded.t3CodeServer.pid, "\(Recorded.nodeBin)/node", ["vite"])
        let holding = Recorded.idleT3Code.map(\.pid) + [devServer.pid]

        #expect(detector.busyAgents(in: snapshot([devServer], holding: holding), at: Recorded.start) == [])
    }

    @Test("a caffeinate waiting on the server that isn't its child, or isn't caffeinate, leaves T3 Code idle")
    func requestNotItsOwn() {
        var orphan = Recorded.t3CodeRequest
        orphan.parentPID = 1
        var fromApp = Recorded.t3CodeRequest
        fromApp.parentPID = Recorded.t3CodeApp.pid
        var lookalike = Recorded.t3CodeRequest
        lookalike.executablePath = "\(Recorded.home)/bin/caffeinate"
        for request in [orphan, fromApp, lookalike] {
            var detector = AgentDetector(watched: WatchedAgent.defaults)
            #expect(
                detector.busyAgents(in: snapshot([request], holding: [request.pid]), at: Recorded.start) == [],
                "\(request)")
        }
    }

    @Test("the server's caffeinate counts only while it holds a keep-awake request")
    func caffeinateWithoutRequest() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let processes = Recorded.idleT3Code + [Recorded.t3CodeRequest]

        #expect(detector.busyAgents(in: SystemSnapshot(processes: processes, assertions: []), at: Recorded.start) == [])
        let diskOnly = [PowerAssertion(pid: Recorded.t3CodeRequest.pid, type: "PreventDiskIdle")]
        #expect(detector.busyAgents(in: SystemSnapshot(processes: processes, assertions: diskOnly), at: Recorded.start) == [])
    }

    @Test("a Codex run in T3 Code is busy, as T3 Code, while the request is held")
    func codexRun() {
        let codex = Recorded.process(74080, parent: Recorded.t3CodeServer.pid, Recorded.codexBinary("0.167.0"), ["app-server"])
        let run = [codex, Recorded.bareCommand(parent: codex)]
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        #expect(
            detector.busyAgents(
                in: snapshot(run + [Recorded.t3CodeRequest], holding: [Recorded.t3CodeRequest.pid]), at: Recorded.start)
                == t3Code)

        // With T3 Code's own setting off there is no request to see.
        var settingOff = AgentDetector(watched: WatchedAgent.defaults)
        #expect(settingOff.busyAgents(in: snapshot(run), at: Recorded.start) == [])
    }

    @Test("after the request ends, T3 Code stays busy for its 90 s hold-off, then is idle")
    func holdOff() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        let working = snapshot([Recorded.t3CodeRequest], holding: [Recorded.t3CodeRequest.pid])

        #expect(detector.busyAgents(in: working, at: Recorded.start) == t3Code)
        #expect(detector.busyAgents(in: working, at: Recorded.start + 600) == t3Code)
        #expect(detector.busyAgents(in: snapshot(), at: Recorded.start + 600 + 89) == t3Code)
        #expect(detector.busyAgents(in: snapshot(), at: Recorded.start + 600 + 91) == [])
    }

    @Test("a new server on a finished one's pid starts idle, even beside the old one's leftover request")
    func reusedServerPID() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var newServer = Recorded.t3CodeServer
        newServer.startTime = Recorded.start + 1
        var leftover = Recorded.t3CodeRequest
        leftover.parentPID = 1

        #expect(
            detector.busyAgents(
                in: snapshot([Recorded.t3CodeRequest], holding: [Recorded.t3CodeRequest.pid]), at: Recorded.start) == t3Code)
        #expect(
            detector.busyAgents(
                in: SystemSnapshot(
                    processes: [Recorded.t3CodeApp, newServer, leftover],
                    assertions: [PowerAssertion(pid: leftover.pid, type: "PreventUserIdleSystemSleep")]),
                at: Recorded.start + 2) == [])
    }

    @Test("a server whose executable path can't be read isn't recognised, so it's idle at once")
    func unreadableServerPath() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var unreadable = Recorded.t3CodeServer
        unreadable.executablePath = ""
        let assertions = [PowerAssertion(pid: Recorded.t3CodeRequest.pid, type: "PreventUserIdleSystemSleep")]

        #expect(
            detector.busyAgents(
                in: snapshot([Recorded.t3CodeRequest], holding: [Recorded.t3CodeRequest.pid]), at: Recorded.start) == t3Code)
        #expect(
            detector.busyAgents(
                in: SystemSnapshot(processes: [Recorded.t3CodeApp, unreadable, Recorded.t3CodeRequest], assertions: assertions),
                at: Recorded.start + 2) == [])
    }

    @Test("one reading of the request's arguments that fails is bridged by the hold-off")
    func argumentsUnreadableOnce() {
        var detector = AgentDetector(watched: WatchedAgent.defaults)
        var unreadable = Recorded.t3CodeRequest
        unreadable.arguments = []

        #expect(
            detector.busyAgents(
                in: snapshot([Recorded.t3CodeRequest], holding: [Recorded.t3CodeRequest.pid]), at: Recorded.start) == t3Code)
        #expect(
            detector.busyAgents(in: snapshot([unreadable], holding: [unreadable.pid]), at: Recorded.start + 2) == t3Code)
    }

    @Test("in the menu's list, a request in T3 Code's tree names the agent that launched it, before T3 Code")
    func alsoKeepingAwake() {
        let detector = AgentDetector(watched: WatchedAgent.defaults)
        var session = Recorded.claudeCode
        session.parentPID = Recorded.t3CodeServer.pid
        let sessionRequest = Recorded.caffeinate(parent: session)

        let holders = detector.otherKeepAwakeRequests(
            in: snapshot(
                [Recorded.t3CodeRequest, session, sessionRequest], holding: [Recorded.t3CodeRequest.pid, sessionRequest.pid]),
            excluding: 90001)

        #expect(holders.map(\.description) == ["caffeinate (Claude Code)", "caffeinate (T3 Code)"])
    }
}
