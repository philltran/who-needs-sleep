import Darwin
import Foundation
import os

/// Names the watchdog's LaunchAgent is known by, matching its plist in
/// `Contents/Library/LaunchAgents`.
public enum WatchdogService {
    /// The Mach service the plist declares and the watchdog listens on.
    public static let machServiceName = "dev.who-needs-sleep.watchdog"
    public static let plistName = "dev.who-needs-sleep.watchdog.plist"
}

/// The heartbeat, from the app to the watchdog over XPC.
@objc public protocol WatchdogHeartbeat {
    /// The app is alive, and armed or not. The watchdog replies once its own
    /// state machine has handled it, saying whether it could disarm. A
    /// heartbeat it dropped is answered too, with false (#71).
    func heartbeat(armed: Bool, reply: @escaping @Sendable (Bool) -> Void)
}

/// The uptime clock the watchdog and the health check both run on. It pauses
/// while the Mac sleeps, like `DispatchTime`.
public enum UptimeClock {
    public static func now() -> Uptime {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    }
}

/// The app's end of the heartbeat. A thin adapter over `NSXPCConnection`: it
/// only sends and hands back replies. What a reply means for health is
/// `WatchdogMonitor`'s call.
@MainActor
public final class WatchdogLink {
    private nonisolated static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "watchdog")

    private let machServiceName: String
    private var connection: NSXPCConnection?

    /// Whether the link holds a connection. False until the first heartbeat,
    /// and again once XPC has invalidated it.
    package var isConnected: Bool { connection != nil }

    public convenience init() {
        self.init(machServiceName: WatchdogService.machServiceName)
    }

    package init(machServiceName: String) {
        self.machServiceName = machServiceName
    }

    /// Sends one heartbeat. `onReply` gets whether the watchdog can disarm,
    /// on the main actor; it isn't called when no reply comes.
    ///
    /// XPC calls every handler given to it on its own queue, so each is
    /// `@Sendable`: a closure that inherited the main actor would trap there.
    public func heartbeat(armed: Bool, onReply: @escaping @MainActor (Bool) -> Void) {
        let proxy = currentConnection().remoteObjectProxyWithErrorHandler { @Sendable error in
            Self.logger.error("heartbeat failed: \(String(describing: error), privacy: .public)")
        }
        guard let watchdog = proxy as? any WatchdogHeartbeat else { return }
        watchdog.heartbeat(armed: armed) { canDisarm in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { onReply(canDisarm) }
            }
        }
    }

    /// Drops the connection. Safe to call more than once.
    public func invalidate() {
        connection?.invalidate()
        connection = nil
    }

    private func currentConnection() -> NSXPCConnection {
        if let connection { return connection }
        let connection = NSXPCConnection(machServiceName: machServiceName)
        connection.remoteObjectInterface = NSXPCInterface(with: WatchdogHeartbeat.self)
        // A watchdog that crashed is restarted by launchd on the next message,
        // so only an invalidated connection needs replacing.
        connection.invalidationHandler = { @Sendable [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.connection = nil }
            }
        }
        connection.resume()
        self.connection = connection
        return connection
    }
}
