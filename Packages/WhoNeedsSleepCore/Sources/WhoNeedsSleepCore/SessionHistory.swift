import Foundation

/// The session log as the History window and `wns log` show it: every kept
/// lid-closed session, newest first. It's the `log` answer on the socket and
/// what `wns log --json` prints, in the shape `docs/cli.md` documents.
public struct SessionHistory: Sendable, Equatable, Codable {
    /// Newest first.
    public var sessions: [Entry]

    public init(sessions: [Entry]) {
        self.sessions = sessions
    }

    /// `log` is the session log's own order, oldest first, read as if
    /// recorded again, so a log an earlier version wrote with a start
    /// repeated still shows each session once.
    public init(_ log: [LidClosedSession]) {
        self.init(sessions: log.recordedAgain.reversed().map(Entry.init))
    }

    /// What the History window and `wns log` say when the log can't be read.
    public static let unreadable = "the session log can't be read"

    /// Throws when the log can't be read, so an unreadable log is never
    /// shown as an empty history.
    public static func read(from log: any SessionLog) throws(JournalError) -> SessionHistory {
        SessionHistory(try log.read())
    }

    /// One lid-closed session, with the reasons in the menu's words. Every
    /// key is always present: one that's unknown is null.
    public struct Entry: Sendable, Equatable, Codable {
        public var start: Date
        public var end: Date
        /// Nil when unknown.
        public var armingReason: String?
        /// Nil when the lid opened while the app was armed.
        public var disarmReason: String?
        /// When the app disarmed; for a session the app stopped during, the
        /// last time it was known to be running.
        public var disarmedAt: Date?
        /// The first time macOS was seen going to sleep after the disarm.
        public var sleptAt: Date?
        /// The app stopped (a crash, a quit or a restart) during the session.
        public var appStopped: Bool
        public var batteryAtStart: Int?
        public var batteryAtEnd: Int?
        public var peakThermal: ThermalLevel?
        /// Oldest first: of more than 100, the first 10 then the last 90.
        public var networkEvents: [NetworkEvent]
        /// How many network events weren't kept, between the first 10 and
        /// the last 90; 0 when none was dropped.
        public var networkEventsDropped: Int
        public var deskMode: Bool

        public init(
            start: Date, end: Date, armingReason: String?, disarmReason: String?, disarmedAt: Date?, sleptAt: Date?,
            appStopped: Bool, batteryAtStart: Int?, batteryAtEnd: Int?, peakThermal: ThermalLevel?,
            networkEvents: [NetworkEvent], networkEventsDropped: Int = 0, deskMode: Bool
        ) {
            self.start = start
            self.end = end
            self.armingReason = armingReason
            self.disarmReason = disarmReason
            self.disarmedAt = disarmedAt
            self.sleptAt = sleptAt
            self.appStopped = appStopped
            self.batteryAtStart = batteryAtStart
            self.batteryAtEnd = batteryAtEnd
            self.peakThermal = peakThermal
            self.networkEvents = networkEvents
            self.networkEventsDropped = networkEventsDropped
            self.deskMode = deskMode
        }

        public init(_ session: LidClosedSession) {
            self.init(
                start: session.start, end: session.end, armingReason: session.armingReason?.description,
                disarmReason: session.disarm?.reason, disarmedAt: session.disarm?.at, sleptAt: session.disarm?.sleptAt,
                appStopped: session.disarm?.appStopped ?? false, batteryAtStart: session.batteryAtStart,
                batteryAtEnd: session.batteryAtEnd, peakThermal: session.peakThermal,
                networkEvents: session.networkEvents, networkEventsDropped: session.networkEventsDropped,
                deskMode: session.deskMode)
        }

        /// Percentage points used; negative when it charged. Nil when either
        /// end couldn't be read.
        public var batteryUsed: Int? {
            guard let batteryAtStart, let batteryAtEnd else { return nil }
            return batteryAtStart - batteryAtEnd
        }

        private enum CodingKeys: String, CodingKey {
            case start, end, armingReason, disarmReason, disarmedAt, sleptAt, appStopped, batteryAtStart,
                batteryAtEnd, batteryUsed, peakThermal, networkEvents, networkEventsDropped, deskMode
        }

        /// `batteryUsed` is worked out again from the two readings. An answer
        /// with no `networkEventsDropped`, or one below 0, reads as having
        /// dropped none.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            start = try container.decode(Date.self, forKey: .start)
            end = try container.decode(Date.self, forKey: .end)
            armingReason = try container.decodeIfPresent(String.self, forKey: .armingReason)
            disarmReason = try container.decodeIfPresent(String.self, forKey: .disarmReason)
            disarmedAt = try container.decodeIfPresent(Date.self, forKey: .disarmedAt)
            sleptAt = try container.decodeIfPresent(Date.self, forKey: .sleptAt)
            appStopped = try container.decode(Bool.self, forKey: .appStopped)
            batteryAtStart = try container.decodeIfPresent(Int.self, forKey: .batteryAtStart)
            batteryAtEnd = try container.decodeIfPresent(Int.self, forKey: .batteryAtEnd)
            peakThermal = try container.decodeIfPresent(ThermalLevel.self, forKey: .peakThermal)
            networkEvents = try container.decode([NetworkEvent].self, forKey: .networkEvents)
            let dropped = try container.decodeIfPresent(Int.self, forKey: .networkEventsDropped) ?? 0
            networkEventsDropped = max(0, dropped)
            deskMode = try container.decode(Bool.self, forKey: .deskMode)
        }

        /// Writes nulls rather than leaving keys out, so the shape never
        /// changes.
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(start, forKey: .start)
            try container.encode(end, forKey: .end)
            try container.encode(armingReason, forKey: .armingReason)
            try container.encode(disarmReason, forKey: .disarmReason)
            try container.encode(disarmedAt, forKey: .disarmedAt)
            try container.encode(sleptAt, forKey: .sleptAt)
            try container.encode(appStopped, forKey: .appStopped)
            try container.encode(batteryAtStart, forKey: .batteryAtStart)
            try container.encode(batteryAtEnd, forKey: .batteryAtEnd)
            try container.encode(batteryUsed, forKey: .batteryUsed)
            try container.encode(peakThermal, forKey: .peakThermal)
            try container.encode(networkEvents, forKey: .networkEvents)
            try container.encode(networkEventsDropped, forKey: .networkEventsDropped)
            try container.encode(deskMode, forKey: .deskMode)
        }
    }
}

/// One session as the History window's row shows it, and `wns log` prints
/// it: the text of each field, from one place, so the two can't disagree.
public struct HistoryRow: Sendable, Equatable, Identifiable {
    /// The session's start, which the session log keeps unique.
    public var id: Date
    /// "2026-11-20 09:00".
    public var start: String
    /// "11:02", or with the date when it isn't the start's day.
    public var end: String
    public var armingReason: String
    /// With when the app disarmed and when the Mac slept.
    public var disarmReason: String
    public var batteryUsed: String
    public var peakThermal: String
    /// The network gaps and switches, oldest first.
    public var network: String
    /// "desk mode", "app stopped", both, or empty.
    public var notes: String

    public init(
        id: Date, start: String, end: String, armingReason: String, disarmReason: String, batteryUsed: String,
        peakThermal: String, network: String, notes: String
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.armingReason = armingReason
        self.disarmReason = disarmReason
        self.batteryUsed = batteryUsed
        self.peakThermal = peakThermal
        self.network = network
        self.notes = notes
    }
}

extension SessionHistory {
    /// What the History window and `wns log` say when there are no sessions.
    public static let empty = "No lid-closed sessions yet."

    /// `wns log` for a person: each session's row, newest first, one field
    /// per line, with times in `timeZone`.
    public func humanReadable(in timeZone: TimeZone = .current) -> String {
        guard !sessions.isEmpty else { return Self.empty + "\n" }
        let blocks = sessions.map { entry in
            let row = entry.row(in: timeZone)
            return [
                "\(row.start) – \(row.end)" + (row.notes.isEmpty ? "" : " (\(row.notes))"),
                "  Arming reason: \(row.armingReason)",
                "  Disarm reason: \(row.disarmReason)",
                "  Battery used: \(row.batteryUsed)",
                "  Peak thermal: \(row.peakThermal)",
                "  Network: \(row.network)",
            ].joined(separator: "\n")
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// `humanReadable(in:)` in the Mac's time zone.
    public var humanReadable: String {
        humanReadable()
    }
}

extension SessionHistory.Entry {
    /// The row's text, with times in `timeZone`; `unknown` for what
    /// couldn't be read.
    public func row(in timeZone: TimeZone = .current) -> HistoryRow {
        let times = HistoryTimes(start: start, timeZone: timeZone)
        let notes = [deskMode ? "desk mode" : nil, appStopped ? "app stopped" : nil].compactMap(\.self)
        return HistoryRow(
            id: start, start: times.full(start), end: times.time(end), armingReason: armingReason ?? "unknown",
            disarmReason: disarmText(times), batteryUsed: batteryText, peakThermal: peakThermal?.rawValue ?? "unknown",
            network: networkText(times), notes: notes.joined(separator: ", "))
    }

    /// When the session log dropped some, it says how many were dropped, in
    /// place after the first 10.
    private func networkText(_ times: HistoryTimes) -> String {
        guard !networkEvents.isEmpty || networkEventsDropped > 0 else { return "none" }
        var events = networkEvents.map { "\($0.kind.phrase) at \(times.time($0.at))" }
        if networkEventsDropped > 0 {
            let gap = min(FileSessionLog.retainedNetworkEventsFirst, events.count)
            events.insert("(\(networkEventsDropped) more not kept)", at: gap)
        }
        return events.joined(separator: ", ")
    }

    private func disarmText(_ times: HistoryTimes) -> String {
        guard let disarmReason else { return "none (the lid opened while armed)" }
        guard let disarmedAt else { return disarmReason }
        if appStopped { return "the app stopped after \(times.time(disarmedAt))" }
        let slept = sleptAt.map { "; Mac slept at \(times.time($0))" } ?? ""
        return "\(disarmReason) at \(times.time(disarmedAt))\(slept)"
    }

    private var batteryText: String {
        guard let batteryUsed, let batteryAtStart, let batteryAtEnd else { return "unknown" }
        let readings = "(\(batteryAtStart)% to \(batteryAtEnd)%)"
        return batteryUsed < 0 ? "charged \(-batteryUsed)% \(readings)" : "\(batteryUsed)% \(readings)"
    }
}

/// A session's times: the date and 24-hour time for its start, and the time
/// alone for later times on the same day.
private struct HistoryTimes {
    let calendar: Calendar
    let startDay: DateComponents

    init(start: Date, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        startDay = calendar.dateComponents([.year, .month, .day], from: start)
    }

    func full(_ date: Date) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d ", day.year ?? 0, day.month ?? 0, day.day ?? 0) + clock(date)
    }

    /// With the date when it isn't the start's day.
    func time(_ date: Date) -> String {
        calendar.dateComponents([.year, .month, .day], from: date) == startDay ? clock(date) : full(date)
    }

    private func clock(_ date: Date) -> String {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }
}

extension NetworkEvent.Kind {
    fileprivate var phrase: String {
        switch self {
        case .wentOffline: "went offline"
        case .cameBackOnline: "back online"
        case .joinedHotspot: "joined the hotspot"
        case .switchedBack: "switched back"
        }
    }
}
