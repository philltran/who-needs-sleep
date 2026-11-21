import Foundation
import Observation

/// The lid-open summary: the short account of the latest lid-closed session
/// of a lid closure, shown when the lid opens, in the menu and as a
/// notification.
public struct LidOpenSummary: Sendable, Equatable {
    /// Shorter sessions get no summary.
    public static let minimumLength: TimeInterval = 60

    public var session: LidClosedSession

    /// Whether it's posted as a notification as well as shown in the menu.
    /// A session the app stopped during isn't: it's found at launch, or
    /// ends before the launch pass, so the app wasn't there to see it end.
    public var notifies: Bool {
        session.disarm?.appStopped != true
    }

    /// Nil when the session gets no summary: one that lasted a minute or
    /// less, or a desk-mode session.
    public init?(_ session: LidClosedSession) {
        guard session.end.timeIntervalSince(session.start) > Self.minimumLength, !session.deskMode else { return nil }
        self.session = session
    }

    /// "Last lid-closed session: 2 h. Disarmed after 2 h battery cap — Mac
    /// slept at 14:32."
    public var menuLine: String {
        if let stopped = stoppedAfter { return "Last lid-closed session: \(length) — the app stopped after \(stopped)." }
        return "Last lid-closed session: \(length). \(outcome)."
    }

    public var notificationTitle: String {
        "Lid-closed session: \(length)"
    }

    public var notificationBody: String {
        if let stopped = stoppedAfter { return "The app stopped after \(stopped)." }
        return "\(outcome)."
    }

    /// For a session the app stopped during, the last time it was known to
    /// be running.
    private var stoppedAfter: String? {
        guard let disarm = session.disarm, disarm.appStopped else { return nil }
        return disarm.at.clockTime
    }

    /// How long it lasted, in whole minutes.
    private var length: String {
        let minutes = Int64(session.end.timeIntervalSince(session.start) / 60)
        return Duration.seconds(minutes * 60).spoken
    }

    /// How it ended: the disarm reason and when the Mac was seen going to
    /// sleep, or else when the app disarmed; or that it stayed armed.
    private var outcome: String {
        guard let disarm = session.disarm else { return "Stayed armed until the lid opened" }
        let disarmed = disarm.rule.map(\.summaryPhrase) ?? "Disarmed (\(disarm.reason))"
        let when = disarm.sleptAt.map { "Mac slept at \($0.clockTime)" } ?? "disarmed at \(disarm.at.clockTime)"
        return "\(disarmed) — \(when)"
    }
}

extension SafetyRule {
    /// The rule as the lid-open summary names it: "Disarmed after 2 h
    /// battery cap".
    fileprivate var summaryPhrase: String {
        switch self {
        case .batteryCap(let cap): "Disarmed after \(cap.spoken) battery cap"
        case .batteryFloor(let percent, let floor): "Disarmed at \(percent)% battery (\(floor)% floor)"
        case .thermal(.critical): "Disarmed as the Mac was running critically hot (thermal rule)"
        case .thermal(.serious): "Disarmed as the Mac was running seriously hot (thermal rule)"
        case .thermal(let level): "Disarmed as the Mac's thermal state was \(level.rawValue) (thermal rule)"
        case .hotBag(let warm): "Disarmed after \(warm.spoken) warm on battery (hot bag)"
        }
    }
}

/// Where lid-open summaries and warnings are posted: macOS notifications,
/// behind a thin adapter. They share one permission, asked for the first
/// time either would be shown.
public protocol SummaryNotifications: Sendable {
    /// Asks for permission to notify; macOS asks the user only the first
    /// time. False when it's denied.
    func requestPermission() async -> Bool
    func post(title: String, body: String) async
}

/// Shows each lid-open summary: the "Last lid-closed session" menu line,
/// then a notification if permission allows. Permission is asked the first
/// time a notification would be shown, summary or warning, and the menu line
/// doesn't wait for it or depend on it.
@MainActor
@Observable
public final class LidOpenSummaries {
    /// Nil until the first summary.
    public private(set) var menuLine: String?
    @ObservationIgnored private let notifications: any SummaryNotifications

    public init(notifications: any SummaryNotifications) {
        self.notifications = notifications
    }

    /// At launch: the menu line of the log's latest session that gets a
    /// summary, read as the History window reads it, with no notification.
    /// Nothing when the log can't be read.
    public func seed(from log: any SessionLog) {
        guard let sessions = try? log.read().recordedAgain else { return }
        if let latest = sessions.reversed().lazy.compactMap(LidOpenSummary.init).first {
            menuLine = latest.menuLine
        }
    }

    public func show(_ summary: LidOpenSummary) async {
        menuLine = summary.menuLine
        guard summary.notifies, await notifications.requestPermission() else { return }
        await notifications.post(title: summary.notificationTitle, body: summary.notificationBody)
    }
}
