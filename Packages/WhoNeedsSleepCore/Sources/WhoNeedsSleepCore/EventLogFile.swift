import Darwin
import Foundation

/// Where the event log keeps its entries: a file, or in tests a store that
/// fails or blocks.
public protocol EventLogStore: Sendable {
    /// Adds whole lines at the end. If it throws, none of them were added.
    func append(_ lines: Data, at now: Date) throws
    /// Drops what's past the limits.
    func trim(at now: Date) throws
}

/// The event log as a text file. Entries are appended rather than the file
/// replaced, as the journals are, because the log is large and written
/// often. So a power cut can leave half a line at the end, which goes before
/// the next entry is added.
///
/// Opened for each write: the file can be replaced by a trim or deleted by
/// the user. Only `EventLog`'s own queue calls it, as any call can block.
public struct EventLogFile: EventLogStore {
    public let url: URL
    private let limits: EventLogLimits

    public init(url: URL, limits: EventLogLimits) {
        self.url = url
        self.limits = limits
    }

    /// `~/Library/Application Support/who-needs-sleep/app-events.log`.
    public static func app() -> EventLogFile {
        EventLogFile(url: AppSupport.directory.appendingPathComponent("app-events.log"), limits: .app)
    }

    /// `~/Library/Application Support/who-needs-sleep/watchdog-events.log`.
    public static func watchdog() -> EventLogFile {
        EventLogFile(url: AppSupport.directory.appendingPathComponent("watchdog-events.log"), limits: .watchdog)
    }

    /// Trims first when the lines don't fit, so the file never passes its
    /// size limit, or when the last line was half written, so the new ones
    /// can't make it look whole. If the trim fails, nothing is added.
    public func append(_ lines: Data, at now: Date) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if try size() + lines.count > limits.maxBytes || endsHalfWritten() { try trim(at: now, room: lines.count) }

        let handle = try open(O_WRONLY | O_CREAT | O_APPEND)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        do {
            try handle.write(contentsOf: lines)
        } catch {
            // A full disk can take part of it, and the whole of it is
            // written again later.
            try? handle.truncate(atOffset: end)
            throw error
        }
    }

    /// The file has a last line with no line break.
    private func endsHalfWritten() throws -> Bool {
        guard try size() > 0 else { return false }
        let handle = try open(O_RDONLY)
        defer { try? handle.close() }
        try handle.seek(toOffset: try handle.seekToEnd() - 1)
        return try handle.read(upToCount: 1) != Data([UInt8(ascii: "\n")])
    }

    public func trim(at now: Date) throws {
        try trim(at: now, room: 0)
    }

    private func trim(at now: Date, room: Int) throws {
        guard let log = try readEnd() else { return }
        let kept = EventLogFormat.trimmed(log.data, to: limits, room: room, at: now)
        guard kept != log.data || !log.isWhole else { return }
        try kept.write(to: url, options: .atomic)
        // Private again if the file it replaced wasn't.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// The end of the file, at most twice the size limit, so a file that grew
    /// some other way can't fill the memory. Nil when there's no file.
    private func readEnd() throws -> (data: Data, isWhole: Bool)? {
        guard try size() > 0 else { return nil }
        let handle = try open(O_RDONLY)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        let start = end - min(end, UInt64(2 * limits.maxBytes))
        try handle.seek(toOffset: start)
        return (try handle.readToEnd() ?? Data(), start == 0)
    }

    /// 0 when there's no file.
    private func size() throws -> Int {
        var info = stat()
        if stat(url.path, &info) == 0 { return Int(info.st_size) }
        if errno == ENOENT { return 0 }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private func open(_ flags: Int32) throws -> FileHandle {
        let descriptor = Darwin.open(url.path, flags | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
    }
}
