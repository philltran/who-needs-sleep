import CoreGraphics
import Foundation
import os

/// The display-off backend (ADR-0008): `pmset displaysleepnow` run as the
/// user, which needs no root and changes no setting, and CoreGraphics for the
/// display state. Verified on hardware, not in tests: tests use a fake.
public struct PmsetDisplayPower: DisplayPower {
    private static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "display-off")

    public init() {}

    /// Launches `pmset` without waiting for it; the check about 2 s later
    /// decides whether it worked.
    public func sleepDisplays() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { process in
            let status = process.terminationStatus
            switch process.terminationReason {
            case .uncaughtSignal:
                Self.logger.error("pmset displaysleepnow was killed by signal \(status, privacy: .public)")
            case .exit where status != 0:
                Self.logger.error("pmset displaysleepnow exited with status \(status, privacy: .public)")
            default:
                break
            }
        }
        do {
            try process.run()
        } catch {
            Self.logger.error("can't run pmset displaysleepnow: \(String(describing: error), privacy: .public)")
        }
    }

    /// Online rather than active, so a sleeping external display counts.
    /// Virtual displays (Sidecar, AirPlay, DisplayLink) count too.
    public func externalDisplayIsPresent() -> Bool? {
        guard let displays = Self.displays(CGGetOnlineDisplayList) else {
            Self.logger.error("can't read the online display list")
            return nil
        }
        return displays.contains { CGDisplayIsBuiltin($0) == 0 }
    }

    /// Looks among the online displays, since a sleeping display isn't
    /// active. Nil when there's no built-in display to read.
    public func builtInDisplayIsAsleep() -> Bool? {
        guard let displays = Self.displays(CGGetOnlineDisplayList) else {
            Self.logger.error("can't read the online display list")
            return nil
        }
        guard let builtIn = displays.first(where: { CGDisplayIsBuiltin($0) != 0 }) else {
            // Told apart from a display that's really still on.
            Self.logger.error("the built-in display isn't in the online display list, so it can't be checked")
            return nil
        }
        return CGDisplayIsAsleep(builtIn) != 0
    }

    /// Calls a CoreGraphics display-list function twice, for the count and
    /// then the IDs. Nil when either call fails.
    private static func displays(
        _ list: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError
    ) -> [CGDirectDisplayID]? {
        var count: UInt32 = 0
        guard list(0, nil, &count) == .success else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard list(count, &ids, &count) == .success else { return nil }
        return Array(ids.prefix(Int(count)))
    }
}
