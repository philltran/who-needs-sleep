import Foundation

/// How long and how large an event log file may get.
public struct EventLogLimits: Sendable, Equatable {
    public var maxAge: TimeInterval
    public var maxBytes: Int

    public init(maxAge: TimeInterval, maxBytes: Int) {
        self.maxAge = maxAge
        self.maxBytes = maxBytes
    }

    private static let thirtyDays: TimeInterval = 30 * 24 * 60 * 60
    /// 5 MB for the two files together. The app has far more to record.
    public static let app = EventLogLimits(maxAge: thirtyDays, maxBytes: 4_000_000)
    public static let watchdog = EventLogLimits(maxAge: thirtyDays, maxBytes: 1_000_000)
}

/// The event log's text: one line per entry, the time in UTC and then what
/// happened.
public enum EventLogFormat {
    private static let timeStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func time(_ date: Date) -> String {
        date.formatted(timeStyle)
    }

    /// The entry with its line break. A line break in the text becomes a
    /// space, so an entry is always one line.
    public static func line(_ event: LogEvent, at date: Date) -> String {
        "\(time(date)) \(event.text.split(whereSeparator: \.isNewline).joined(separator: " "))\n"
    }

    /// The log cut down to `limits`, with room for `room` more bytes: only
    /// whole, dated lines are kept, and the oldest go first. Over the size
    /// limit it goes down to three quarters of it, so a full log isn't
    /// rewritten at every entry.
    ///
    /// The file's order says which entries are older, not their dates, since
    /// the clock can be put back. An entry dated before one written earlier
    /// counts as old as that one. One dated after `now` has no age that can
    /// be told, so it goes once an entry written after it is too old. So
    /// putting the clock back drops nothing, and a wrong date can't keep an
    /// entry for good.
    public static func trimmed(_ log: Data, to limits: EventLogLimits, room: Int, at now: Date) -> Data {
        var lines: [Data.SubSequence] = []
        var dates: [Date?] = []
        var newest: Date?
        // A last line with no line break was half written.
        guard let end = log.lastIndex(of: lineBreak) else { return Data() }
        for line in log[..<end].split(separator: lineBreak) {
            guard let date = date(of: line) else { continue }
            lines.append(line)
            if date <= now {
                newest = max(newest ?? date, date)
                dates.append(newest)
            } else {
                dates.append(nil)
            }
        }
        let oldest = now - limits.maxAge
        var first = (dates.lastIndex { $0.map { $0 < oldest } ?? false } ?? -1) + 1
        var size = lines[first...].reduce(0) { $0 + $1.count + 1 }
        if size + room > limits.maxBytes {
            let target = min(limits.maxBytes / 4 * 3, limits.maxBytes - room)
            while first < lines.count, size > target {
                size -= lines[first].count + 1
                first += 1
            }
        }
        var kept = Data(capacity: size)
        for line in lines[first...] {
            kept.append(line)
            kept.append(lineBreak)
        }
        return kept
    }

    private static let lineBreak = UInt8(ascii: "\n")

    /// When a line was recorded; nil when it isn't an entry.
    private static func date(of line: Data.SubSequence) -> Date? {
        guard let space = line.firstIndex(of: UInt8(ascii: " ")) else { return nil }
        return try? timeStyle.parse(String(decoding: line[..<space], as: UTF8.self))
    }
}
