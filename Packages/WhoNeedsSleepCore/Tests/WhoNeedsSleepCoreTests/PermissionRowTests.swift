import Testing
import WhoNeedsSleepCore

/// The Settings window's Permissions rows (#19): each approval's status and
/// the fix its button carries out. No row asks for a permission itself.
@Suite("Permission rows")
struct PermissionRowTests {
    @Test("start at login: on, off (the user's choice, so neutral) with Turn On, or awaiting approval with Login Items", arguments: [
        (LoginItemState.enabled, "On", PermissionRow.Tone.ok, PermissionFix?.none),
        (.notRegistered, "Off", .neutral, .turnOnLoginItem),
        (.requiresApproval, "Needs approval in Login Items", .attention, .openLoginItemsSettings),
        (.notFound, "macOS can't find the app to open at login", .attention, .openLoginItemsSettings),
    ])
    func loginItem(state: LoginItemState, status: String, tone: PermissionRow.Tone, fix: PermissionFix?) {
        #expect(PermissionRow.loginItem(state) == PermissionRow(status: status, tone: tone, fix: fix))
    }

    @Test("notifications not asked yet have no button: they're asked when there's something to show")
    func notificationsNotAsked() {
        let row = PermissionRow.notifications(.notAsked)

        #expect(row == PermissionRow(status: "Not asked yet: asked the first time there's something to show", tone: .neutral, fix: nil))
    }

    @Test("notifications allowed are on; denied open Notifications settings")
    func notificationsAllowedOrDenied() {
        #expect(PermissionRow.notifications(.allowed) == PermissionRow(status: "On", tone: .ok, fix: nil))
        #expect(
            PermissionRow.notifications(.denied)
                == PermissionRow(status: "Off: warnings and summaries show in the menu only", tone: .attention, fix: .openNotificationSettings))
    }

    @Test("a healthy watchdog is on, with no fix")
    func watchdogHealthy() {
        #expect(
            PermissionRow.watchdog(.healthy, fix: nil, checking: false)
                == PermissionRow(status: "On", tone: .ok, fix: nil))
    }

    @Test("an unhealthy watchdog says why and carries the menu's fix")
    func watchdogUnhealthy() {
        #expect(
            PermissionRow.watchdog(.unhealthy(.notRegistered), fix: .turnOn, checking: false)
                == PermissionRow(status: "The watchdog isn't registered", tone: .attention, fix: .watchdog(.turnOn)))
        #expect(
            PermissionRow.watchdog(.unhealthy(.cannotReachPowerManagement), fix: nil, checking: false)
                == PermissionRow(status: "The watchdog can't reach macOS power management", tone: .attention, fix: nil))
    }

    @Test("while the app is starting up, the watchdog is being checked")
    func watchdogChecking() {
        #expect(
            PermissionRow.watchdog(.unhealthy(.notResponding), fix: nil, checking: true)
                == PermissionRow(status: "Checking…", tone: .neutral, fix: nil))
    }
}
