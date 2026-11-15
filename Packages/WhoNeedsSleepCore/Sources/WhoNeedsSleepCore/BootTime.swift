import Darwin
import Foundation

/// When the Mac last booted, so launch resumes only a manual override chosen
/// since (ADR-0010).
public protocol BootTime: Sendable {
    /// Nil when it can't be read.
    func bootedAt() -> Date?
}

/// The boot time from the `kern.boottime` sysctl.
public struct SysctlBootTime: BootTime {
    public init() {}

    public func bootedAt() -> Date? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, size == MemoryLayout<timeval>.stride,
            boot.tv_sec > 0
        else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000)
    }
}
