import Foundation

/// The safety latch as journaled (ADR-0013): the rule that fired with the
/// lid closed, and when, so a latch from an earlier boot can be told apart.
public struct SafetyLatch: Sendable, Equatable, Codable {
    /// The battery cap, the battery floor, the thermal rule or the hot bag.
    public var rule: DisarmReason
    public var setAt: Date

    public init(rule: DisarmReason, setAt: Date) {
        self.rule = rule
        self.setAt = setAt
    }

    /// The rules that latch, as they're written.
    private enum StoredRule: Codable {
        case batteryCap(seconds: Int64)
        case batteryFloor(percent: Int, floor: Int)
        case thermal(ThermalLevel)
        case hotBag(seconds: Int64)
    }

    private enum CodingKeys: String, CodingKey {
        case rule, setAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        setAt = try container.decode(Date.self, forKey: .setAt)
        rule =
            switch try container.decode(StoredRule.self, forKey: .rule) {
            case .batteryCap(let seconds): .batteryCap(.seconds(seconds))
            case .batteryFloor(let percent, let floor): .batteryFloor(percent: percent, floor: floor)
            case .thermal(let level): .thermal(level)
            case .hotBag(let seconds): .hotBag(.seconds(seconds))
            }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(setAt, forKey: .setAt)
        let stored: StoredRule =
            switch rule {
            case .batteryCap(let cap): .batteryCap(seconds: cap.components.seconds)
            case .batteryFloor(let percent, let floor): .batteryFloor(percent: percent, floor: floor)
            case .thermal(let level): .thermal(level)
            case .hotBag(let warm): .hotBag(seconds: warm.components.seconds)
            default:
                throw EncodingError.invalidValue(
                    rule, EncodingError.Context(codingPath: [CodingKeys.rule], debugDescription: "not a latching rule"))
            }
        try container.encode(stored, forKey: .rule)
    }
}

/// Where the safety latch survives a crash, a watchdog relaunch and a quit
/// within the same boot.
public protocol SafetyLatchJournal: Sendable {
    /// The stored latch, or nil when there is none.
    func read() throws(JournalError) -> SafetyLatch?
    func write(_ latch: SafetyLatch) throws(JournalError)
    func clear() throws(JournalError)
}

extension SafetyLatchJournal {
    /// The rule the latch holds as the app launches. One set before
    /// `bootedAt` ends with the restart. One that can't be read counts as
    /// set, as does any latch when the boot time can't be read (fail
    /// closed).
    public func latchAtLaunch(bootedAt: Date?) -> DisarmReason? {
        let latch: SafetyLatch?
        do {
            latch = try read()
        } catch {
            return .safetyLatchUnreadable
        }
        guard let latch else { return nil }
        if let bootedAt, latch.setAt < bootedAt { return nil }
        return latch.rule
    }
}

/// The latch as a small JSON file, replaced atomically on each write.
public final class FileSafetyLatchJournal: SafetyLatchJournal {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `~/Library/Application Support/who-needs-sleep/safety-latch.json`.
    public static func standard() -> FileSafetyLatchJournal {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FileSafetyLatchJournal(
            url: support.appendingPathComponent("who-needs-sleep", isDirectory: true)
                .appendingPathComponent("safety-latch.json"))
    }

    public func read() throws(JournalError) -> SafetyLatch? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError { return nil }
            throw .unreadable
        }
        do {
            return try JSONDecoder().decode(SafetyLatch.self, from: data)
        } catch {
            throw .unreadable
        }
    }

    public func write(_ latch: SafetyLatch) throws(JournalError) {
        do {
            let data = try JSONEncoder().encode(latch)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw .unwritable
        }
    }

    public func clear() throws(JournalError) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain, error.code == NSFileNoSuchFileError { return }
            throw .unwritable
        }
    }
}
