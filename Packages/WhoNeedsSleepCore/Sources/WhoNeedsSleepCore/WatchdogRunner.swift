import AppKit
import Darwin
import Foundation
import os

/// How the watchdog reads and kills processes: a seam, so tests can fake the
/// kill decisions without touching a real process (#76).
public protocol WatchdogProcesses: Sendable {
    /// A running process's executable, or nil once it's gone.
    func executable(of pid: Int32) -> URL?
    /// Sends SIGKILL to `pid`. Nil when it was sent, otherwise the errno.
    func sigkill(_ pid: Int32) -> Int32?
}

/// The real processes, through `proc_pidpath` and `kill(2)`. Unlike the
/// snapshot's, this path never falls back to the one a process was started by:
/// that's what the process was started as, not proof of what it is, and a
/// process is heard or killed only on proof.
public struct SystemProcesses: WatchdogProcesses {
    public init() {}

    public func executable(of pid: Int32) -> URL? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    public func sigkill(_ pid: Int32) -> Int32? {
        Darwin.kill(pid, SIGKILL) == 0 ? nil : errno
    }
}

/// The watchdog executable's main loop (ADR-0003): it listens for the app's
/// heartbeat over XPC, watches the app's process for an exit, and carries out
/// what the `Watchdog` state machine decides. A thin adapter; the decisions
/// are all `Watchdog`'s.
///
/// It opens its own connection to `IOPMrootDomain` at start, because the flag
/// is kernel state no process owns: a dead app leaves it set, and only another
/// clear removes it. Opening changes nothing; only a disarm touches the flag.
@MainActor
public final class WatchdogRunner {
    private nonisolated static let logger = Logger(subsystem: "dev.who-needs-sleep.watchdog", category: "watchdog")

    private var watchdog: Watchdog
    private let journal: any ArmingJournal
    private let lidGuard: WatchdogLidGuard
    private let appBundle: URL?
    /// The app's executable in the bundle the watchdog ships in: the only
    /// process it hears from or kills.
    private let appExecutable: URL?
    private let processes: any WatchdogProcesses
    /// Never waits for the disk, so it can't delay a kill or a disarm.
    private let events: EventLog
    private let listener = NSXPCListener(machServiceName: WatchdogService.machServiceName)
    private var listenerDelegate: ListenerDelegate?
    private var exitSource: (any DispatchSourceProcess)?
    private var watchedPID: Int32?
    private var timer: (any DispatchSourceTimer)?

    /// `watchdogExecutable` is the watchdog's own executable; the app is
    /// found from the bundle around it.
    public init(
        journal: any ArmingJournal, openLidGuard: @escaping @Sendable () -> (any LidGuard)?, watchdogExecutable: URL,
        events: EventLog, processes: any WatchdogProcesses = SystemProcesses()
    ) {
        self.journal = journal
        self.events = events
        self.processes = processes
        appBundle = Self.appBundle(containing: watchdogExecutable)
        appExecutable = Self.appExecutable(forWatchdogAt: watchdogExecutable)
        lidGuard = WatchdogLidGuard(open: openLidGuard)
        watchdog = Watchdog(journalFound: journal.recordsArming(), at: UptimeClock.now())
    }

    /// The watchdog as shipped in the app bundle.
    public static func standard() -> WatchdogRunner {
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        // Every open after the first is a reopen of a lost connection.
        let openLidGuard: @Sendable () -> (any LidGuard)? = {
            guard let opened = try? ClamshellFlagLidGuard() else { return nil }
            logger.notice("opened a lid-guard connection to macOS power management")
            return opened
        }
        return WatchdogRunner(
            journal: FileArmingJournal.standard(), openLidGuard: openLidGuard, watchdogExecutable: executable,
            events: .watchdog())
    }

    /// The `.app` around an executable in its `Contents/MacOS`, or nil.
    public nonisolated static func appBundle(containing executable: URL) -> URL? {
        let macOS = executable.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", bundle.pathExtension == "app"
        else { return nil }
        return bundle
    }

    /// The executable an app bundle's Info.plist names, or nil. Read from the
    /// file, not `Bundle`: the watchdog lives in the app's `Contents/MacOS`,
    /// so `Bundle(url:)` hands back its own main bundle, whose executable is
    /// the watchdog.
    public nonisolated static func appExecutable(inBundle bundle: URL) -> URL? {
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        guard let data = try? Data(contentsOf: contents.appendingPathComponent("Info.plist")),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let name = info["CFBundleExecutable"] as? String, !name.isEmpty, !name.contains("/")
        else { return nil }
        return contents.appendingPathComponent("MacOS", isDirectory: true).appendingPathComponent(name)
    }

    /// The app's executable for a watchdog at `executable`: the one named by
    /// the bundle the watchdog ships in, or nil outside a bundle.
    public nonisolated static func appExecutable(forWatchdogAt executable: URL) -> URL? {
        appBundle(containing: executable).flatMap(appExecutable(inBundle:))
    }

    /// Whether a process's executable is the app's. Nil on either side never
    /// matches, so an unreadable process is never trusted or killed.
    public nonisolated static func isApp(_ executable: URL?, appExecutable: URL?) -> Bool {
        guard let executable, let appExecutable else { return false }
        return executable.resolvingSymlinksInPath().standardizedFileURL.path
            == appExecutable.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Whether the watchdog takes a new connection from `pid`: only from the
    /// app in its own bundle, and only when its peer check admits it, which
    /// sets the code-signing requirement on a build with a Team ID (#77). The
    /// path check comes first and stays in every build: the requirement can't
    /// tell two copies of the app apart.
    package nonisolated static func accepts(
        _ connection: some PeerConnection, from pid: Int32, executable: URL?, appExecutable: URL?,
        peerCheck: WatchdogPeerCheck
    ) -> Bool {
        guard isApp(executable, appExecutable: appExecutable) else {
            logger.error(
                "refused a connection from \(pid) (\(executable?.path ?? "unknown", privacy: .public)): not this bundle's app")
            return false
        }
        guard peerCheck.admit(connection) else {
            var why = "its peer check refuses it"
            if case .refuse(let refusal) = peerCheck { why = refusal.description }
            logger.error("refused a connection from \(pid): \(why, privacy: .public)")
            return false
        }
        return true
    }

    /// What came of killing a hung app.
    public enum KillOutcome: Sendable, Equatable {
        /// The pid is gone, or is no longer the app, so nothing was sent.
        case notTheApp
        /// SIGKILL was sent. The exit is seen, or the kill wait relaunches.
        case killed
        /// SIGKILL found no such process (`ESRCH`).
        case alreadyGone
        /// SIGKILL failed some other way; the kill wait relaunches anyway.
        case failed(errno: Int32)

        /// Whether it counts as the app's exit at once.
        public var countsAsExited: Bool {
            switch self {
            case .notTheApp, .alreadyGone: true
            case .killed, .failed: false
            }
        }
    }

    /// SIGKILLs the hung app, but only if `pid` is still the app: a process
    /// that's gone, or a reused pid, counts as the app having exited.
    public nonisolated static func kill(
        _ pid: Int32, appExecutable: URL?, processes: any WatchdogProcesses
    ) -> KillOutcome {
        guard isApp(processes.executable(of: pid), appExecutable: appExecutable) else { return .notTheApp }
        switch processes.sigkill(pid) {
        case nil: return .killed
        case ESRCH: return .alreadyGone
        case let error?: return .failed(errno: error)
        }
    }

    /// Listens and runs until launchd stops it.
    public func run() -> Never {
        let version = BundleVersion.main
        events.record(.watchdogStarted(version: version.version, build: version.build, pid: getpid()))
        events.startTrimming()
        if !lidGuard.canDisarm {
            Self.logger.error("can't reach macOS power management; heartbeats will say the watchdog can't disarm")
        }
        if appBundle == nil {
            Self.logger.error("not inside the app bundle, so it can't hear from or relaunch the app")
        } else if appExecutable == nil {
            Self.logger.error("the app bundle's Info.plist names no executable, so it can't hear from the app")
        }
        let peerCheck = WatchdogPeerCheck(
            own: WatchdogIdentity.readOwn(), peer: appExecutable.flatMap(WatchdogIdentity.read(executableAt:)))
        switch peerCheck {
        case .codeSignature(let team, _):
            Self.logger.notice("requiring code signature \(team, privacy: .public) of the app, on top of the path check")
        case .adHoc:
            Self.logger.notice("ad-hoc build: path check only")
        case .refuse(let refusal):
            Self.logger.error("refusing every connection: \(refusal.description, privacy: .public)")
        }
        let delegate = ListenerDelegate(
            runner: self, appExecutable: appExecutable, processes: processes, peerCheck: peerCheck)
        listenerDelegate = delegate
        listener.delegate = delegate
        listener.resume()
        rescheduleTimer()
        RunLoop.main.run()
        fatalError("the main run loop ended")
    }

    /// A heartbeat from the app's process `pid`. Returns the reply: whether
    /// the watchdog could disarm, reopening its connection first if needed,
    /// and only if the state machine heard the heartbeat (#71).
    fileprivate func heard(armed: Bool, pid: Int32) -> Bool {
        let hearing = watchdog.hear(armed: armed, pid: pid, at: UptimeClock.now())
        if hearing == .dropped {
            Self.logger.notice("dropped a heartbeat from \(pid), an app the watchdog isn't tracking; replying that it can't disarm")
        }
        followAppProcess()
        // Read on every heartbeat, dropped ones too, for its reconnect (ADR-0007): don't put it behind `&&`.
        return Watchdog.reply(to: hearing, canDisarm: lidGuard.canDisarm)
    }

    /// Hands an event to the state machine and carries out its actions,
    /// including any events those actions lead to.
    private func feed(_ event: Watchdog.Event) {
        var pending = [event]
        while !pending.isEmpty {
            let next = pending.removeFirst()
            for action in watchdog.handle(next, at: UptimeClock.now()) {
                pending += perform(action)
            }
        }
        followAppProcess()
    }

    /// Watches the exit of the process the state machine now tracks, and
    /// times its next deadline.
    private func followAppProcess() {
        if watchdog.appPID != watchedPID { watchExit(of: watchdog.appPID) }
        rescheduleTimer()
    }

    /// Returns any event the action itself produced.
    private func perform(_ action: Watchdog.Action) -> [Watchdog.Event] {
        switch action {
        case .kill(let pid):
            return killApp(pid)
        case .relaunch(let retry):
            relaunch(retry: retry)
            return []
        case .disarm(let cause):
            return disarm(cause)
        case .checkJournal:
            // Read the same way as for an exit; unreadable counts as armed.
            let journalFound = journal.recordsArming()
            if journalFound {
                Self.logger.error("the app went silent after saying it isn't armed, and the journal says it armed or can't be read")
            }
            return [.journalChecked(journalFound: journalFound)]
        }
    }

    /// Kills the hung app; a kill that finds it gone is its exit.
    private func killApp(_ pid: Int32) -> [Watchdog.Event] {
        let outcome = Self.kill(pid, appExecutable: appExecutable, processes: processes)
        events.record(.appKill(pid: pid, outcome))
        switch outcome {
        case .notTheApp:
            Self.logger.notice("the app (\(pid)) is gone; counting it as exited")
        case .killed:
            Self.logger.error("no heartbeat from the app (\(pid)); killed it")
        case .alreadyGone:
            Self.logger.error("no heartbeat from the app (\(pid)); it was gone before the kill landed (errno \(ESRCH))")
        case .failed(let error):
            // The kill wait relaunches anyway.
            Self.logger.error("no heartbeat from the app (\(pid)); couldn't kill it: errno \(error)")
        }
        return outcome.countsAsExited ? [.appExited(pid: pid, journalFound: journal.recordsArming())] : []
    }

    private func relaunch(retry: Bool) {
        guard let appBundle else {
            Self.logger.error("can't relaunch the app: not inside its bundle")
            return
        }
        if retry {
            // Grep for this line in the hand check: LaunchServices may have
            // handed back the dying app the first time (#76).
            Self.logger.error("no heartbeat \(Int(Watchdog.relaunchRetry)) s after relaunching the app; relaunching it once more")
        } else {
            Self.logger.notice("relaunching the app")
        }
        events.record(.relaunch(retry: retry))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        // Never a second copy: one would exit while the dying app holds the
        // single-instance lock (ADR-0014). A second open of a running app
        // does nothing.
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false
        // Diagnostics only: nothing decides on what LaunchServices answers.
        // The grace's retry covers a relaunch that started nothing.
        // `@Sendable`, so it doesn't inherit the main actor: LaunchServices
        // calls it on a queue of its own.
        NSWorkspace.shared.openApplication(at: appBundle, configuration: configuration) { @Sendable [events] app, error in
            if let error {
                let code = error as NSError
                events.record(.relaunchFailed(domain: code.domain, code: code.code))
                Self.logger.error("couldn't relaunch the app: \(String(describing: error), privacy: .public)")
            } else if let app {
                Self.logger.notice("relaunch opened the app as \(app.processIdentifier), terminated: \(app.isTerminated)")
            } else {
                Self.logger.error("relaunch returned neither an app nor an error")
            }
        }
    }

    /// Clears the flag unconditionally (ADR-0007).
    private func disarm(_ cause: Watchdog.DisarmCause) -> [Watchdog.Event] {
        let cleared = lidGuard.disarm()
        if let event = LogEvent.watchdogDisarm(cause, cleared: cleared) { events.record(event) }
        guard cleared else {
            Self.logger.error("\(Self.clearFailedLine(cause), privacy: .public)")
            return [.disarmFailed]
        }
        Self.logger.notice("\(Self.disarmedLine(cause), privacy: .public)")
        return []
    }

    /// The log line for a disarm that cleared the flag, one per cause (#75).
    public nonisolated static func disarmedLine(_ cause: Watchdog.DisarmCause) -> String {
        switch cause {
        case .relaunchGrace:
            "disarmed: no heartbeat within \(Int(Watchdog.grace)) s of relaunching the app"
        case .crashLoop:
            "disarmed instead of relaunching: the app was already relaunched \(Watchdog.crashLoopLimit) times "
                + "in \(Int(Watchdog.crashLoopWindow / 60)) minutes (a crash loop)"
        case .startUpGrace:
            "disarmed: the watchdog started with the journal saying the app armed, "
                + "and no heartbeat came within \(Int(Watchdog.grace)) s"
        case .disarmRetry:
            "disarmed on a retry, after a clear of the lid-sleep flag failed"
        }
    }

    /// The log line for a disarm that couldn't clear the flag, naming its
    /// cause: the retry's own line doesn't (#75).
    public nonisolated static func clearFailedLine(_ cause: Watchdog.DisarmCause) -> String {
        let after =
            switch cause {
            case .relaunchGrace: "no heartbeat within \(Int(Watchdog.grace)) s of relaunching the app"
            case .crashLoop: "a crash loop"
            case .startUpGrace: "no heartbeat within \(Int(Watchdog.grace)) s of the watchdog starting with a journal"
            case .disarmRetry: "a failed clear, again"
            }
        return "couldn't clear the lid-sleep flag after \(after); retrying"
    }

    /// Watches the process the state machine tracks, or nothing.
    private func watchExit(of pid: Int32?) {
        exitSource?.cancel()
        exitSource = nil
        watchedPID = pid
        guard let pid else { return }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.watchedPID == pid else { return }
                self.feed(.appExited(pid: pid, journalFound: self.journal.recordsArming()))
            }
        }
        source.resume()
        exitSource = source
    }

    private func rescheduleTimer() {
        timer?.cancel()
        timer = nil
        guard let deadline = watchdog.nextDeadline else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        // `DispatchTime` pauses while the Mac sleeps, like `UptimeClock`.
        source.schedule(deadline: .now() + max(0, deadline - UptimeClock.now()))
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.feed(.tick) }
        }
        source.resume()
        timer = source
    }
}

/// Accepts connections only from the app in the watchdog's own bundle, so no
/// other process (another copy of the app included) can heartbeat. Each
/// heartbeat goes to the runner with the connection's pid.
///
/// When the build has a Team ID, the app must also meet a code-signing
/// requirement, which XPC checks on every message, so a process that execs
/// the app binary after connecting is caught too (#77). The path check stays:
/// the requirement can't tell two copies of the app apart.
private final class ListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    private let runner: WatchdogRunner
    private let appExecutable: URL?
    private let processes: any WatchdogProcesses
    private let peerCheck: WatchdogPeerCheck

    init(runner: WatchdogRunner, appExecutable: URL?, processes: any WatchdogProcesses, peerCheck: WatchdogPeerCheck) {
        self.runner = runner
        self.appExecutable = appExecutable
        self.processes = processes
        self.peerCheck = peerCheck
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let pid = connection.processIdentifier
        guard
            WatchdogRunner.accepts(
                connection, from: pid, executable: processes.executable(of: pid), appExecutable: appExecutable,
                peerCheck: peerCheck)
        else { return false }
        connection.exportedInterface = NSXPCInterface(with: WatchdogHeartbeat.self)
        connection.exportedObject = HeartbeatReceiver(pid: pid, runner: runner)
        connection.resume()
        return true
    }
}

private final class HeartbeatReceiver: NSObject, WatchdogHeartbeat, Sendable {
    private let pid: Int32
    private let runner: WatchdogRunner

    init(pid: Int32, runner: WatchdogRunner) {
        self.pid = pid
        self.runner = runner
    }

    func heartbeat(armed: Bool, reply: @escaping @Sendable (Bool) -> Void) {
        let pid = pid
        let runner = runner
        // Replied from the main queue, so a reply proves the state machine's
        // thread is running, not just XPC's.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { reply(runner.heard(armed: armed, pid: pid)) }
        }
    }
}
