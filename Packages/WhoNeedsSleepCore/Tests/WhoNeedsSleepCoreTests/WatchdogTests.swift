import Foundation
import Testing
import WhoNeedsSleepCore

/// The Watchdog seam (ADR-0003): heartbeats, app exits and timer ticks in,
/// relaunch, kill and disarm out. Times are uptime seconds from a fake clock.
@Suite("Watchdog")
struct WatchdogTests {
    let app: Int32 = 4242
    let start: Uptime = 1_000

    /// A watchdog that has heard the app say it's armed.
    func watching() -> Watchdog {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: true, pid: app), at: start)
        return watchdog
    }

    @Test("the app exiting while armed relaunches it at once")
    func crashRelaunches() {
        var watchdog = watching()

        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 4) == [.relaunch])
    }

    @Test("the app exiting with its journal cleared is a normal quit, even if its last heartbeat said armed")
    func quitDoesNotRelaunch() {
        var watchdog = watching()

        #expect(watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 4) == [])
    }

    @Test("the app exiting disarmed with a journal left behind relaunches, since it may have armed unheard")
    func exitWithJournalRelaunches() {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: false, pid: app), at: start)

        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 4) == [.relaunch])
    }

    @Test("heartbeats keep coming, so nothing happens")
    func steadyHeartbeats() {
        var watchdog = watching()

        for beat in 1...6 {
            #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + Uptime(beat) * 10) == [])
            #expect(watchdog.handle(.tick, at: start + Uptime(beat) * 10 + 5) == [])
        }
    }

    @Test("a heartbeat missed for 25 s means the app hung, so it's killed")
    func hangKills() {
        var watchdog = watching()

        #expect(watchdog.nextDeadline == start + Watchdog.missedHeartbeat)
        #expect(watchdog.handle(.tick, at: start + 24) == [])
        #expect(watchdog.handle(.tick, at: start + 25) == [.kill(pid: app)])
    }

    @Test("a killed app is relaunched as soon as it exits")
    func killedAppRelaunchesOnExit() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)

        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 25.1) == [.relaunch])
    }

    @Test("a killed app that hasn't been seen to exit is relaunched after 2 s anyway")
    func killedAppRelaunchesAfterWait() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)

        #expect(watchdog.nextDeadline == start + 25 + Watchdog.killWait)
        #expect(watchdog.handle(.tick, at: start + 26) == [])
        #expect(watchdog.handle(.tick, at: start + 27) == [.relaunch])
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 27.5) == [])
    }

    @Test("a late heartbeat from the killed app doesn't call off the relaunch")
    func killedAppHeartbeatIgnored() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 25.5) == [])
        #expect(watchdog.handle(.tick, at: start + 27) == [.relaunch])
    }

    @Test("while the app is disarmed a silent heartbeat isn't a hang")
    func disarmedSilenceIgnored() {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: false, pid: app), at: start)

        #expect(watchdog.nextDeadline == nil)
        #expect(watchdog.handle(.tick, at: start + 600) == [])
    }

    /// A watchdog that has just relaunched a crashed app.
    func relaunched(at time: Uptime) -> Watchdog {
        var watchdog = watching()
        _ = watchdog.handle(.appExited(pid: app, journalFound: true), at: time)
        return watchdog
    }

    @Test("no heartbeat within 20 s of a relaunch disarms")
    func graceExpiryDisarms() {
        var watchdog = relaunched(at: start + 4)

        #expect(watchdog.nextDeadline == start + 4 + Watchdog.grace)
        #expect(watchdog.handle(.tick, at: start + 23) == [])
        #expect(watchdog.handle(.tick, at: start + 24) == [.disarm])
        #expect(watchdog.nextDeadline == nil)
        #expect(watchdog.handle(.tick, at: start + 60) == [])
    }

    @Test("the relaunched app heartbeating armed within the grace keeps it armed and watched")
    func relaunchedAppResumes() {
        var watchdog = relaunched(at: start + 4)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: start + 10) == [])
        #expect(watchdog.handle(.tick, at: start + 24) == [])
        #expect(watchdog.handle(.tick, at: start + 35) == [.kill(pid: 5151)])
    }

    @Test("the relaunched app heartbeating disarmed has cleaned up itself, so nothing more is done")
    func relaunchedAppDisarmedItself() {
        var watchdog = relaunched(at: start + 4)

        #expect(watchdog.handle(.heartbeat(armed: false, pid: 5151), at: start + 10) == [])
        #expect(watchdog.handle(.tick, at: start + 60) == [])
    }

    @Test("starting with a journal waits 20 s for a heartbeat, then disarms")
    func journalAtStartWaitsThenDisarms() {
        var watchdog = Watchdog(journalFound: true, at: start)

        #expect(watchdog.nextDeadline == start + Watchdog.grace)
        #expect(watchdog.handle(.tick, at: start + 19) == [])
        #expect(watchdog.handle(.tick, at: start + 20) == [.disarm])
    }

    @Test("starting with a journal and hearing the app arms the watch as usual")
    func journalAtStartThenHeartbeat() {
        var watchdog = Watchdog(journalFound: true, at: start)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 3) == [])
        #expect(watchdog.handle(.tick, at: start + 20) == [])
    }

    @Test("starting without a journal has nothing to watch")
    func noJournalAtStart() {
        let watchdog = Watchdog(journalFound: false, at: start)

        #expect(watchdog.nextDeadline == nil)
    }

    @Test("a disarm that fails is retried every second until it succeeds")
    func failedDisarmRetries() {
        var watchdog = relaunched(at: start + 4)
        _ = watchdog.handle(.tick, at: start + 24)

        #expect(watchdog.handle(.disarmFailed, at: start + 24) == [])
        #expect(watchdog.nextDeadline == start + 24 + Watchdog.disarmRetry)
        #expect(watchdog.handle(.tick, at: start + 25) == [.disarm])
        #expect(watchdog.handle(.tick, at: start + 30) == [])
    }

    @Test("an armed heartbeat stops a disarm retry: the app is back and re-applies")
    func heartbeatStopsDisarmRetry() {
        var watchdog = relaunched(at: start + 4)
        _ = watchdog.handle(.tick, at: start + 24)
        _ = watchdog.handle(.disarmFailed, at: start + 24)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: start + 24.5) == [])
        #expect(watchdog.handle(.tick, at: start + 25) == [])
    }

    /// Crashes the armed app and lets the relaunched one heartbeat, `times`
    /// times, 30 s apart from `from`. Returns when the last crash happened.
    func crashAndRecover(_ watchdog: inout Watchdog, times: Int, from: Uptime) -> Uptime {
        var time = from
        for _ in 0..<times {
            time += 30
            #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: time) == [.relaunch])
            _ = watchdog.handle(.heartbeat(armed: true, pid: app), at: time + 3)
        }
        return time
    }

    @Test("a 4th relaunch due within 5 minutes is a crash loop: it disarms instead")
    func crashLoopDisarms() {
        var watchdog = watching()
        let third = crashAndRecover(&watchdog, times: 3, from: start)

        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: third + 30) == [.disarm])
        #expect(watchdog.nextDeadline == nil)
    }

    @Test("a hang that would be the 4th relaunch in 5 minutes kills the app, then disarms instead of relaunching")
    func crashLoopAfterHang() {
        var watchdog = watching()
        let third = crashAndRecover(&watchdog, times: 3, from: start)

        #expect(watchdog.handle(.tick, at: third + 3 + 25) == [.kill(pid: app)])
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: third + 29) == [.disarm])
    }

    @Test("relaunches more than 5 minutes apart aren't a crash loop")
    func spacedRelaunchesAreFine() {
        var watchdog = watching()
        let third = crashAndRecover(&watchdog, times: 3, from: start)

        // The first relaunch, at start + 30, has aged out by start + 331.
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 331) == [.relaunch])
        #expect(third < start + 331)
    }

    @Test("a relaunch due exactly 5 minutes after the first relaunch isn't a crash loop")
    func crashLoopWindowEndsAtFiveMinutes() {
        var watchdog = watching()
        _ = crashAndRecover(&watchdog, times: 3, from: start)

        // The first relaunch was at start + 30.
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 330) == [.relaunch])
    }

    @Test("a relaunch due just inside 5 minutes of the first relaunch is a crash loop")
    func crashLoopWindowIncludesJustUnderFiveMinutes() {
        var watchdog = watching()
        _ = crashAndRecover(&watchdog, times: 3, from: start)

        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 329.9) == [.disarm])
    }

    @Test("after a crash loop, relaunching resumes only once the app heartbeats again on its own and the 5-minute window has aged")
    func crashLoopStopsUntilHeartbeatAndWindowAged() {
        var watchdog = watching()
        let third = crashAndRecover(&watchdog, times: 3, from: start)
        _ = watchdog.handle(.appExited(pid: app, journalFound: true), at: third + 30)

        // The user launches it again, it arms, and crashes in the same window.
        #expect(watchdog.handle(.heartbeat(armed: true, pid: 6000), at: third + 40) == [])
        #expect(watchdog.handle(.appExited(pid: 6000, journalFound: true), at: third + 50) == [.disarm])
        // Once the window has passed, a crash is relaunched again.
        _ = watchdog.handle(.heartbeat(armed: true, pid: 6001), at: third + 400)
        #expect(watchdog.handle(.appExited(pid: 6001, journalFound: true), at: third + 410) == [.relaunch])
    }

    @Test("another process exiting is ignored")
    func otherProcessExitIgnored() {
        var watchdog = watching()

        #expect(watchdog.handle(.appExited(pid: 999, journalFound: true), at: start + 4) == [])
    }

    @Test("another process's heartbeat doesn't take over from the armed app, whose crash is still relaunched")
    func otherHeartbeatKeepsArmedApp() {
        var watchdog = watching()

        #expect(watchdog.handle(.heartbeat(armed: false, pid: 777), at: start + 5) == [])
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 8) == [.relaunch])
    }

    @Test("the armed app falling silent is killed even while another process keeps heartbeating")
    func otherHeartbeatDoesNotHideHang() {
        var watchdog = watching()

        _ = watchdog.handle(.heartbeat(armed: true, pid: 777), at: start + 10)
        _ = watchdog.handle(.heartbeat(armed: true, pid: 777), at: start + 20)

        #expect(watchdog.handle(.tick, at: start + 25) == [.kill(pid: app)])
    }

    @Test("once the armed app has exited, another process's heartbeat is heard")
    func heartbeatHeardAfterArmedAppExits() {
        var watchdog = watching()
        _ = watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 4)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 777), at: start + 6) == [])
        #expect(watchdog.handle(.tick, at: start + 31) == [.kill(pid: 777)])
    }

    @Test("a disarmed app can be replaced by another process's heartbeat")
    func disarmedAppReplaceable() {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: false, pid: app), at: start)

        _ = watchdog.handle(.heartbeat(armed: true, pid: 777), at: start + 1)

        #expect(watchdog.handle(.tick, at: start + 26) == [.kill(pid: 777)])
    }
}

/// Where the watchdog finds the app it relaunches: the bundle it ships in.
@Suite("Watchdog relaunch target")
struct WatchdogRelaunchTargetTests {
    @Test("the watchdog in Contents/MacOS relaunches the app bundle around it")
    func bundleAroundExecutable() {
        let executable = URL(fileURLWithPath: "/Applications/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleepWatchdog")

        #expect(WatchdogRunner.appBundle(containing: executable)?.path == "/Applications/WhoNeedsSleep.app")
    }

    let appExecutable = URL(fileURLWithPath: "/Applications/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleep")

    @Test("the app executable in the watchdog's own bundle is the app")
    func ownAppIsApp() {
        let peer = URL(fileURLWithPath: "/Applications/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleep")

        #expect(WatchdogRunner.isApp(peer, appExecutable: appExecutable))
    }

    @Test("a copy of the app from another bundle isn't, so it can't heartbeat or be killed")
    func otherCopyIsNotApp() {
        let peer = URL(fileURLWithPath: "/Users/someone/Build/Products/Debug/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleep")

        #expect(!WatchdogRunner.isApp(peer, appExecutable: appExecutable))
    }

    @Test("the same path written differently is still the app")
    func standardizedPathIsApp() {
        let peer = URL(fileURLWithPath: "/Applications/./WhoNeedsSleep.app/Contents/MacOS/../MacOS/WhoNeedsSleep")

        #expect(WatchdogRunner.isApp(peer, appExecutable: appExecutable))
    }

    @Test("a process whose path can't be read, or a watchdog with no app, never matches")
    func unknownIsNotApp() {
        #expect(!WatchdogRunner.isApp(nil, appExecutable: appExecutable))
        #expect(!WatchdogRunner.isApp(appExecutable, appExecutable: nil))
    }

    @Test("a watchdog run from outside an app bundle has nothing to relaunch")
    func notInBundle() {
        let executable = URL(fileURLWithPath: "/usr/local/bin/WhoNeedsSleepWatchdog")

        #expect(WatchdogRunner.appBundle(containing: executable) == nil)
    }
}

/// The app executable the watchdog hears from and kills: the one the app
/// bundle's Info.plist names, read from a bundle on disk in a scratch
/// directory per test. Both executables exist, so a derivation that guesses
/// one from the bundle's name or layout is caught too. Why `Bundle` can't be
/// asked (inside the app, the watchdog's `Bundle.main` is the app's bundle
/// and names the watchdog as its executable) can't be reproduced in-process;
/// it was confirmed with a probe tool and is a hardware check.
@Suite("Watchdog's app executable")
struct WatchdogAppExecutableTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("WatchdogAppExecutableTests-\(UUID().uuidString)", isDirectory: true)
    var bundle: URL { directory.appendingPathComponent("WhoNeedsSleep.app", isDirectory: true) }
    var watchdog: URL { bundle.appendingPathComponent("Contents/MacOS/WhoNeedsSleepWatchdog") }
    var app: URL { bundle.appendingPathComponent("Contents/MacOS/WhoNeedsSleep") }

    /// An app bundle holding the app's and the watchdog's executables and,
    /// if given, an Info.plist.
    func makeBundle(infoPlist: [String: String]?) throws {
        try FileManager.default.createDirectory(
            at: watchdog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: watchdog)
        try Data().write(to: app)
        if let infoPlist {
            try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
                .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        }
    }

    @Test("the app's executable is the one the Info.plist names")
    func namedByInfoPlist() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: ["CFBundleExecutable": "WhoNeedsSleep", "CFBundlePackageType": "APPL"])

        #expect(WatchdogRunner.appExecutable(inBundle: bundle)?.path == app.path)
    }

    @Test("the watchdog finds the app's executable from its own path, in the bundle it ships in")
    func fromWatchdogPath() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: ["CFBundleExecutable": "WhoNeedsSleep", "CFBundlePackageType": "APPL"])

        #expect(WatchdogRunner.appExecutable(forWatchdogAt: watchdog)?.path == app.path)
    }

    @Test("an Info.plist that names no executable gives no app, so nothing is heard from or killed")
    func noExecutableNamed() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: ["CFBundlePackageType": "APPL"])

        #expect(WatchdogRunner.appExecutable(inBundle: bundle) == nil)
    }

    @Test("a bundle with no Info.plist gives no app")
    func noInfoPlist() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: nil)

        #expect(WatchdogRunner.appExecutable(inBundle: bundle) == nil)
    }

    @Test("an executable name that's a path gives no app")
    func pathAsName() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: ["CFBundleExecutable": "../MacOS/WhoNeedsSleep", "CFBundlePackageType": "APPL"])

        #expect(WatchdogRunner.appExecutable(inBundle: bundle) == nil)
    }
}

/// The watchdog's hold on its own lid-guard connection: reopened whenever
/// there's none or it went bad, so a lost connection can't block a disarm.
@Suite("Watchdog lid guard")
struct WatchdogLidGuardTests {
    /// Hands out `guards` in turn, then nil, counting the opens.
    final class Opener: @unchecked Sendable {
        var guards: [FakeLidGuard?]
        var opens = 0

        init(_ guards: [FakeLidGuard?]) {
            self.guards = guards
        }

        func open() -> (any LidGuard)? {
            opens += 1
            return guards.isEmpty ? nil : guards.removeFirst()
        }
    }

    @Test("a guard that lost its connection is reopened before disarming")
    func lostConnectionReopens() {
        let first = CallLog(), second = CallLog()
        let dead = FakeLidGuard(first)
        let opener = Opener([dead, FakeLidGuard(second)])
        let holder = WatchdogLidGuard(open: opener.open)
        dead.health = .cannotConfirm(.connectionLost)

        #expect(holder.disarm())
        #expect(first.entries == [])
        #expect(second.entries == ["disarm"])
    }

    @Test("a reopen that fails keeps the old guard and still tries it")
    func failedReopenKeepsOldGuard() {
        let calls = CallLog()
        let dead = FakeLidGuard(calls)
        let holder = WatchdogLidGuard(open: Opener([dead]).open)
        dead.health = .cannotConfirm(.connectionLost)
        dead.failsDisarm = true

        #expect(!holder.disarm())
        #expect(calls.entries == ["disarm"])
    }

    @Test("a guard that couldn't open at start is opened later, so the watchdog can disarm again")
    func missingGuardOpensLater() {
        let calls = CallLog()
        let opener = Opener([nil, FakeLidGuard(calls)])
        let holder = WatchdogLidGuard(open: opener.open)

        #expect(holder.canDisarm)
        #expect(opener.opens == 2)
    }

    @Test("no guard at all can't disarm")
    func noGuard() {
        let holder = WatchdogLidGuard(open: Opener([]).open)

        #expect(!holder.canDisarm)
        #expect(!holder.disarm())
    }

    @Test("a healthy guard is kept, not reopened")
    func healthyGuardKept() {
        let opener = Opener([FakeLidGuard(CallLog())])
        let holder = WatchdogLidGuard(open: opener.open)

        #expect(holder.canDisarm)
        #expect(holder.disarm())
        #expect(opener.opens == 1)
    }
}
