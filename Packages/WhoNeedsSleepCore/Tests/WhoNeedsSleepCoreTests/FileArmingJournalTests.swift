import Foundation
import Testing
import WhoNeedsSleepCore

/// The journal on disk, in a scratch directory per test.
@Suite("File journal")
struct FileArmingJournalTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("FileArmingJournalTests-\(UUID().uuidString)", isDirectory: true)
    var journal: FileArmingJournal { FileArmingJournal(url: directory.appendingPathComponent("journal.json")) }
    let entry = JournalEntry(
        armedAt: Date(timeIntervalSince1970: 1_800_000_000), reason: .agent(name: "Claude Code", pid: 48962))

    @Test("an entry written is read back, creating the directory")
    func roundTrip() throws {
        defer { try? FileManager.default.removeItem(at: directory) }

        try journal.write(entry)

        #expect(try journal.read() == entry)
    }

    @Test("no file reads as no entry")
    func missingIsEmpty() throws {
        #expect(try journal.read() == nil)
    }

    @Test("clearing removes the entry, and clearing again is fine")
    func clear() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try journal.write(entry)

        try journal.clear()
        try journal.clear()

        #expect(try journal.read() == nil)
    }

    @Test("a file that isn't a journal entry can't be read")
    func corruptIsUnreadable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("journal.json"))

        #expect(throws: JournalError.unreadable) { try journal.read() }
    }

    @Test("a manual override round-trips, with or without an end")
    func overrideRoundTrip() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let end = Date(timeIntervalSince1970: 1_800_003_600)
        let timed = JournalEntry(
            armedAt: entry.armedAt, reason: .manualOverride(until: end), expectedEnd: end,
            override: ManualOverride(until: end))
        let untilOff = JournalEntry(armedAt: entry.armedAt, reason: entry.reason, override: ManualOverride(until: nil))

        try journal.write(timed)
        #expect(try journal.read() == timed)
        try journal.write(untilOff)
        #expect(try journal.read() == untilOff)
    }

    @Test("a journal written before the manual override existed still reads, with no override")
    func journalWithoutOverrideReads() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"armedAt":821692800,"reason":{"agent":{"name":"Claude Code","pid":48962}}}"#.utf8)
            .write(to: directory.appendingPathComponent("journal.json"))

        #expect(try journal.read() == entry)
    }
}
