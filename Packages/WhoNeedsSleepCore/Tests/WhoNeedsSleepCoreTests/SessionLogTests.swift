import Foundation
import Synchronization
import Testing
@testable import WhoNeedsSleepCore

/// The session log on disk, in a scratch directory per test: every field of
/// a lid-closed session, and the last 50 kept.
@Suite("Session log")
struct SessionLogTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SessionLogTests-\(UUID().uuidString)", isDirectory: true)
    var url: URL { directory.appendingPathComponent("session-log.json") }
    var log: FileSessionLog { FileSessionLog(url: url) }
    var earlier: EarlierVersionSessionLog { EarlierVersionSessionLog(url: url) }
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
        try earlier.write([stopped, t, complete])
        return (stopped, t, complete)
    }

    @Test("a log an earlier version wrote with a start repeated is read as recorded again, leaving the file as it is")
    func legacyReadNormalised() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stopped, t, complete) = try writeLegacyLog()
        let written = try earlier.bytes()

        #expect(try log.read() == [complete, t])
        #expect(try earlier.bytes() == written)
        #expect(try earlier.stored() == [stopped, t, complete])
    }

    @Test("a log an earlier version wrote with a start repeated is read by the same rule when recording, and healed by the next accepted record")
    func legacyRepeatedStart() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stopped, t, complete) = try writeLegacyLog()

        var stoppedAgain = stopped
        stoppedAgain.end = start + 3
        stoppedAgain.disarm = .appStopped(at: start + 3)
        #expect(try !log.record(stoppedAgain))
        #expect(try log.read() == [complete, t])
        #expect(try earlier.stored() == [stopped, t, complete])

        let u = session(startingAt: start + 20_000)
        try log.record(u)
        #expect(try log.read() == [complete, t, u])
        #expect(try earlier.stored() == [complete, t, u])
    }

    @Test("a session recorded into a log an earlier version wrote with a start repeated heals it")
    func legacyHealedByAcceptedRecord() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (_, t, complete) = try writeLegacyLog()
        let u = session(startingAt: start + 20_000)

        #expect(try log.record(u))

        #expect(try log.read() == [complete, t, u])
        #expect(try earlier.stored() == [complete, t, u])
    }

    @Test("a declined record leaves the file untouched, even one an earlier version wrote")
    func declinedLeavesFileUntouched() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (stopped, _, _) = try writeLegacyLog()
        let written = try earlier.bytes()
        var stoppedAgain = stopped
        stoppedAgain.disarm = .appStopped(at: start + 3)

        #expect(try !log.record(stoppedAgain))

        #expect(try earlier.bytes() == written)
    }

    @Test("a declined record writes nothing to the store, and doesn't throw when the store can't be written")
    func declinedWritesNothing() throws {
        let complete = session(startingAt: start)
        var stopped = complete
        stopped.disarm = .appStopped(at: start + 2)
        let store = FakeSessionLogStore([stopped, session(startingAt: start + 10_000), complete])
        store.failsWrite = true
        let log = FileSessionLog(store: store)

        // A throw would count as kept, and get the declined record a summary.
        #expect(try !log.record(stopped))

        #expect(store.writes == 0)
    }

    @Test("an accepted record whose write fails throws, and the store keeps what it had")
    func acceptedWriteFails() throws {
        let kept = [session(startingAt: start)]
        let store = FakeSessionLogStore(kept)
        store.failsWrite = true
        let log = FileSessionLog(store: store)

        #expect(throws: JournalError.unwritable) { try log.record(session(startingAt: start + 10_000)) }

        #expect(store.writes == 1)
        #expect(try log.read() == kept)
    }

    /// `count` network events, alternating kinds, a second apart.
    func events(_ count: Int) -> [NetworkEvent] {
        (0..<count).map {
            NetworkEvent(kind: $0.isMultiple(of: 2) ? .wentOffline : .cameBackOnline, at: start + TimeInterval($0))
        }
    }

    @Test(
        "a session keeps every network event up to 100, and of more the first 10 and last 90, with the right count",
        arguments: [(0, 0), (1, 0), (99, 0), (100, 0), (101, 1), (102, 2), (1000, 900)])
    func networkEventsCappedAtEverySize(count: Int, dropped: Int) throws {
        let events = events(count)
        var busy = session(startingAt: start)
        busy.networkEvents = events

        let recorded = try #require([LidClosedSession]().recording(busy)?.first)

        #expect(FileSessionLog.retainedNetworkEvents == 100)
        #expect(recorded.networkEventsDropped == dropped)
        #expect(recorded.networkEvents.count == min(count, 100))
        #expect(
            recorded.networkEvents == (count <= 100 ? events : Array(events.prefix(10) + events.suffix(90))))
    }

    @Test("a session recorded again is capped the same way, without counting what was dropped twice")
    func networkEventsCappedWhenRecordedAgain() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let events = events(200)
        var busy = session(startingAt: start)
        busy.networkEvents = Array(events.prefix(150))

        try log.record(busy)

        let first = try #require(try log.read().first)
        #expect(first.networkEvents == Array(events.prefix(10) + events[60..<150]))
        #expect(first.networkEventsDropped == 50)

        // Recorded again with more events, and when the Mac slept.
        busy.networkEvents = events
        busy.disarm?.sleptAt = start + 7300
        try log.record(busy)
        let again = try #require(try log.read().first)
        #expect(again.networkEvents == Array(events.prefix(10) + events.suffix(90)))
        #expect(again.networkEventsDropped == 100)
        #expect(again.disarm?.sleptAt == start + 7300)

        // The kept record, recorded again as the log is read, and another
        // session added after it.
        #expect(try log.read().recordedAgain == [again])
        try log.record(session(startingAt: start + 10_000))
        #expect(try log.read().first == again)
    }

    @Test("a session that already dropped network events and has more than 100 again adds the new ones dropped")
    func networkEventsDroppedAddsUp() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var busy = session(startingAt: start)
        busy.networkEvents = events(150)
        try log.record(busy)

        var again = try #require(try log.read().first)
        #expect(again.networkEventsDropped == 50)
        let more = (0..<5).map { NetworkEvent(kind: .joinedHotspot, at: start + 1000 + TimeInterval($0)) }
        again.networkEvents += more
        try log.record(again)

        let kept = try #require(try log.read().first)
        #expect(kept.networkEventsDropped == 55)
        #expect(kept.networkEvents == Array(again.networkEvents.prefix(10) + again.networkEvents.suffix(90)))
    }

    /// The log stored with the session's `key` set to `value`, or left out
    /// when `value` is nil.
    func storeSession(with key: String, as value: Any?) throws {
        let stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode([session(startingAt: start)]))
        var sessions = try #require(stored as? [[String: Any]])
        sessions[0][key] = value
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: sessions).write(to: url)
    }

    @Test("a stored count of dropped network events below 0 reads as 0")
    func negativeNetworkEventsDropped() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try storeSession(with: "networkEventsDropped", as: -5)

        #expect(try log.read().first?.networkEventsDropped == 0)
    }

    @Test(
        "a stored session missing deskMode or networkEvents can't be read, not read with defaults",
        arguments: ["deskMode", "networkEvents"])
    func missingKeyUnreadable(missing: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try storeSession(with: missing, as: nil)

        #expect(throws: JournalError.unreadable) { try log.read() }
    }

    @Test(
        "a log an earlier version wrote, with no count of dropped network events, reads as none dropped and heals",
        arguments: [(100, 0), (150, 50)])
    func legacyNetworkEventsHealed(count: Int, dropped: Int) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let events = events(count)
        var busy = session(startingAt: start)
        busy.networkEvents = events
        try earlier.write([busy], omitting: ["networkEventsDropped"])

        let stored = try #require(try earlier.stored().first)
        #expect(stored.networkEventsDropped == 0)
        #expect(stored.networkEvents == events)

        let healed = try #require(try log.read().first)
        #expect(healed.networkEventsDropped == dropped)
        #expect(healed.networkEvents == (count <= 100 ? events : Array(events.prefix(10) + events.suffix(90))))

        // Recording another session writes the healed log.
        try log.record(session(startingAt: start + 10_000))
        #expect(try earlier.stored().first == healed)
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

/// A session log's store in memory, whose writes can be made to fail.
final class FakeSessionLogStore: SessionLogStore {
    private struct Stored {
        var sessions: [LidClosedSession]?
        var failsWrite = false
        var writes = 0
    }

    private let stored: Mutex<Stored>

    init(_ sessions: [LidClosedSession]? = nil) {
        stored = Mutex(Stored(sessions: sessions))
    }

    let url = URL(fileURLWithPath: "/nonexistent/session-log.json")

    var failsWrite: Bool {
        get { stored.withLock { $0.failsWrite } }
        set { stored.withLock { $0.failsWrite = newValue } }
    }

    var writes: Int { stored.withLock { $0.writes } }

    func read() throws(JournalError) -> [LidClosedSession]? {
        stored.withLock { $0.sessions }
    }

    func write(_ sessions: [LidClosedSession]) throws(JournalError) {
        let written = stored.withLock { stored in
            stored.writes += 1
            guard !stored.failsWrite else { return false }
            stored.sessions = sessions
            return true
        }
        if !written { throw .unwritable }
    }
}
