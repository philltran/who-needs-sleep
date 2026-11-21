import Foundation
import os
import UserNotifications
import WhoNeedsSleepCore

/// Lid-open summaries and warnings as macOS notifications. A thin adapter,
/// not unit-tested: the decisions are in `LidOpenSummaries` and
/// `WarningEpisode`.
final class UserNotificationSummaries: NSObject, SummaryNotifications, UNUserNotificationCenterDelegate {
    private static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "sessions")

    /// Shows notifications as banners even while the menu is open, when the
    /// app counts as frontmost.
    func becomeDelegate() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// macOS asks the user only the first time; afterwards this returns
    /// their answer.
    func requestPermission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        } catch {
            Self.logger.error("can't ask for notification permission: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    func post(title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            Self.logger.error("couldn't post a notification: \(String(describing: error), privacy: .public)")
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
