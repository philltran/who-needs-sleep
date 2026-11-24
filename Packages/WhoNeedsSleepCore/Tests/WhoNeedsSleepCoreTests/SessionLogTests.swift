import Foundation
import Testing
import WhoNeedsSleepCore

/// The session log on disk, in a scratch directory per test: every field of
/// a lid-closed session, and the last 50 kept.
@Suite("Session log")
struct SessionLogTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SessionLogTests-\(UUID().uuidString)", isDirectory: true)
    var url: URL { directory.appendingPathComponent("session-log.json") }
    var log: FileSessionLog { FileSessionLog(url: url) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func session(startingAt start: Date) -> LidClosedSession {
        LidClosedSession(
            start: start, end: start + 7202, armingReason: .agent(name: "Claude Code", pid: 48962),
            disarm: SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7202, sleptAt: start + 7203),
            batteryAtStart: 80,
            batteryAtEnd: 52, peakThermal: .fair,
            networkEvents: [NetworkEvent(kind: .wentOffline, at: start + 600)], deskMode: false)
    }

    @Test("a session round-trips with every field, creating the directory")
    func roundTrip() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = session(startingAt: start)

        try log.record(session)

        #expect(try log.read() == [session])
        #expect(session.batteryUsed == 28)
        #expect(session.disarm?.reason == "on battery for 2 h with the lid closed (battery cap)")
    }

    @Test("sessions are kept oldest first, and only the last 50")
    func retention() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        for index in 0..<51 {
            try log.record(session(startingAt: start + TimeInterval(index) * 10_000))
        }

        let kept = try log.read()

        #expect(FileSessionLog.retained == 50)
        #expect(kept.count == 50)
        #expect(kept.first?.start == start + 10_000)
        #expect(kept.last?.start == start + 500_000)
    }

    /// S stopped, T, S complete, as an earlier version could write it: the
    /// complete S recorded only because the stopped one wasn't the latest.
    func writeLegacyLog() throws -> (stopped: LidClosedSession, t: LidClosedSession, complete: LidClosedSession) {
        let complete = session(startingAt: start)
        var stopped = complete
        stopped.end = start + 2
        stopped.disarm = .appStopped(at: start + 2)
        let t = session(startingAt: start + 10_000)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode([stopped, t, complete]).write(to: url)
        return (stopped, t, complete)
    }

    @Test("a log an earlier version wrote with a start repeated is read by the same rule when recording, and healed")
    func legacyRepeatedStart() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stopped, t, complete) = try writeLegacyLog()

        var stoppedAgain = stopped
        stoppedAgain.end = start + 3
        stoppedAgain.disarm = .appStopped(at: start + 3)
        #expect(try !log.record(stoppedAgain))
        #expect(try log.read() == [complete, t])

        let u = session(startingAt: start + 20_000)
        try log.record(u)
        #expect(try log.read() == [complete, t, u])
    }

    @Test("a session recorded into a log an earlier version wrote with a start repeated heals it")
    func legacyHealedByAcceptedRecord() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (_, t, complete) = try writeLegacyLog()
        let u = session(startingAt: start + 20_000)

        #expect(try log.record(u))

        #expect(try log.read() == [complete, t, u])
    }

    @Test("a declined record stays declined, without throwing, when healing the log can't be written")
    func declinedWhenHealUnwritable() throws {
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let (stopped, t, complete) = try writeLegacyLog()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        var stoppedAgain = stopped
        stoppedAgain.disarm = .appStopped(at: start + 3)

        // A throw would count as kept, and get the declined record a summary.
        let recorded = try log.record(stoppedAgain)

        #expect(!recorded)
        #expect(try log.read().map(\.start) == [stopped.start, t.start, complete.start])
    }

    @Test("a session keeps only its first 100 network events, however often it's recorded")
    func networkEventsCapped() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let events = (0..<200).map {
            NetworkEvent(kind: $0.isMultiple(of: 2) ? .wentOffline : .cameBackOnline, at: start + TimeInterval($0))
        }
        var busy = session(startingAt: start)
        busy.networkEvents = Array(events.prefix(150))

        try log.record(busy)

        #expect(FileSessionLog.retainedNetworkEvents == 100)
        #expect(try log.read().first?.networkEvents == Array(events.prefix(100)))

        // Recorded again with more events, and when the Mac slept.
        busy.networkEvents = events
        busy.disarm?.sleptAt = start + 7300
        try log.record(busy)
        #expect(try log.read().first?.networkEvents == Array(events.prefix(100)))
        #expect(try log.read().first?.disarm?.sleptAt == start + 7300)
    }

    @Test("recording the latest session again, by its start, replaces it, and another session is added")
    func recordAgainReplaces() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try log.record(session(startingAt: start))
        try log.record(session(startingAt: start + 10_000))
        var updated = session(startingAt: start + 10_000)
        updated.disarm?.sleptAt = start + 17_210

        try log.record(updated)
        #expect(try log.read() == [session(startingAt: start), updated])

        try log.record(session(startingAt: start + 20_000))
        #expect(try log.read().map(\.start) == [start, start + 10_000, start + 20_000])
    }

    @Test("no file reads as an empty log")
    func missingIsEmpty() throws {
        #expect(try log.read() == [])
    }

    @Test("a log that can't be read throws, and the next session starts a new one")
    func unreadable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)

        #expect(throws: JournalError.unreadable) { try log.read() }

        try log.record(session(startingAt: start))
        #expect(try log.read() == [session(startingAt: start)])
    }

    @Test("the standard log is session-log.json in the app's Application Support folder")
    func standardPath() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("who-needs-sleep", isDirectory: true)

        #expect(FileSessionLog.standard().url == folder.appendingPathComponent("session-log.json"))
    }

    @Test("the open session round-trips in its own file, which clearing removes")
    func openSessionRoundTrip() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = FileOpenSessionJournal(url: directory.appendingPathComponent("open-session.json"))
        let session = OpenSession(
            start: start, leftDeskMode: false, switchedToBattery: start + 600, warmSince: start + 900,
            savedAt: start + 900, armingReason: .manualOverride(until: nil), batteryAtStart: 80, peakThermal: .fair,
            startUnknown: true)

        try journal.write(session)
        #expect(try journal.read() == session)

        try journal.clear()
        try journal.clear()
        #expect(try journal.read() == nil)
    }

    @Test("a record of a session the app stopped during never replaces a complete one with the same start, only another such record")
    func appStoppedDoesntReplaceComplete() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let complete = session(startingAt: start)
        var stopped = complete
        stopped.end = start + 2
        stopped.disarm = .appStopped(at: start + 2)

        let older = session(startingAt: start - 20_000)
        try log.record(older)
        try log.record(complete)
        #expect(try !log.record(stopped))
        #expect(try log.read() == [older, complete])

        let other = session(startingAt: start + 10_000)
        var otherStopped = other
        otherStopped.disarm = .appStopped(at: start + 10_002)
        try log.record(otherStopped)
        var later = otherStopped
        later.end = start + 10_500
        later.disarm = .appStopped(at: start + 10_500)
        try log.record(later)
        #expect(try log.read() == [older, complete, later])

        // A complete record replaces one of the app having stopped.
        #expect(try log.record(other))
        #expect(try log.read() == [older, complete, other])
    }

    @Test("a record matching an older kept session's start, not the latest's, replaces it in place or is declined")
    func matchesAnyKeptSession() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // S and then T are recorded, with neither open-session journal
        // cleared, and a relaunch records S again as the app having stopped.
        let s = session(startingAt: start)
        let t = session(startingAt: start + 10_000)
        var sStopped = s
        sStopped.end = start + 2
        sStopped.disarm = .appStopped(at: start + 2)
        try log.record(s)
        try log.record(t)

        #expect(try !log.record(sStopped))
        #expect(try log.read() == [s, t])

        // A complete record of S replaces S where it is.
        var sSlept = s
        sSlept.disarm?.sleptAt = start + 7300
        #expect(try log.record(sSlept))
        #expect(try log.read() == [sSlept, t])

        // So does one of the app having stopped, over another such record.
        var tStopped = t
        tStopped.disarm = .appStopped(at: start + 10_002)
        let u = session(startingAt: start + 20_000)
        try FileManager.default.removeItem(at: url)
        try log.record(tStopped)
        try log.record(u)
        var tStoppedLater = tStopped
        tStoppedLater.disarm = .appStopped(at: start + 10_500)
        #expect(try log.record(tStoppedLater))
        #expect(try log.read() == [tStoppedLater, u])
    }

    @Test("a resumed session's record never replaces a complete one with the same start, only one of the app having stopped")
    func resumedDoesntReplaceComplete() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let complete = session(startingAt: start)
        let other = session(startingAt: start + 10_000)
        var resumed = complete
        resumed.end = start + 9000
        resumed.disarm = nil

        #expect([complete, other].recording(resumed, resumed: true) == nil)
        #expect([complete, other].recording(resumed) == [resumed, other])

        var stopped = complete
        stopped.end = start + 2
        stopped.disarm = .appStopped(at: start + 2)
        #expect([stopped, other].recording(resumed, resumed: true) == [resumed, other])
        #expect([other].recording(resumed, resumed: true) == [other, resumed])

        try log.record(complete)
        try log.record(other)
        #expect(try !log.record(resumed, resumed: true))
        #expect(try log.read() == [complete, other])
    }

    @Test("a boot time stored and read back compares exactly equal, so a start-unknown session is recognised")
    func bootTimeRoundTrip() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = FileArmingJournal(url: directory.appendingPathComponent("journal.json"))
        let booted = try #require(SysctlBootTime().bootedAt())
        // The live boot time, and ones with awkward microseconds.
        for bootedAt in [booted, Date(timeIntervalSince1970: 1_763_000_000.000_001),
            Date(timeIntervalSince1970: 1_763_000_000.999_999), Date(timeIntervalSince1970: 1_763_123_456.123_457),
            .distantPast]
        {
            let entry = JournalEntry(armedAt: booted + 60, reason: .manualOverride(until: nil), sessionStart: bootedAt)
            try journal.write(entry)

            #expect(try journal.read()?.sessionStart == bootedAt)
            #expect(SysctlBootTime().bootedAt() == booted)
        }
    }

    @Test("a session the app stopped during keeps that on disk")
    func appStoppedRoundTrip() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var stopped = session(startingAt: start)
        stopped.disarm = .appStopped(at: start + 900)

        try log.record(stopped)

        #expect(try log.read().first?.disarm?.appStopped == true)
        #expect(try LidOpenSummary(#require(log.read().first))?.menuLine.contains("the app stopped after") == true)
    }
}
