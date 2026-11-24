import Darwin
import Foundation
import IOKit.pwr_mgt

/// Reads a SystemSnapshot from the running system: every process from
/// `libproc`, its arguments from `KERN_PROCARGS2`, its reaped children's
/// elapsed time from `proc_pid_rusage`, and the power assertions by owning
/// process from IOKit. Read-only; it changes nothing.
public enum LiveSystemSnapshot {
    public enum ReadError: Error, Equatable {
        case processListUnreadable
        case assertionsUnreadable(ioReturn: Int32)
    }

    public static func read() throws(ReadError) -> SystemSnapshot {
        SystemSnapshot(processes: try processes(), assertions: try assertions())
    }

    static func processes() throws(ReadError) -> [ProcessRecord] {
        // The count can grow between the two calls, so leave headroom.
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { throw .processListUnreadable }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let bytes = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard bytes > 0 else { throw .processListUnreadable }
        let count = min(Int(bytes), pids.count)
        // Processes that exit mid-read are skipped.
        return pids.prefix(count).filter { $0 > 0 }.compactMap(process)
    }

    private static func process(_ pid: pid_t) -> ProcessRecord? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let startTime = Date(
            timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
        return ProcessRecord(
            pid: pid, parentPID: pid_t(info.pbi_ppid), startTime: startTime,
            executablePath: executablePath(pid), arguments: arguments(pid),
            reapedChildrenElapsed: reapedChildrenElapsed(of: pid))
    }

    /// The elapsed time of the process's children that have ended and been
    /// reaped (`ri_child_elapsed_abstime`, in Mach absolute time units), or
    /// nil when it can't be read. Readable for any same-user process.
    public static func reapedChildrenElapsed(of pid: pid_t) -> UInt64? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? usage.ri_child_elapsed_abstime : nil
    }

    private static func executablePath(_ pid: pid_t) -> String {
        // PROC_PIDPATHINFO_MAXSIZE is a macro Swift doesn't import.
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    /// The arguments after `argv[0]`, or none when they can't be read (another
    /// user's process).
    private static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        return ProcessArguments(procargs2: Array(buffer.prefix(size)))?.arguments ?? []
    }

    static func assertions() throws(ReadError) -> [PowerAssertion] {
        var byProcess: Unmanaged<CFDictionary>?
        let result = IOPMCopyAssertionsByProcess(&byProcess)
        guard result == kIOReturnSuccess, let byProcess else { throw .assertionsUnreadable(ioReturn: result) }
        let dictionary = byProcess.takeRetainedValue() as NSDictionary

        var found: [PowerAssertion] = []
        for (key, value) in dictionary {
            guard let pid = (key as? NSNumber)?.int32Value, let list = value as? [NSDictionary] else { continue }
            for assertion in list {
                if let type = assertion[kIOPMAssertionTypeKey] as? String {
                    found.append(PowerAssertion(pid: pid, type: type))
                }
            }
        }
        return found
    }
}
