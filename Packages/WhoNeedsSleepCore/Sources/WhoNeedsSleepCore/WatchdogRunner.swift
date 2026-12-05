import AppKit
import Darwin
import Foundation
import os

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
    private let listener = NSXPCListener(machServiceName: WatchdogService.machServiceName)
    private var listenerDelegate: ListenerDelegate?
    private var exitSource: (any DispatchSourceProcess)?
    private var watchedPID: Int32?
    private var timer: (any DispatchSourceTimer)?

    /// `watchdogExecutable` is the watchdog's own executable; the app is
    /// found from the bundle around it.
    public init(
        journal: any ArmingJournal, openLidGuard: @escaping @Sendable () -> (any LidGuard)?, watchdogExecutable: URL
    ) {
        self.journal = journal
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
            journal: FileArmingJournal.standard(), openLidGuard: openLidGuard, watchdogExecutable: executable)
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

    /// A running process's executable, or nil once it's gone.
    nonisolated static func executable(of pid: Int32) -> URL? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    /// Listens and runs until launchd stops it.
    public func run() -> Never {
        if !lidGuard.canDisarm {
            Self.logger.error("can't reach macOS power management; heartbeats will say the watchdog can't disarm")
        }
        if appBundle == nil {
            Self.logger.error("not inside the app bundle, so it can't hear from or relaunch the app")
        } else if appExecutable == nil {
            Self.logger.error("the app bundle's Info.plist names no executable, so it can't hear from the app")
        }
        let delegate = ListenerDelegate(runner: self, appExecutable: appExecutable)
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
            return kill(pid)
        case .relaunch:
            relaunch()
            return []
        case .disarm:
            return disarm()
        case .checkJournal:
            // Read the same way as for an exit; unreadable counts as armed.
            let journalFound = journal.recordsArming()
            if journalFound {
                Self.logger.error("the app went silent after saying it isn't armed, and the journal says it armed or can't be read")
            }
            return [.journalChecked(journalFound: journalFound)]
        }
    }

    /// SIGKILLs the hung app, but only if `pid` is still the app: a process
    /// that's gone, or a reused pid, counts as the app having exited.
    private func kill(_ pid: Int32) -> [Watchdog.Event] {
        guard Self.isApp(Self.executable(of: pid), appExecutable: appExecutable) else {
            Self.logger.notice("the app (\(pid)) is gone; counting it as exited")
            return [.appExited(pid: pid, journalFound: journal.recordsArming())]
        }
        Self.logger.error("no heartbeat from the app (\(pid)); killing it")
        guard Darwin.kill(pid, SIGKILL) == 0 else {
            let error = errno
            Self.logger.error("couldn't kill the app (\(pid)): errno \(error)")
            // Gone already; otherwise the kill wait relaunches anyway.
            return error == ESRCH ? [.appExited(pid: pid, journalFound: journal.recordsArming())] : []
        }
        return []
    }

    private func relaunch() {
        guard let appBundle else {
            Self.logger.error("can't relaunch the app: not inside its bundle")
            return
        }
        Self.logger.notice("relaunching the app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: appBundle, configuration: configuration) { _, error in
            if let error {
                Self.logger.error("couldn't relaunch the app: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Clears the flag unconditionally (ADR-0007).
    private func disarm() -> [Watchdog.Event] {
        guard lidGuard.disarm() else {
            Self.logger.error("couldn't clear the lid-sleep flag; retrying")
            return [.disarmFailed]
        }
        Self.logger.notice("disarmed: the app didn't recover")
        return []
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
private final class ListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    private nonisolated static let logger = Logger(subsystem: "dev.who-needs-sleep.watchdog", category: "watchdog")
    private let runner: WatchdogRunner
    private let appExecutable: URL?

    init(runner: WatchdogRunner, appExecutable: URL?) {
        self.runner = runner
        self.appExecutable = appExecutable
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let pid = connection.processIdentifier
        let executable = WatchdogRunner.executable(of: pid)
        guard WatchdogRunner.isApp(executable, appExecutable: appExecutable) else {
            Self.logger.error(
                "refused a connection from \(pid) (\(executable?.path ?? "unknown", privacy: .public)): not this bundle's app")
            return false
        }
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
