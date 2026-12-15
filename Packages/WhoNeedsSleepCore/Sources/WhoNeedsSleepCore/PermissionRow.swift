import Foundation

/// The login item as `SMAppService.mainApp` reports it.
public enum LoginItemState: Sendable, Equatable {
    case enabled
    case notRegistered
    /// Registered, but turned off or not yet allowed in Login Items.
    case requiresApproval
    case notFound
}

/// Notification permission, as `UNUserNotificationCenter` reports it.
public enum NotificationPermission: Sendable, Equatable {
    /// Never asked: asked in context, the first time a summary or warning
    /// would be posted.
    case notAsked
    case denied
    case allowed
}

/// What a Permissions row's button does. Each is the user's click.
public enum PermissionFix: Sendable, Equatable {
    case turnOnLoginItem
    case openLoginItemsSettings
    case openNotificationSettings
    /// The menu's own watchdog fix, carried out only while the state still
    /// offers it.
    case watchdog(WatchdogFix)
}

/// One approval in the Settings window's Permissions section (#19): its
/// status and the fix its button carries out, if any. No row asks for a
/// permission before it's needed.
public struct PermissionRow: Sendable, Equatable {
    public var status: String
    public var tone: Tone
    public var fix: PermissionFix?

    /// How the status is shown.
    public enum Tone: Sendable, Equatable {
        /// Granted and working.
        case ok
        /// Neither a fault nor granted: the user's choice, not asked yet, or
        /// still being checked. No warning colour.
        case neutral
        /// Something the user should fix.
        case attention
    }

    public init(status: String, tone: Tone, fix: PermissionFix?) {
        self.status = status
        self.tone = tone
        self.fix = fix
    }

    public static func loginItem(_ state: LoginItemState) -> PermissionRow {
        switch state {
        case .enabled: PermissionRow(status: "On", tone: .ok, fix: nil)
        // Off is the user's choice, not a fault.
        case .notRegistered: PermissionRow(status: "Off", tone: .neutral, fix: .turnOnLoginItem)
        case .requiresApproval:
            PermissionRow(status: "Needs approval in Login Items", tone: .attention, fix: .openLoginItemsSettings)
        case .notFound:
            PermissionRow(
                status: "macOS can't find the app to open at login", tone: .attention, fix: .openLoginItemsSettings)
        }
    }

    public static func notifications(_ permission: NotificationPermission) -> PermissionRow {
        switch permission {
        case .notAsked:
            PermissionRow(
                status: "Not asked yet: asked the first time there's something to show", tone: .neutral, fix: nil)
        case .denied:
            PermissionRow(
                status: "Off: warnings and summaries show in the menu only", tone: .attention,
                fix: .openNotificationSettings)
        case .allowed: PermissionRow(status: "On", tone: .ok, fix: nil)
        }
    }

    /// `fix` is the state's `watchdogFix`, so the button offers exactly what
    /// the menu does. While the app is `checking` (starting up), the health
    /// isn't known yet.
    public static func watchdog(_ health: WatchdogHealth, fix: WatchdogFix?, checking: Bool) -> PermissionRow {
        if checking { return PermissionRow(status: "Checking…", tone: .neutral, fix: nil) }
        switch health {
        case .healthy:
            return PermissionRow(status: "On", tone: .ok, fix: nil)
        case .unhealthy(let problem):
            let text = problem.description
            return PermissionRow(
                status: text.prefix(1).uppercased() + text.dropFirst(), tone: .attention,
                fix: fix.map { .watchdog($0) })
        }
    }
}
