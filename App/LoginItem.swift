import AppKit
import os
import ServiceManagement
import UserNotifications
import WhoNeedsSleepCore

/// Start at login, through `SMAppService.mainApp`. A thin adapter: the rows
/// it feeds are decided in `PermissionRow`. Every call runs off the main
/// actor, as `SMAppService` talks to a system service.
enum LoginItem {
    private static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "settings")

    @concurrent
    static func state() async -> LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .notRegistered
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    /// Only the user's choice calls this: the Settings toggle or Fix, or the
    /// first-run window's Done with Start at Login on. Returns the error's
    /// text when it fails.
    @concurrent
    static func set(on: Bool) async -> String? {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try await SMAppService.mainApp.unregister()
            }
            logger.notice("start at login turned \(on ? "on" : "off", privacy: .public)")
            return nil
        } catch {
            logger.error("couldn't turn start at login \(on ? "on" : "off", privacy: .public): \(String(describing: error), privacy: .public)")
            return error.localizedDescription
        }
    }
}

/// System Settings panes the Permissions section and the first-run window open.
@MainActor
enum SystemSettingsPane {
    /// The app's own page under Notifications.
    static func openNotifications() {
        let id = Bundle.main.bundleIdentifier ?? "dev.who-needs-sleep.app"
        open("x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
    }

    /// Lock Screen, for "Require password after screen saver begins or
    /// display is turned off" (ADR-0008).
    static func openLockScreen() {
        open("x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension")
    }

    private static func open(_ address: String) {
        guard let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }
}

extension NotificationPermission {
    /// Reads the permission without asking for it.
    static func current() async -> NotificationPermission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        case .authorized, .provisional: .allowed
        @unknown default: .denied
        }
    }
}

/// Start at login as a Settings tab shows it: polled every 2 s, so a change
/// made in System Settings shows up, with one change at a time. A poll read
/// never overwrites a change's result: none runs while a change is busy,
/// and one that started before a change is dropped.
@MainActor
@Observable
final class LoginItemStatus {
    /// Nil until first read.
    private(set) var state: LoginItemState?
    /// A register or unregister is running; the toggle and button are
    /// disabled meanwhile.
    private(set) var busy = false
    private(set) var error: String?
    /// Counts changes, so a poll read that started before one is dropped.
    private var changes = 0

    /// Runs until the view's task is cancelled.
    func poll() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    func set(on: Bool) async {
        guard !busy else { return }
        busy = true
        changes += 1
        defer { busy = false }
        error = await LoginItem.set(on: on)
        state = await LoginItem.state()
    }

    private func refresh() async {
        guard !busy else { return }
        let started = changes
        let read = await LoginItem.state()
        guard !busy, changes == started else { return }
        state = read
    }
}
