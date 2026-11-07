import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt

/// The clamshell-flag LidGuard backend (ADR-0001).
///
/// Sets and clears the kernel's lid-sleep-disable flag through the
/// `IOPMrootDomain` user client (`kPMSetClamshellSleepState`), which needs no
/// root, and reads `AppleClamshellCausesSleep` back from the I/O Registry.
///
/// The flag is kernel state with no owning process: it outlives this object
/// and a crash of the process that set it. Callers must disarm on every exit
/// path. Only a reboot is expected to clear it otherwise.
public final class ClamshellFlagLidGuard: LidGuard {
    private let connection: io_connect_t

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

    public func observedState() -> LidGuardState {
        Self.readObservedState()
    }

    /// Reads the observed state without opening a connection, so read-only
    /// callers never hold a handle that could change the flag.
    public static func readObservedState() -> LidGuardState {
        observedState(clamshellCausesSleep: readClamshellCausesSleep())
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

    private func setLidSleepDisabled(_ disabled: Bool) throws(LidGuardError) {
        var input: UInt64 = disabled ? 1 : 0
        let result = IOConnectCallScalarMethod(
            connection, UInt32(kPMSetClamshellSleepState), &input, 1, nil, nil)
        guard result == KERN_SUCCESS else { throw .requestFailed(kernReturn: result) }
    }

    private static func rootDomain() -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    }

    /// The raw registry value, or nil when the service or property is missing.
    private static func readClamshellCausesSleep() -> CFTypeRef? {
        let service = rootDomain()
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(
            service, kAppleClamshellCausesSleepKey as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue()
    }
}
