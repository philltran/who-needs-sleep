import Foundation
import os

/// Registering the watchdog's LaunchAgent, and reading what macOS pins it to.
/// The real one is `WatchdogLaunchAgent`; tests use fakes and never register.
public protocol WatchdogLaunchService: Sendable {
    func registration() async -> WatchdogRegistration
    func register() throws
    /// Returns once the running watchdog has been killed, so it's safe to
    /// register again.
    func unregister() async throws
    /// The bundled watchdog's identity now; nil when it can't be read.
    func bundledIdentity() -> WatchdogIdentity?
}

/// The app's side of a turn-on flow: the heartbeats and the replies they
/// bring, kept in `WatchdogMonitor`.
@MainActor
public protocol WatchdogTurnOnLink: AnyObject {
    /// The flow is starting, before its first unregister or register: every
    /// reply so far stops counting.
    func turnOnStarted()
    /// The flow may retry: every reply so far stops counting again, until
    /// the retry registers.
    func discardReplies()
    /// A register succeeded: only replies to heartbeats sent from now count.
    func registered()
    /// Sends a heartbeat, or none while the app's lid guard has never opened
    /// (#70), so a flow then hears nothing.
    func sendHeartbeat()
    /// Whether the watchdog registered last has replied.
    var heardSinceRegistered: Bool { get }
    /// The flow has ended, whether or not it worked.
    func turnOnEnded()
}

/// The app's side of a turn-off flow.
@MainActor
public protocol WatchdogTurnOffLink: AnyObject {
    /// The app is armed now, or a failed clear may have left the lid-sleep
    /// flag set: what its heartbeats tell the watchdog. The flow is refused
    /// then, since the watchdog is what would clear the flag after a crash.
    var needsWatchdog: Bool { get }
    /// The flow is starting, before its unregister: the app counts the
    /// watchdog as off from now on, so nothing arms on it while it goes
    /// (fail closed), and no reply so far counts.
    func turnOffStarted()
    /// The flow has ended, `unregistered` or not: health rounds take over.
    func turnOffEnded(unregistered: Bool)
}

/// Turns the watchdog on, and on again, and records the identity each
/// registration pinned so a later change shows as a problem; and turns it
/// off. Only the user's buttons call it, the turn-ons only for the fix the
/// state still offers and the turn-off only while the app doesn't need its
/// watchdog; nothing registers or unregisters the watchdog on its own.
///
/// A register can pin a stale launch constraint: when the old watchdog is
/// still running as the user clicks, launchd then refuses the new one, and
/// the stored item is refreshed only after that failed spawn. So after each
/// click's register the flow waits for a reply from the new registration,
/// and without one turns the watchdog on once more. That reading is inferred
/// from the logs of two hardware runs, not documented by Apple (ADR-0003).
@MainActor
public final class WatchdogRegistrar {
    /// The settings key holding the recorded identity, as JSON.
    public static let recordedIdentityKey = "watchdogRecordedIdentity"
    /// How long a flow waits for the new registration's reply before turning
    /// the watchdog on once more. The stored item was refreshed about 10 s
    /// after the failed spawn in both hardware runs.
    public static let replyWait: Duration = .seconds(20)
    /// How often a flow heartbeats while it waits, much more often than the
    /// app's usual heartbeat.
    public static let waitHeartbeatInterval: Duration = .seconds(2)
    /// A last wait, with no heartbeat, for a reply still in flight when
    /// `replyWait` runs out, so a working watchdog isn't turned on again.
    public static let finalReplyGrace: Duration = .seconds(1)
    private static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "watchdog")

    /// A flow is running; another click does nothing until it ends.
    public private(set) var isTurningOn = false

    /// A turn-off is running; neither a turn-on nor another turn-off starts
    /// until it ends.
    public private(set) var isTurningOff = false

    private let service: any WatchdogLaunchService
    private let store: any SettingsStore
    private let sleep: @MainActor @Sendable (Duration) async -> Void

    public init(
        service: any WatchdogLaunchService, defaults store: any SettingsStore,
        sleep: @escaping @MainActor @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.service = service
        self.store = store
        self.sleep = sleep
    }

    /// The identity recorded when the watchdog was last turned on. Nil when
    /// none was, as for an install turned on before identities were recorded,
    /// or when the record can't be decoded; health then comes from the
    /// replies alone.
    public var recordedIdentity: WatchdogIdentity? {
        guard let data = store.object(forKey: Self.recordedIdentityKey) as? Data else { return nil }
        return try? JSONDecoder().decode(WatchdogIdentity.self, from: data)
    }

    /// "Turn On Watchdog": registers and records, retrying once.
    public func turnOn(offeredBy state: Decision, link: any WatchdogTurnOnLink) async {
        await run(.turnOn, offeredBy: state, link: link)
    }

    /// "Turn On Watchdog Again": unregisters, registers and records, so macOS
    /// pins the bundled watchdog, retrying once.
    public func turnOnAgain(offeredBy state: Decision, link: any WatchdogTurnOnLink) async {
        await run(.turnOnAgain, offeredBy: state, link: link)
    }

    /// Does nothing unless `state` still offers `fix` and no flow is
    /// running, so a stale menu can't unregister the watchdog of an armed
    /// app. Stops at the first failure.
    private func run(_ fix: WatchdogFix, offeredBy state: Decision, link: any WatchdogTurnOnLink) async {
        guard !isTurningOn else {
            Self.logger.notice("not turning the watchdog on: it's already being turned on")
            return
        }
        guard !isTurningOff else {
            Self.logger.notice("not turning the watchdog on: it's being turned off")
            return
        }
        guard state.watchdogFix == fix else {
            Self.logger.notice("not turning the watchdog on: the menu was stale (\(state.description, privacy: .public))")
            return
        }
        isTurningOn = true
        defer { isTurningOn = false }
        link.turnOnStarted()
        defer { link.turnOnEnded() }

        guard await turnOn(unregisteringFirst: fix == .turnOnAgain, link: link) else { return }
        guard await !heardFromNewRegistration(link) else { return }
        // No reply has counted since the register, so the watchdog hasn't
        // been healthy and the app hasn't armed on it. Replies stop counting
        // now, with no wait in between, so one landing during the retry
        // can't make it healthy before the retry registers.
        link.discardReplies()
        let registration = await service.registration()
        guard registration == .enabled else {
            // Not a stale pin: the menu offers this problem's own fix.
            Self.logger.error(
                "no reply from the newly registered watchdog, which reads \(String(describing: registration), privacy: .public); not turning it on again")
            return
        }
        Self.logger.error("no reply from the newly registered watchdog; turning it on once more")
        _ = await turnOn(unregisteringFirst: true, link: link)
    }

    /// "Turn Off Watchdog": unregisters it, waiting for that to finish, then
    /// clears the recorded identity. Does nothing while another flow runs,
    /// or while the app needs its watchdog, as the menu showed (`state`, the
    /// state it was clicked in) or as it is now. Without a watchdog, health
    /// reads it as not registered, as when it's turned off in System
    /// Settings, so the app can't arm until it's turned on again.
    public func turnOff(offeredBy state: Decision, link: any WatchdogTurnOffLink) async {
        guard !isTurningOn, !isTurningOff else {
            Self.logger.notice("not turning the watchdog off: it's already being turned on or off")
            return
        }
        guard !state.isArmed, !link.needsWatchdog else {
            Self.logger.notice(
                "not turning the watchdog off: the app is armed, or its lid-sleep flag may still be set (\(state.description, privacy: .public))")
            return
        }
        isTurningOff = true
        defer { isTurningOff = false }
        // Before the first suspension, so nothing arms between the check
        // above and the unregister.
        link.turnOffStarted()

        do {
            try await service.unregister()
        } catch {
            // Still registered, so the record still says what it pinned.
            Self.logger.error("couldn't turn the watchdog off: \(String(describing: error), privacy: .public)")
            link.turnOffEnded(unregistered: false)
            return
        }
        store.removeObject(forKey: Self.recordedIdentityKey)
        Self.logger.notice("turned the watchdog off and cleared its recorded identity")
        link.turnOffEnded(unregistered: true)
    }

    /// One attempt: unregisters if asked, waiting for it to finish, then
    /// registers and records. False when a step failed.
    private func turnOn(unregisteringFirst: Bool, link: any WatchdogTurnOnLink) async -> Bool {
        if unregisteringFirst {
            do {
                try await service.unregister()
                Self.logger.notice("unregistered the watchdog to turn it on again")
            } catch {
                Self.logger.error("couldn't unregister the watchdog: \(String(describing: error), privacy: .public)")
                return false
            }
        }
        do {
            try service.register()
            Self.logger.notice("registered the watchdog")
        } catch {
            Self.logger.error("couldn't register the watchdog: \(String(describing: error), privacy: .public)")
            return false
        }
        link.registered()
        recordIdentity()
        return true
    }

    /// Heartbeats every `waitHeartbeatInterval` until the new registration
    /// replies or `replyWait` has passed, then waits `finalReplyGrace` more.
    private func heardFromNewRegistration(_ link: any WatchdogTurnOnLink) async -> Bool {
        var waited = Duration.zero
        while waited < Self.replyWait {
            link.sendHeartbeat()
            await sleep(Self.waitHeartbeatInterval)
            waited += Self.waitHeartbeatInterval
            if link.heardSinceRegistered { return true }
        }
        await sleep(Self.finalReplyGrace)
        return link.heardSinceRegistered
    }

    /// An identity that can't be read clears the record rather than keeping a
    /// stale one that would later read as changed.
    private func recordIdentity() {
        guard let identity = service.bundledIdentity(), let data = try? JSONEncoder().encode(identity) else {
            Self.logger.error("can't read the watchdog's identity; nothing recorded")
            store.removeObject(forKey: Self.recordedIdentityKey)
            return
        }
        store.set(data, forKey: Self.recordedIdentityKey)
        Self.logger.notice("recorded the watchdog's identity: \(String(describing: identity), privacy: .public)")
    }
}

extension WatchdogRegistration {
    /// Registered with macOS, enabled or awaiting approval, so the menu
    /// offers Turn Off Watchdog.
    public var offersTurnOff: Bool {
        switch self {
        case .enabled, .requiresApproval: true
        case .notRegistered, .notFound: false
        }
    }
}
