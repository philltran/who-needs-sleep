import Darwin
import Foundation
import Synchronization

/// The single-instance lock as an exclusive `flock` on a lock file
/// (ADR-0014). A thin adapter: what a held lock or an error means for
/// startup is `LaunchGate`'s call.
///
/// The kernel releases the lock when the file is closed, which happens when
/// the process ends however it ends, a crash or SIGKILL included. So the
/// watchdog's relaunch after a crash takes it normally. Dropping the object
/// doesn't close the file, so the lock is held until `release()` or the
/// end of the process, never ended early by a deinit.
public final class FileSingleInstanceLock: SingleInstanceLock {
    public let path: String
    /// The open lock file while the lock is held, or nil.
    private let descriptor = Mutex<Int32?>(nil)

    public init(path: String) {
        self.path = path
    }

    /// `~/Library/Application Support/who-needs-sleep/app.lock`. The path
    /// is per user, not per bundle, so a development build and the installed
    /// app share it.
    public static func standard() -> FileSingleInstanceLock {
        FileSingleInstanceLock(path: AppSupport.directory.appendingPathComponent("app.lock").path)
    }

    /// Makes the folder if it's missing (0700), opens the lock file,
    /// creating it, and takes the lock without waiting. Taking it again
    /// while held does nothing.
    public func acquire() throws(SingleInstanceLockError) {
        try descriptor.withLock { (descriptor: inout Int32?) throws(SingleInstanceLockError) in
            guard descriptor == nil else { return }
            // The folder is made 0700, as the socket makes it. One that
            // can't be made shows as the open's error.
            let folder = (path as NSString).deletingLastPathComponent
            let parent = (folder as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            _ = mkdir(folder, 0o700)
            // Close-on-exec, so a tool the app spawns doesn't inherit the
            // open file, which would keep the lock after the app died.
            let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw .systemCallFailed("open", errno: errno) }
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                let error = errno
                if error == EINTR { continue }
                close(fd)
                throw error == EWOULDBLOCK ? .heldByAnotherCopy : .systemCallFailed("flock", errno: error)
            }
            descriptor = fd
        }
    }

    /// Closes the lock file, which releases the lock. The app never calls
    /// this: it holds the lock until it exits.
    public func release() {
        descriptor.withLock { descriptor in
            guard let fd = descriptor else { return }
            close(fd)
            descriptor = nil
        }
    }
}
