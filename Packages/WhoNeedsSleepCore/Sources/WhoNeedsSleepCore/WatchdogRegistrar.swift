import Foundation
import os

/// Registering the watchdog's LaunchAgent, and reading what macOS pins it to.
/// The real one is `WatchdogLaunchAgent`; tests use fakes and never register.
public protocol WatchdogLaunchService: Sendable {
    func register() throws
    /// Returns once the running watchdog has been killed, so it's safe to
    /// register again.
    func unregister() async throws
    /// The bundled watchdog's identity now; nil when it can't be read.
    func bundledIdentity() -> WatchdogIdentity?
}

/// Turns the watchdog on, and on again, and records the identity each
/// registration pinned so a later change shows as a problem. Only the user's
/// buttons call it; nothing registers the watchdog on its own.
@MainActor
public struct WatchdogRegistrar {
    /// The defaults key holding the recorded identity, as JSON.
    public static let recordedIdentityKey = "watchdogRecordedIdentity"
    private static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "watchdog")

    private let service: any WatchdogLaunchService
    private let defaults: UserDefaults

    public init(service: any WatchdogLaunchService, defaults: UserDefaults) {
        self.service = service
        self.defaults = defaults
    }

    /// The identity recorded when the watchdog was last turned on. Nil when
    /// none was, as for an install turned on before identities were recorded,
    /// or when the record can't be decoded; health then comes from the
    /// replies alone.
    public var recordedIdentity: WatchdogIdentity? {
        guard let data = defaults.data(forKey: Self.recordedIdentityKey) else { return nil }
        return try? JSONDecoder().decode(WatchdogIdentity.self, from: data)
    }

    /// "Turn On Watchdog": registers, then records.
    public func turnOn() {
        guard register() else { return }
        recordIdentity()
    }

    /// "Turn On Watchdog Again": unregisters, registers and records, so macOS
    /// pins the bundled watchdog. Registering waits for the unregister to
    /// finish, so it doesn't race the old watchdog's teardown. Stops at the
    /// first failure. Health is left to the next heartbeat rounds.
    public func turnOnAgain() async {
        do {
            try await service.unregister()
            Self.logger.notice("unregistered the watchdog to turn it on again")
        } catch {
            Self.logger.error("couldn't unregister the watchdog: \(String(describing: error), privacy: .public)")
            return
        }
        guard register() else { return }
        recordIdentity()
    }

    private func register() -> Bool {
        do {
            try service.register()
            Self.logger.notice("registered the watchdog")
            return true
        } catch {
            Self.logger.error("couldn't register the watchdog: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// An identity that can't be read clears the record rather than keeping a
    /// stale one that would later read as changed.
    private func recordIdentity() {
        guard let identity = service.bundledIdentity(), let data = try? JSONEncoder().encode(identity) else {
            Self.logger.error("can't read the watchdog's identity; nothing recorded")
            defaults.removeObject(forKey: Self.recordedIdentityKey)
            return
        }
        defaults.set(data, forKey: Self.recordedIdentityKey)
        Self.logger.notice("recorded the watchdog's identity: \(String(describing: identity), privacy: .public)")
    }
}
