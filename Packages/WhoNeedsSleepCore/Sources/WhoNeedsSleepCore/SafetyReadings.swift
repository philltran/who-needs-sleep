import Foundation

/// The power source and the internal battery's charge.
public struct PowerReading: Sendable, Equatable {
    /// On AC whether or not the battery is charging.
    public var onAC: Bool
    public var batteryPercent: Int

    public init(onAC: Bool, batteryPercent: Int) {
        self.onAC = onAC
        self.batteryPercent = batteryPercent
    }
}

/// macOS's thermal state, coolest first.
public enum ThermalLevel: String, Sendable, Equatable, Codable, Comparable, CaseIterable {
    case nominal, fair, serious, critical

    public static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool {
        lhs.rank < rhs.rank
    }

    private var rank: Int {
        switch self {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        }
    }
}

/// What the safety rules read at each decision: the system's readings and
/// the settings. Each is nil when it can't be read.
@MainActor
public protocol SafetySensors: AnyObject {
    func lidClosed() -> Bool?
    func power() -> PowerReading?
    func thermal() -> ThermalLevel?
    /// #11's reading: a display other than the built-in one is online.
    func externalDisplayIsPresent() -> Bool?
    func settings() -> SafetySettings?
}
