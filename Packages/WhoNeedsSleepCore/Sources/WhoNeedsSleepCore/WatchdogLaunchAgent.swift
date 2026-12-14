import Foundation
import ServiceManagement

/// The watchdog's LaunchAgent as `SMAppService` sees it. A thin adapter, used
/// only by the app; it is never registered by tests or agents.
public struct WatchdogLaunchAgent: WatchdogLaunchService {
    private var service: SMAppService { .agent(plistName: WatchdogService.plistName) }

    public init() {}

    public func registration() -> WatchdogRegistration {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    /// Registers the LaunchAgent, which launchd then keeps running. Only the
    /// user's "Turn On Watchdog" and "Turn On Watchdog Again" call this;
    /// nothing registers it on its own.
    public func register() throws {
        try service.register()
    }

    /// Only the user's flows call this: "Turn Off Watchdog", and the turn-on
    /// flows just before registering ("Turn On Watchdog Again", and either
    /// button's one retry).
    /// The asynchronous variant, because the SDK says the synchronous one
    /// doesn't wait for the service to be reaped, while after this one
    /// completes "it is safe to re-register the service" (SMAppService.h,
    /// `unregisterWithCompletionHandler:`).
    public func unregister() async throws {
        try await service.unregister()
    }

    /// The identity of the watchdog executable the bundled plist's
    /// `BundleProgram` names, which is what registering pins.
    public func bundledIdentity() -> WatchdogIdentity? {
        let bundle = Bundle.main.bundleURL
        let plist = bundle.appending(path: "Contents/Library/LaunchAgents/\(WatchdogService.plistName)")
        guard
            let contents = NSDictionary(contentsOf: plist),
            let program = contents["BundleProgram"] as? String
        else { return nil }
        return WatchdogIdentity.read(executableAt: bundle.appending(path: program))
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
