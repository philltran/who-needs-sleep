import Foundation

/// The safety rules that latch when they fire with the lid closed or unknown
/// (ADR-0013). Fail closed is a safety rule that never latches, so it isn't
/// a case here.
public enum SafetyRule: Sendable, Equatable, CustomStringConvertible {
    /// A lid-closed session lasted the battery cap on battery.
    case batteryCap(Duration)
    /// On battery at or below the battery floor.
    case batteryFloor(percent: Int, floor: Int)
    /// The thermal rule: serious for the debounce, or critical.
    case thermal(ThermalLevel)
    /// Warm for this long in a lid-closed session on battery.
    case hotBag(Duration)

    public var description: String {
        switch self {
        case .batteryCap(let cap): "on battery for \(cap.spoken) with the lid closed (battery cap)"
        case .batteryFloor(let percent, let floor): "battery at \(percent)%, at or below the \(floor)% floor"
        case .thermal(.critical): "the Mac is running critically hot"
        case .thermal(.serious): "the Mac is running seriously hot"
        case .thermal(let level): "the Mac's thermal state is \(level.rawValue)"
        case .hotBag(let warm): "warm for \(warm.spoken) with the lid closed on battery (hot bag)"
        }
    }
}

extension SafetyRule: Codable {
    /// The rule as `safety-latch.json` stores it, with a duration in whole
    /// seconds.
    private enum Stored: Codable {
        case batteryCap(seconds: Int64)
        case batteryFloor(percent: Int, floor: Int)
        case thermal(ThermalLevel)
        case hotBag(seconds: Int64)
    }

    public init(from decoder: any Decoder) throws {
        self =
            switch try Stored(from: decoder) {
            case .batteryCap(let seconds): .batteryCap(.seconds(seconds))
            case .batteryFloor(let percent, let floor): .batteryFloor(percent: percent, floor: floor)
            case .thermal(let level): .thermal(level)
            case .hotBag(let seconds): .hotBag(.seconds(seconds))
            }
    }

    public func encode(to encoder: any Encoder) throws {
        let stored: Stored =
            switch self {
            case .batteryCap(let cap): .batteryCap(seconds: cap.components.seconds)
            case .batteryFloor(let percent, let floor): .batteryFloor(percent: percent, floor: floor)
            case .thermal(let level): .thermal(level)
            case .hotBag(let warm): .hotBag(seconds: warm.components.seconds)
            }
        try stored.encode(to: encoder)
    }
}
