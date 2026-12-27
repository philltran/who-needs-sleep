import Darwin
import Foundation
import IOKit.pwr_mgt

/// Reads a SystemSnapshot from the running system: every process from
/// `libproc`, its arguments from `KERN_PROCARGS2` (and its executable path,
/// once its file has been deleted), its reaped children's elapsed time from
/// `proc_pid_rusage`, and the power assertions by owning process from IOKit.
/// Read-only; it changes nothing.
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
        let started = processArguments(pid)
        return ProcessRecord(
            pid: pid, parentPID: pid_t(info.pbi_ppid), startTime: startTime,
            executablePath: executablePath(pid) ?? started.flatMap { startedPath($0.executablePath) } ?? "",
            arguments: started?.arguments ?? [],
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

    /// The kernel's path of the running executable, or nil when it has none:
    /// the process is exiting, or its file was deleted while it keeps running,
    /// for days in some cases (#84). An app update can do that, by moving the
    /// old file aside and then deleting it. A file only moved, or replaced
    /// where it is, still has its path.
    private static func executablePath(_ pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE is a macro Swift doesn't import.
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    /// The exec path with its links resolved, or nil when it can't stand in for
    /// the kernel's path. Used only once the kernel can't name the running
    /// file, because it was deleted, so part of the path may be missing: each
    /// link is followed on its own, as it is now, and what's missing stays as
    /// written.
    ///
    /// Links are resolved so a link into an app bundle can't hide the bundle
    /// from a pattern that leaves bundles out. A relative path is no use for
    /// the same reason: the folder it started from may have changed since. Nor
    /// is one with a link that can't be read, or that leads to another volume.
    static func startedPath(_ execPath: String, readLink: (String) -> LinkReading = readLink) -> String? {
        guard execPath.hasPrefix("/") else { return nil }
        var resolved: [Substring] = []
        var pending = Array(execPath.split(separator: "/").reversed())
        var linksFollowed = 0
        while let component = pending.popLast() {
            switch component {
            case ".": continue
            case "..": _ = resolved.popLast()
            default:
                resolved.append(component)
                // Checked before the lookup, which has no time limit.
                guard !leadsToAnotherVolume(resolved) else { return nil }
                let target: String
                switch readLink("/" + resolved.joined(separator: "/")) {
                case .leads(let to): target = to
                case .notALink: continue
                case .unreadable: return nil
                }
                linksFollowed += 1
                // The kernel's own limit; links can lead back to themselves.
                guard linksFollowed <= MAXSYMLINKS else { return nil }
                if target.hasPrefix("/") { resolved = [] } else { resolved.removeLast() }
                pending += target.split(separator: "/").reversed()
            }
        }
        return "/" + resolved.joined(separator: "/")
    }

    /// Whether the path leads into `/Volumes` or `/Network`, where a network
    /// volume that has stopped answering would stall any lookup, and so the
    /// reading. The startup disk ignores case, and shows its own `/Volumes` under
    /// `/System/Volumes/Data` too.
    private static func leadsToAnotherVolume(_ components: [Substring]) -> Bool {
        var top = components.prefix(4).map { $0.lowercased() }
        if top.starts(with: ["system", "volumes", "data"]) { top.removeFirst(3) }
        return top.first == "volumes" || top.first == "network"
    }

    /// What one lookup of a possible symbolic link shows.
    enum LinkReading {
        case leads(to: String)
        /// Something other than a link, or nothing at all.
        case notALink
        /// There may be a link, but it can't be read.
        case unreadable
    }

    private static func readLink(_ path: String) -> LinkReading {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let length = readlink(path, &buffer, buffer.count)
        guard length < 0 else { return .leads(to: String(decoding: buffer.prefix(length), as: UTF8.self)) }
        switch errno {
        case EINVAL, ENOENT, ENOTDIR: return .notALink
        default: return .unreadable
        }
    }

    /// The exec path and arguments the process was started with, or nil when
    /// they can't be read (another user's process).
    private static func processArguments(_ pid: pid_t) -> ProcessArguments? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return ProcessArguments(procargs2: Array(buffer.prefix(size)))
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
