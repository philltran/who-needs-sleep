import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import Synchronization

/// The clamshell-flag LidGuard backend (ADR-0001).
///
/// Sets and clears the kernel's lid-sleep-disable flag through the
/// `IOPMrootDomain` user client (`kPMSetClamshellSleepState`), which needs no
/// root. It can read `AppleClamshellCausesSleep` from the I/O Registry, but
/// only as a diagnostic: that value is stale between events (ADR-0007).
///
/// The flag is kernel state with no owning process: it outlives this object
/// and a crash of the process that set it. Callers must disarm on every exit
/// path. Only a reboot is expected to clear it otherwise.
public final class ClamshellFlagLidGuard: LidGuard {
    private let connection: io_connect_t
    private let connectionLost = Mutex(false)

    /// Opens a connection to `IOPMrootDomain`. Opening changes nothing; only
    /// `arm()` and `disarm()` touch the flag.
    public init() throws(LidGuardError) {
        let service = Self.rootDomain()
        guard service != IO_OBJECT_NULL else { throw .serviceNotFound }
        defer { IOObjectRelease(service) }

        var connection = io_connect_t()
        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard result == KERN_SUCCESS else { throw .connectionFailed(kernReturn: result) }
        self.connection = connection
    }

    deinit {
        IOServiceClose(connection)
    }

    public func arm() throws(LidGuardError) {
        try setLidSleepDisabled(true)
    }

    public func disarm() throws(LidGuardError) {
        try setLidSleepDisabled(false)
    }

    public var health: GuardHealth {
        connectionLost.withLock { $0 } ? .cannotConfirm(.connectionLost) : .ok
    }

    /// Reads `AppleClamshellCausesSleep` without opening a connection, so
    /// read-only callers never hold a handle that could change the flag. A
    /// diagnostic only.
    public static func readObservedState() -> LidGuardState {
        observedState(clamshellCausesSleep: readRootDomainProperty(kAppleClamshellCausesSleepKey))
    }

    /// Interprets the `AppleClamshellCausesSleep` registry value.
    public static func observedState(clamshellCausesSleep value: CFTypeRef?) -> LidGuardState {
        // Only a real CFBoolean counts. A number or string that merely looks
        // like "No" is unreadable, so it fails closed.
        guard let value, CFGetTypeID(value) == CFBooleanGetTypeID() else {
            return .cannotConfirm
        }
        let causesSleep = CFBooleanGetValue((value as! CFBoolean))
        return causesSleep ? .disarmed : .armed
    }

    /// Whether the lid is closed, from the lid switch's `AppleClamshellState`;
    /// nil when it can't be read.
    public static func readLidClosed() -> Bool? {
        lidClosed(clamshellState: readRootDomainProperty(kAppleClamshellStateKey))
    }

    /// Interprets the `AppleClamshellState` registry value.
    public static func lidClosed(clamshellState value: CFTypeRef?) -> Bool? {
        guard let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((value as! CFBoolean))
    }

    private func setLidSleepDisabled(_ disabled: Bool) throws(LidGuardError) {
        var input: UInt64 = disabled ? 1 : 0
        let result = IOConnectCallScalarMethod(
            connection, UInt32(kPMSetClamshellSleepState), &input, 1, nil, nil)
        guard result == KERN_SUCCESS else {
            if Self.meansConnectionLost(kernReturn: result) {
                connectionLost.withLock { $0 = true }
            }
            throw .requestFailed(kernReturn: result)
        }
    }

    /// Whether a failed call means the connection itself is gone, rather than
    /// one request being refused.
    public static func meansConnectionLost(kernReturn: kern_return_t) -> Bool {
        [MACH_SEND_INVALID_DEST, MIG_SERVER_DIED, kIOReturnNotOpen].contains(kernReturn)
    }

    private static func rootDomain() -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    }

    /// The raw registry value, or nil when the service or property is missing.
    private static func readRootDomainProperty(_ key: String) -> CFTypeRef? {
        let service = rootDomain()
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
