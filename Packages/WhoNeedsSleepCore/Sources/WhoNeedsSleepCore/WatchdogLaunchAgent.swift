import ServiceManagement

/// The watchdog's LaunchAgent as `SMAppService` sees it. A thin adapter, used
/// only by the app; it is never registered by tests or agents.
public enum WatchdogLaunchAgent {
    private static var service: SMAppService { .agent(plistName: WatchdogService.plistName) }

    public static func registration() -> WatchdogRegistration {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    /// Registers the LaunchAgent, which launchd then keeps running. Only the
    /// user's "Turn On Watchdog" calls this; nothing registers it on its own.
    public static func register() throws {
        try service.register()
    }

    public static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
