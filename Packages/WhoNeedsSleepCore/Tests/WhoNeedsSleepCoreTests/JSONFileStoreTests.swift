import Foundation
import Synchronization
import Testing
@testable import WhoNeedsSleepCore

/// The JSON-file store the journals share, in a scratch directory per test.
@Suite("JSON file store")
struct JSONFileStoreTests {
    struct Record: Codable, Equatable, Sendable {
        var name: String
        var count: Int
    }

    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("JSONFileStoreTests-\(UUID().uuidString)", isDirectory: true)
    var url: URL { directory.appendingPathComponent("record.json") }
    var store: JSONFileStore<Record> { JSONFileStore(url: url) }

    @Test("a value written is read back, creating the directory")
    func roundTrip() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = Record(name: "Claude Code", count: 3)

        try store.write(record)

        #expect(try store.read() == record)
    }

    @Test("no file reads as no value")
    func missingIsNil() throws {
        #expect(try store.read() == nil)
    }

    @Test("a file that isn't the value's JSON can't be read")
    func corruptIsUnreadable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)

        #expect(throws: JournalError.unreadable) { try store.read() }
    }

    @Test("a path that can't be read as a file can't be read")
    func directoryIsUnreadable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        #expect(throws: JournalError.unreadable) { try store.read() }
    }

    @Test("clearing removes the value")
    func clear() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(Record(name: "Codex", count: 1))

        try store.clear()

        #expect(try store.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("clearing a missing file succeeds")
    func clearMissing() throws {
        try store.clear()

        #expect(try store.read() == nil)
    }

    @Test("a file that can't be removed isn't cleared")
    func clearFailsUnwritable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = Record(name: "Codex", count: 1)
        try store.write(record)
        let removed = Mutex<[URL]>([])
        let failing = JSONFileStore<Record>(url: url) { url in
            removed.withLock { $0.append(url) }
            throw CocoaError(.fileWriteNoPermission)
        }

        #expect(throws: JournalError.unwritable) { try failing.clear() }

        #expect(removed.withLock { $0 } == [url])
        #expect(try store.read() == record)
    }

    @Test("the standard store is the named file in the app's Application Support folder")
    func standardPath() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

        #expect(
            JSONFileStore<Record>.standard(named: "record.json").url
                == support.appendingPathComponent("who-needs-sleep", isDirectory: true)
                .appendingPathComponent("record.json"))
    }

    /// What the writer thread shares with the reader in `atomicReplace`.
    private final class Writer: Sendable {
        let readerStarted = Atomic(false)
        let done = Atomic(false)
        let failures = Atomic(0)
    }

    @Test("a replace leaves a reader the old value or the new one, never a mix")
    func atomicReplace() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let long = Record(name: String(repeating: "old ", count: 50_000), count: 1)
        let short = Record(name: "new", count: 2)
        let store = store
        try store.write(long)
        let writer = Writer()
        let writing = DispatchGroup()

        DispatchQueue.global().async(group: writing) {
            while !writer.readerStarted.load(ordering: .acquiring) {}
            for round in 0..<300 {
                do {
                    try store.write(round.isMultiple(of: 2) ? short : long)
                } catch {
                    writer.failures.add(1, ordering: .relaxed)
                }
            }
            writer.done.store(true, ordering: .releasing)
        }
        var seen: [Record?] = []
        var readFailures = 0
        writer.readerStarted.store(true, ordering: .releasing)
        while !writer.done.load(ordering: .acquiring) {
            do {
                seen.append(try store.read())
            } catch {
                readFailures += 1
            }
        }
        writing.wait()

        #expect(writer.failures.load(ordering: .relaxed) == 0)
        #expect(readFailures == 0)
        #expect(seen.allSatisfy { $0 == long || $0 == short })
        #expect(seen.contains(long) && seen.contains(short), "the reader ran while the writer replaced the file")
    }
}
