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
    ])
    func armingJournal(json: String, entry: JournalEntry) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try place(json, named: "journal.json")

        #expect(try FileArmingJournal(url: url).read() == entry)
    }

    @Test("each latching rule reads back from its stored form", arguments: [
        (#"{"rule":{"batteryCap":{"seconds":7200}},"setAt":821692800}"#, DisarmReason.batteryCap(.seconds(7200))),
        (#"{"rule":{"batteryFloor":{"percent":14,"floor":15}},"setAt":821692800}"#, .batteryFloor(percent: 14, floor: 15)),
        (#"{"rule":{"thermal":{"_0":"serious"}},"setAt":821692800}"#, .thermal(.serious)),
        (#"{"setAt":821692800,"rule":{"thermal":{"_0":"critical"}}}"#, .thermal(.critical)),
        (#"{"setAt":821692800,"rule":{"hotBag":{"seconds":300}}}"#, .hotBag(.seconds(300))),
    ])
    func safetyLatch(json: String, rule: DisarmReason) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try place(json, named: "safety-latch.json")

        #expect(try FileSafetyLatchJournal(url: url).read() == SafetyLatch(rule: rule, setAt: Self.armedAt))
    }
}
