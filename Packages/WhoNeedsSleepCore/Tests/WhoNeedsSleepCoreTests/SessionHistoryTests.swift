import Foundation
import Testing
import WhoNeedsSleepCore

/// The session log as the History window and `wns log` read it: every kept
/// lid-closed session, newest first, with every field.
@Suite("Session history")
struct SessionHistoryTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SessionHistoryTests-\(UUID().uuidString)", isDirectory: true)
    var url: URL { directory.appendingPathComponent("session-log.json") }
    var log: FileSessionLog { FileSessionLog(url: url) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    var capped: LidClosedSession {
        LidClosedSession(
            start: start, end: start + 7202, armingReason: .agent(name: "Claude Code", pid: 48962),
            disarm: SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7202, sleptAt: start + 7260),
            batteryAtStart: 80, batteryAtEnd: 52, peakThermal: .fair,
            networkEvents: [NetworkEvent(kind: .wentOffline, at: start + 600)], deskMode: false)
    }

    var lidOpened: LidClosedSession {
        LidClosedSession(
            start: start + 10_000, end: start + 10_300, armingReason: .manualOverride(until: nil), disarm: nil,
            batteryAtStart: nil, batteryAtEnd: nil, peakThermal: nil, deskMode: true)
    }

    @Test("the history is the log's sessions newest first, with every field")
    func newestFirst() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try log.record(capped)
        try log.record(lidOpened)

        let history = try SessionHistory.read(from: log)

        #expect(
            history.sessions == [
                SessionHistory.Entry(
                    start: start + 10_000, end: start + 10_300, armingReason: "manual override until you turn it off",
                    disarmReason: nil, disarmedAt: nil, sleptAt: nil, appStopped: false, batteryAtStart: nil,
                    batteryAtEnd: nil, peakThermal: nil, networkEvents: [], deskMode: true),
                SessionHistory.Entry(
                    start: start, end: start + 7202, armingReason: "agent-armed: Claude Code (48962)",
                    disarmReason: "on battery for 2 h with the lid closed (battery cap)", disarmedAt: start + 7202,
                    sleptAt: start + 7260, appStopped: false, batteryAtStart: 80, batteryAtEnd: 52, peakThermal: .fair,
                    networkEvents: [NetworkEvent(kind: .wentOffline, at: start + 600)], deskMode: false),
            ])
        #expect(history.sessions.map(\.batteryUsed) == [nil, 28])
    }

    @Test("a session the app stopped during is marked, ending the last time the app was known to be running")
    func appStopped() {
        var stopped = capped
        stopped.end = start + 900
        stopped.disarm = .appStopped(at: start + 900)

        let entry = SessionHistory([stopped]).sessions.first

        #expect(entry?.appStopped == true)
        #expect(entry?.disarmReason == "the app stopped during the session")
        #expect(entry?.disarmedAt == start + 900)
        #expect(entry?.sleptAt == nil)
    }

    @Test("no two rows share an id, even read from a log an earlier version wrote with a start repeated")
    func uniqueRowIDs() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var stopped = capped
        stopped.end = start + 900
        stopped.disarm = .appStopped(at: start + 900)
        // S, T, S: the second S recorded only because it wasn't the latest.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode([capped, lidOpened, stopped]).write(to: url)
        #expect(try log.read().map(\.start) == [start, start + 10_000, start])

        let history = try SessionHistory.read(from: log)

        #expect(history.sessions == [SessionHistory.Entry(lidOpened), SessionHistory.Entry(capped)])
        let ids = history.sessions.map { $0.row().id }
        #expect(Set(ids).count == ids.count)
    }

    @Test("a session read from a file with more network events than are kept shows the first 10 and last 90")
    func legacyNetworkEventsCapped() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var busy = capped
        busy.networkEvents = (0..<150).map { NetworkEvent(kind: .wentOffline, at: start + TimeInterval($0)) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode([busy]).write(to: url)
        #expect(try log.read().first?.networkEvents.count == 150)

        let history = try SessionHistory.read(from: log)

        #expect(
            history.sessions.first?.networkEvents
                == Array(busy.networkEvents.prefix(10) + busy.networkEvents.suffix(90)))
        #expect(history.sessions.first?.networkEventsDropped == 50)
    }

    let utc = TimeZone(identifier: "UTC")!

    @Test("a row gives every field's text, as the History window shows it")
    func row() {
        let row = SessionHistory.Entry(capped).row(in: utc)

        #expect(
            row
                == HistoryRow(
                    id: start, start: "2027-01-15 08:00", end: "10:00",
                    armingReason: "agent-armed: Claude Code (48962)",
                    disarmReason: "on battery for 2 h with the lid closed (battery cap) at 10:00; Mac slept at 10:01",
                    batteryUsed: "28% (80% to 52%)", peakThermal: "fair", network: "went offline at 08:10",
                    notes: ""))
    }

    @Test("a row says unknown for what wasn't read, and marks a desk-mode session")
    func rowUnknowns() {
        let row = SessionHistory.Entry(lidOpened).row(in: utc)

        #expect(row.armingReason == "manual override until you turn it off")
        #expect(row.disarmReason == "none (the lid opened while armed)")
        #expect(row.batteryUsed == "unknown")
        #expect(row.peakThermal == "unknown")
        #expect(row.network == "none")
        #expect(row.notes == "desk mode")

        var unknownReason = lidOpened
        unknownReason.armingReason = nil
        unknownReason.batteryAtStart = 80
        #expect(SessionHistory.Entry(unknownReason).row(in: utc).armingReason == "unknown")
        #expect(SessionHistory.Entry(unknownReason).row(in: utc).batteryUsed == "unknown")
    }

    @Test("a row marks a session the app stopped during, with when it was last known to be running")
    func rowAppStopped() {
        var stopped = lidOpened
        stopped.end = start + 10_200
        stopped.disarm = .appStopped(at: start + 10_200)

        let row = SessionHistory.Entry(stopped).row(in: utc)

        #expect(row.disarmReason == "the app stopped after 10:50")
        #expect(row.notes == "desk mode, app stopped")
    }

    @Test("a row gives the date of an end on another day, a charge gained, and every network event in order")
    func rowAcrossMidnight() {
        var overnight = capped
        overnight.end = start + 16 * 3600 + 15 * 60
        overnight.disarm = SessionDisarm(.userDisarmed, at: overnight.end)
        overnight.batteryAtStart = 60
        overnight.batteryAtEnd = 65
        overnight.networkEvents = [
            NetworkEvent(kind: .wentOffline, at: start + 600), NetworkEvent(kind: .joinedHotspot, at: start + 660),
            NetworkEvent(kind: .switchedBack, at: start + 3600), NetworkEvent(kind: .cameBackOnline, at: start + 3660),
        ]

        let row = SessionHistory.Entry(overnight).row(in: utc)

        #expect(row.end == "2027-01-16 00:15")
        #expect(row.disarmReason == "you disarmed at 2027-01-16 00:15")
        #expect(row.batteryUsed == "charged 5% (60% to 65%)")
        #expect(
            row.network
                == "went offline at 08:10, joined the hotspot at 08:11, switched back at 09:00, back online at 09:01")
    }

    @Test("a row with as many network events as are kept, none dropped, shows them all with no gap")
    func rowAtNetworkEventCap() {
        var busy = capped
        busy.networkEvents = (0..<FileSessionLog.retainedNetworkEvents).map {
            NetworkEvent(kind: .wentOffline, at: start + TimeInterval($0) * 60)
        }

        let row = SessionHistory.Entry(busy).row(in: utc)

        #expect(row.network.hasPrefix("went offline at 08:00, went offline at 08:01, "))
        #expect(row.network.hasSuffix(", went offline at 09:38, went offline at 09:39"))
        #expect(!row.network.contains("kept"))

        busy.networkEvents.removeLast()
        #expect(SessionHistory.Entry(busy).row(in: utc).network.hasSuffix(", went offline at 09:38"))
    }

    @Test("a row with network events dropped shows how many were dropped, in place after the first 10")
    func rowWithNetworkEventsDropped() {
        var busy = capped
        // 137 events a minute apart, the 11th to the 47th dropped.
        let events = (0..<137).map { NetworkEvent(kind: .wentOffline, at: start + TimeInterval($0) * 60) }
        busy.networkEvents = Array(events.prefix(10) + events.suffix(90))
        busy.networkEventsDropped = 37

        let row = SessionHistory.Entry(busy).row(in: utc)

        #expect(
            row.network.hasPrefix(
                "went offline at 08:00, went offline at 08:01, went offline at 08:02, went offline at 08:03, "
                    + "went offline at 08:04, went offline at 08:05, went offline at 08:06, went offline at 08:07, "
                    + "went offline at 08:08, went offline at 08:09, (37 more not kept), went offline at 08:47, "
                    + "went offline at 08:48, "))
        #expect(row.network.hasSuffix(", went offline at 10:16"))
        #expect(row.network.components(separatedBy: "not kept").count == 2)

        busy.networkEvents = []
        #expect(SessionHistory.Entry(busy).row(in: utc).network == "(37 more not kept)")
    }

    @Test("wns log prints each session's row, newest first, one field per line")
    func humanReadable() {
        let history = SessionHistory([capped, lidOpened])

        #expect(
            history.humanReadable(in: utc) == """
                2027-01-15 10:46 – 10:51 (desk mode)
                  Arming reason: manual override until you turn it off
                  Disarm reason: none (the lid opened while armed)
                  Battery used: unknown
                  Peak thermal: unknown
                  Network: none

                2027-01-15 08:00 – 10:00
                  Arming reason: agent-armed: Claude Code (48962)
                  Disarm reason: on battery for 2 h with the lid closed (battery cap) at 10:00; Mac slept at 10:01
                  Battery used: 28% (80% to 52%)
                  Peak thermal: fair
                  Network: went offline at 08:10

                """)
    }

    @Test("an empty history says so, for the window and wns log alike")
    func emptyText() {
        #expect(SessionHistory.empty == "No lid-closed sessions yet.")
        #expect(SessionHistory(sessions: []).humanReadable(in: utc) == "No lid-closed sessions yet.\n")
    }

    @Test("no log file reads as an empty history")
    func empty() throws {
        #expect(try SessionHistory.read(from: log).sessions == [])
    }

    @Test("a log that can't be read throws rather than reading as an empty history")
    func unreadable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)

        #expect(throws: JournalError.unreadable) { try SessionHistory.read(from: log) }
    }
}
