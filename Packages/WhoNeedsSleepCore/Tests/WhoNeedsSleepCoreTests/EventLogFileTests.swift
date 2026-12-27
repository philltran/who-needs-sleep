import Foundation
import Testing
@testable import WhoNeedsSleepCore

/// The event log's file (#85), in a scratch directory per test.
@Suite("Event log file")
struct EventLogFileTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("EventLogFileTests-\(UUID().uuidString)", isDirectory: true)
    var url: URL { directory.appendingPathComponent("app-events.log") }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func file(maxBytes: Int = 1_000_000) -> EventLogFile {
        EventLogFile(url: url, limits: EventLogLimits(maxAge: 30 * 86400, maxBytes: maxBytes))
    }

    func entry(_ id: Int32, at date: Date? = nil) -> Data {
        Data(EventLogFormat.line(.launched(version: "1", build: "1", pid: id), at: date ?? now).utf8)
    }

    func contents() throws -> Data { try Data(contentsOf: url) }

    func permissions() throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    func makeDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    @Test("entries are added at the end, making the folder and a file only the user can read")
    func appends() throws {
        defer { try? FileManager.default.removeItem(at: directory) }

        try file().append(entry(1), at: now)
        try file().append(entry(2), at: now)

        #expect(try contents() == entry(1) + entry(2))
        #expect(try permissions() == 0o600)
    }

    @Test(
        "a half-written last line goes at the next entry, whether it was cut in the time or in the words",
        arguments: ["2027-01-15T07:5", "2027-01-15T07:59:00.000Z disarmed: manual over"])
    func appendsAfterTornLine(torn: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeDirectory()
        try (entry(1) + Data(torn.utf8)).write(to: url)

        try file().append(entry(2), at: now)
        try file().trim(at: now)

        #expect(try contents() == entry(1) + entry(2))
    }

    @Test("trimming takes out the damaged lines and the old entries, and keeps the file private")
    func trims() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeDirectory()
        try (entry(1, at: now - 40 * 86400) + entry(2) + Data("2027-01-15T07:5".utf8)).write(to: url)

        try file().trim(at: now)

        #expect(try contents() == entry(2))
        #expect(try permissions() == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["app-events.log"])
    }

    @Test("trimming a log with nothing to drop doesn't write it, and one that isn't there isn't made")
    func trimLeavesAlone() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try file().trim(at: now)
        #expect(!FileManager.default.fileExists(atPath: url.path))

        try file().append(entry(1), at: now)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        try file().trim(at: now)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int == before)
    }

    @Test("the file never passes its size limit, however much is added")
    func staysWithinSize() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let limit = 2_000
        var largest = 0

        for id in 1...200 {
            try file(maxBytes: limit).append(entry(Int32(id)), at: now)
            largest = max(largest, try contents().count)
        }

        #expect(largest <= limit)
        #expect(largest > limit / 2)
        #expect(try contents().suffix(entry(200).count) == entry(200))
    }

    @Test("a file already far over the limit, such as junk with no line breaks, is cut down too")
    func cutsDownHugeFile() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeDirectory()
        try Data(repeating: 0x41, count: 100_000).write(to: url)

        try file(maxBytes: 2_000).append(entry(1), at: now)

        #expect(try contents() == entry(1))
    }

    @Test("with the size limit reached and the log impossible to rewrite, the write fails and adds nothing")
    func failedTrimAddsNothing() throws {
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let full = (1...10).reduce(Data()) { $0 + entry(Int32($1 + 10)) }
        try file().append(full, at: now)
        // The file can still be written, but not replaced.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)

        #expect(throws: (any Error).self) { try file(maxBytes: full.count).append(entry(99), at: now) }

        #expect(try contents() == full)
    }

    @Test("a path that can't be opened fails the write")
    func unwritable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        #expect(throws: (any Error).self) { try file().append(entry(1), at: now) }
    }

    @Test("the app and the watchdog each have a file of their own in the app's folder")
    func standardPaths() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("who-needs-sleep", isDirectory: true)

        #expect(EventLogFile.app().url.path == folder.appendingPathComponent("app-events.log").path)
        #expect(EventLogFile.watchdog().url.path == folder.appendingPathComponent("watchdog-events.log").path)
    }
}
