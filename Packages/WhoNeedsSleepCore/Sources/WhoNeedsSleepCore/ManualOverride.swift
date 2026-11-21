import Foundation

/// The user's choice to keep the Mac armed for a while, whether or not a
/// watched agent is busy. It ends on its own at `end`, unless the user picked
/// "until I turn it off".
public struct ManualOverride: Sendable, Equatable, Codable {
    /// Nil until the user turns it off.
    public var end: Date?
    /// When the user chose it, so launch resumes it only within the same
    /// boot. Nil when unknown, which never resumes.
    public var chosenAt: Date?

    public init(until end: Date?, chosenAt: Date? = nil) {
        self.end = end
        self.chosenAt = chosenAt
    }

    /// An override chosen at `now`, for `duration`, or until the user turns
    /// it off when nil.
    public static func starting(at now: Date, for duration: TimeInterval?) -> ManualOverride {
        ManualOverride(until: duration.map { now + $0 }, chosenAt: now)
    }

    /// Whether it still arms at `now`.
    public func isActive(at now: Date) -> Bool {
        guard let end else { return true }
        return now < end
    }
}

extension Date {
    /// The 24-hour local time, such as "14:32", used in arming and disarm
    /// reasons and the menu.
    public var clockTime: String {
        clockTime(in: .current)
    }

    func clockTime(in calendar: Calendar) -> String {
        let time = calendar.dateComponents([.hour, .minute], from: self)
        return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }
}
