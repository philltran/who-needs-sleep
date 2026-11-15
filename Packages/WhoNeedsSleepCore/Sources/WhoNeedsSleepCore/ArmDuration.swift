import Foundation

/// How long `wns arm --for` keeps the manual override: whole hours and
/// minutes, such as 2h, 90m or 1h30m, longer than zero and at most 24h.
public enum ArmDuration {
    public static let longest: TimeInterval = 24 * 3600

    public enum Problem: Error, Sendable, Equatable, CustomStringConvertible {
        case notADuration(String)
        case notPositive
        case tooLong

        public var description: String {
            switch self {
            case .notADuration(let text):
                "\"\(text)\" isn't a duration; use hours and minutes, such as 2h, 90m or 1h30m"
            case .notPositive: "the duration must be longer than 0m"
            case .tooLong: "the duration can be at most 24h"
            }
        }
    }

    /// The duration in seconds.
    public static func parse(_ text: String) throws(Problem) -> TimeInterval {
        var hours: Int?
        var minutes: Int?
        var digits = ""
        for character in text {
            switch character {
            case "0"..."9":
                digits.append(character)
            // Hours come before minutes, each at most once, each after digits.
            case "h" where hours == nil && minutes == nil && !digits.isEmpty:
                hours = Int(digits) ?? .max
                digits = ""
            case "m" where minutes == nil && !digits.isEmpty:
                minutes = Int(digits) ?? .max
                digits = ""
            default:
                throw .notADuration(text)
            }
        }
        guard digits.isEmpty, hours != nil || minutes != nil else { throw .notADuration(text) }
        // Compared in minutes first, so a huge number can't overflow.
        let longestMinutes = Int(longest) / 60
        let h = hours ?? 0
        let m = minutes ?? 0
        guard h <= longestMinutes / 60, m <= longestMinutes, h * 60 + m <= longestMinutes else { throw .tooLong }
        guard h * 60 + m > 0 else { throw .notPositive }
        return TimeInterval((h * 60 + m) * 60)
    }
}
