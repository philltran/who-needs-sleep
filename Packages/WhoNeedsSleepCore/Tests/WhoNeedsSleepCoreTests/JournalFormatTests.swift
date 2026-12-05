import Foundation
import Testing
import WhoNeedsSleepCore

/// Files as the current build writes them still read back, so a change to
/// how the journals are stored needs no migration.
@Suite("Journal files on disk")
struct JournalFormatTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("JournalFormatTests-\(UUID().uuidString)", isDirectory: true)

    private func place(_ json: String, named name: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(json.utf8).write(to: url)
        return url
    }

    /// The fixtures' times. JSONEncoder writes a date as seconds since 2001,
    /// so these appear as 821692800 and 821696400.
    static let armedAt = Date(timeIntervalSince1970: 1_800_000_000)
    static let end = Date(timeIntervalSince1970: 1_800_003_600)

    @Test("each arming journal reads back from its stored form", arguments: [
        (
            #"{"override":{"end":821696400},"reason":{"manualOverride":{"until":821696400}},"expectedEnd":821696400,"armedAt":821692800}"#,
            JournalEntry(
                armedAt: armedAt, reason: .manualOverride(until: end), expectedEnd: end,
                override: ManualOverride(until: end))
        ),
        (
            #"{"override":{"chosenAt":821692800,"end":821696400},"armedAt":821692800,"reason":{"manualOverride":{"until":821696400}},"expectedEnd":821696400}"#,
            JournalEntry(
                armedAt: armedAt, reason: .manualOverride(until: end), expectedEnd: end,
                override: .starting(at: armedAt, for: 3600))
        ),
        (
            #"{"armedAt":821692800,"reason":{"manualOverride":{}},"override":{"chosenAt":821692800}}"#,
            JournalEntry(
                armedAt: armedAt, reason: .manualOverride(until: nil), override: .starting(at: armedAt, for: nil))
        ),
        (
            #"{"armedAt":821692800,"override":{},"reason":{"agent":{"pid":48962,"name":"Claude Code"}}}"#,
            JournalEntry(armedAt: armedAt, reason: .agent(name: "Claude Code", pid: 48962), override: ManualOverride(until: nil))
        ),
        (
            #"{"armedAt":821696400,"reason":{"agent":{"pid":48962,"name":"Claude Code"}},"sessionStart":821692800}"#,
            JournalEntry(armedAt: end, reason: .agent(name: "Claude Code", pid: 48962), sessionStart: armedAt)
        ),
    ])
    func armingJournal(json: String, entry: JournalEntry) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try place(json, named: "journal.json")

        #expect(try FileArmingJournal(url: url).read() == entry)
    }

    @Test("each latching rule reads back from its stored form", arguments: [
        (#"{"rule":{"batteryCap":{"seconds":7200}},"setAt":821692800}"#, SafetyRule.batteryCap(.seconds(7200))),
        (#"{"rule":{"batteryFloor":{"percent":14,"floor":15}},"setAt":821692800}"#, .batteryFloor(percent: 14, floor: 15)),
        (#"{"rule":{"thermal":{"_0":"serious"}},"setAt":821692800}"#, .thermal(.serious)),
        (#"{"setAt":821692800,"rule":{"thermal":{"_0":"critical"}}}"#, .thermal(.critical)),
        (#"{"setAt":821692800,"rule":{"hotBag":{"seconds":300}}}"#, .hotBag(.seconds(300))),
    ])
    func safetyLatch(json: String, rule: SafetyRule) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try place(json, named: "safety-latch.json")

        #expect(try FileSafetyLatchJournal(url: url).read() == SafetyLatch(rule: rule, setAt: Self.armedAt))
    }

    @Test("the open session reads back from its stored form, start-unknown or not", arguments: [
        (
            #"{"start":821692800,"leftDeskMode":true,"switchedToBattery":821693400,"warmSince":821693700,"savedAt":821693700,"armingReason":{"agent":{"name":"Claude Code","pid":48962}},"batteryAtStart":80,"peakThermal":"fair","startUnknown":false}"#,
            OpenSession(
                start: armedAt, leftDeskMode: true, switchedToBattery: armedAt + 600, warmSince: armedAt + 900,
                savedAt: armedAt + 900, armingReason: .agent(name: "Claude Code", pid: 48962), batteryAtStart: 80,
                peakThermal: .fair)
        ),
        (
            #"{"start":821692800,"leftDeskMode":true,"savedAt":821692800,"startUnknown":true}"#,
            OpenSession(
                start: armedAt, leftDeskMode: true, savedAt: armedAt, armingReason: nil, batteryAtStart: nil,
                peakThermal: nil, startUnknown: true)
        ),
    ])
    func openSession(json: String, session: OpenSession) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try place(json, named: "open-session.json")

        #expect(try FileOpenSessionJournal(url: url).read() == session)
    }

    /// The disarm a later version journals (#45); the fixtures above, with
    /// none, are an earlier version's.
    @Test("the open session with a disarm reads back from its stored form, fail closed or not", arguments: [
        (
            #"{"start":821692800,"leftDeskMode":true,"savedAt":821696401,"armingReason":{"agent":{"name":"Claude Code","pid":48962}},"batteryAtStart":80,"startUnknown":false,"disarm":{"stretch":{"reason":"on battery for 2 h with the lid closed (battery cap)","rule":{"batteryCap":{"seconds":7200}},"at":821696400,"sleptAt":821696401,"appStopped":false},"since":821696400,"failClosed":false}}"#,
            OpenSession(
                start: armedAt, leftDeskMode: true, savedAt: end + 1, armingReason: .agent(name: "Claude Code", pid: 48962),
                batteryAtStart: 80, peakThermal: nil,
                disarm: OpenSessionDisarm(
                    stretch: SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: end, sleptAt: end + 1), since: end,
                    failClosed: false))
        ),
        (
            #"{"start":821692800,"leftDeskMode":false,"savedAt":821696400,"startUnknown":false,"disarm":{"stretch":{"reason":"can't read the thermal state","at":821696400,"appStopped":false},"since":821696400,"failClosed":true}}"#,
            OpenSession(
                start: armedAt, leftDeskMode: false, savedAt: end, armingReason: nil, batteryAtStart: nil,
                peakThermal: nil,
                disarm: OpenSessionDisarm(
                    stretch: SessionDisarm(.thermalUnreadable, at: end), since: end, failClosed: true))
        ),
    ])
    func openSessionWithDisarm(json: String, session: OpenSession) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try place(json, named: "open-session.json")

        #expect(try FileOpenSessionJournal(url: url).read() == session)
    }

    /// The latest battery reading a later version journals (#65); the
    /// fixtures above, with none, are an earlier version's, and read back
    /// with none.
    @Test("the open session with its latest battery reading reads back from its stored form")
    func openSessionWithLatestBattery() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try place(
            #"{"start":821692800,"leftDeskMode":true,"savedAt":821696400,"armingReason":{"agent":{"name":"Claude Code","pid":48962}},"batteryAtStart":80,"batteryAtEnd":64,"startUnknown":false}"#,
            named: "open-session.json")

        #expect(
            try FileOpenSessionJournal(url: url).read()
                == OpenSession(
                    start: Self.armedAt, leftDeskMode: true, savedAt: Self.end,
                    armingReason: .agent(name: "Claude Code", pid: 48962), batteryAtStart: 80, batteryAtEnd: 64,
                    peakThermal: nil))
    }

    /// The battery reading when the app took on the stretch's reason, a later
    /// version journals with the disarm (#65); the disarm fixtures above,
    /// with none, read back with none.
    @Test("the open session with a disarm and its battery reading reads back from its stored form")
    func openSessionWithDisarmBattery() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try place(
            #"{"start":821692800,"leftDeskMode":true,"savedAt":821696400,"batteryAtStart":80,"batteryAtEnd":64,"startUnknown":false,"disarm":{"stretch":{"reason":"no watched agent is busy","at":821696400,"appStopped":false},"since":821696400,"failClosed":false,"batteryAtSince":64}}"#,
            named: "open-session.json")

        #expect(
            try FileOpenSessionJournal(url: url).read()
                == OpenSession(
                    start: Self.armedAt, leftDeskMode: true, savedAt: Self.end, armingReason: nil, batteryAtStart: 80,
                    batteryAtEnd: 64, peakThermal: nil,
                    disarm: OpenSessionDisarm(
                        stretch: SessionDisarm(.noBusyAgent, at: Self.end), since: Self.end, failClosed: false,
                        batteryAtSince: 64)))
    }

    @Test("an open session with a disarm, and one without, round-trips through its file")
    func openSessionRoundTrip() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let journal = FileOpenSessionJournal(url: directory.appendingPathComponent("open-session.json"))
        var session = OpenSession(
            start: Self.armedAt, leftDeskMode: true, switchedToBattery: Self.armedAt + 600, savedAt: Self.end,
            armingReason: .agent(name: "Claude Code", pid: 48962), batteryAtStart: 80, peakThermal: .fair)
        session.disarm = OpenSessionDisarm(
            stretch: SessionDisarm(.latched(.hotBag(.seconds(300))), at: Self.end - 60, sleptAt: Self.end),
            since: Self.end - 30, failClosed: false)

        try journal.write(session)
        #expect(try journal.read() == session)

        session.disarm = nil
        try journal.write(session)
        #expect(try journal.read() == session)
    }

    @Test("the session log reads back from its stored form")
    func sessionLog() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try place(
            #"[{"start":821692800,"end":821700000,"armingReason":{"agent":{"name":"Claude Code","pid":48962}},"disarm":{"reason":"on battery for 2 h with the lid closed (battery cap)","rule":{"batteryCap":{"seconds":7200}},"at":821700000,"sleptAt":821700001,"appStopped":false},"batteryAtStart":80,"batteryAtEnd":52,"peakThermal":"fair","networkEvents":[{"kind":"wentOffline","at":821693400}],"networkEventsDropped":37,"deskMode":false},"#
                + #"{"start":821710800,"end":821711700,"armingReason":{"manualOverride":{}},"disarm":{"reason":"the app stopped during the session","at":821711700,"appStopped":true},"networkEvents":[],"deskMode":true}]"#,
            named: "session-log.json")

        #expect(
            try FileSessionLog(url: url).read() == [
                LidClosedSession(
                    start: Self.armedAt, end: Self.armedAt + 7200, armingReason: .agent(name: "Claude Code", pid: 48962),
                    disarm: SessionDisarm(
                        .latched(.batteryCap(.seconds(7200))), at: Self.armedAt + 7200, sleptAt: Self.armedAt + 7201),
                    batteryAtStart: 80, batteryAtEnd: 52, peakThermal: .fair,
                    networkEvents: [NetworkEvent(kind: .wentOffline, at: Self.armedAt + 600)],
                    networkEventsDropped: 37, deskMode: false),
                LidClosedSession(
                    start: Self.armedAt + 18_000, end: Self.armedAt + 18_900, armingReason: .manualOverride(until: nil),
                    disarm: .appStopped(at: Self.armedAt + 18_900), batteryAtStart: nil, batteryAtEnd: nil,
                    peakThermal: nil, deskMode: true),
            ])
    }
}
