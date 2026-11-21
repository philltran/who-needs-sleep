import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// Showing a lid-open summary: the menu line always, the notification only
/// with permission, which is asked for the first time a summary is shown.
@MainActor
@Suite("Showing the lid-open summary")
struct LidOpenSummaryShowingTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    var summary: LidOpenSummary {
        LidOpenSummary(
            LidClosedSession(
                start: start, end: start + 7200, armingReason: .agent(name: "Claude Code", pid: 48962),
                disarm: SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7200), batteryAtStart: 80,
                batteryAtEnd: 52, peakThermal: .fair, deskMode: false))!
    }

    @Test("with permission, the summary updates the menu line and is posted")
    func granted() async {
        let notifications = FakeSummaryNotifications(granting: true)
        let summaries = LidOpenSummaries(notifications: notifications)
        #expect(summaries.menuLine == nil)

        await summaries.show(summary)

        #expect(summaries.menuLine == summary.menuLine)
        #expect(notifications.posted == [FakeSummaryNotifications.Posted(title: summary.notificationTitle, body: summary.notificationBody)])
    }

    @Test("with permission denied, there's no notification, but the menu line still updates")
    func denied() async {
        let notifications = FakeSummaryNotifications(granting: false)
        let summaries = LidOpenSummaries(notifications: notifications)

        await summaries.show(summary)

        #expect(summaries.menuLine == summary.menuLine)
        #expect(notifications.posted.isEmpty)
    }

    @Test("at launch, the menu line is the log's latest session that gets a summary, with no notification")
    func seedsFromLog() async throws {
        let notifications = FakeSummaryNotifications(granting: true)
        let summaries = LidOpenSummaries(notifications: notifications)
        let log = FakeSessionLog()
        try log.record(summary.session)
        var deskMode = summary.session
        deskMode.start += 10_000
        deskMode.end += 10_000
        deskMode.deskMode = true
        try log.record(deskMode)

        summaries.seed(from: log)

        #expect(summaries.menuLine == summary.menuLine)
        #expect(notifications.posted.isEmpty)
        #expect(notifications.permissionRequests == 0)
    }

    @Test("at launch, the latest of two sessions that get a summary is the menu line")
    func seedsLatest() throws {
        let summaries = LidOpenSummaries(notifications: FakeSummaryNotifications(granting: true))
        let log = FakeSessionLog()
        var older = summary.session
        older.start -= 10_000
        older.end -= 10_000
        older.disarm = SessionDisarm(.noBusyAgent, at: older.end)
        try log.record(older)
        try log.record(summary.session)

        summaries.seed(from: log)

        #expect(summaries.menuLine == summary.menuLine)
    }

    @Test("at launch, a log an earlier version wrote with a start repeated gives the record History shows")
    func seedsFromLegacyRepeatedStart() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LidOpenSummaryShowingTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("session-log.json")
        var deskMode = summary.session
        deskMode.start += 10_000
        deskMode.end += 10_000
        deskMode.deskMode = true
        var stopped = summary.session
        stopped.end = start + 900
        stopped.disarm = .appStopped(at: start + 900)
        // S, T (no summary), S: the stopped S recorded only because it
        // wasn't the latest.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode([summary.session, deskMode, stopped]).write(to: url)
        let log = FileSessionLog(url: url)
        let summaries = LidOpenSummaries(notifications: FakeSummaryNotifications(granting: true))

        summaries.seed(from: log)

        #expect(summaries.menuLine == summary.menuLine)
        #expect(try SessionHistory.read(from: log).sessions.last == SessionHistory.Entry(summary.session))
    }

    @Test("a summary of a session the app stopped during updates the menu line, with no notification or permission request")
    func appStoppedNotNotified() async throws {
        let notifications = FakeSummaryNotifications(granting: true)
        let summaries = LidOpenSummaries(notifications: notifications)
        var session = summary.session
        session.disarm = .appStopped(at: session.end)
        let stopped = try #require(LidOpenSummary(session))

        await summaries.show(stopped)

        #expect(summaries.menuLine == stopped.menuLine)
        #expect(notifications.permissionRequests == 0)
        #expect(notifications.posted.isEmpty)
    }

    @Test("an empty log leaves the menu line out")
    func seedsNothing() {
        let summaries = LidOpenSummaries(notifications: FakeSummaryNotifications(granting: true))

        summaries.seed(from: FakeSessionLog())

        #expect(summaries.menuLine == nil)
    }

    @Test("permission isn't asked for until a summary is shown")
    func asksAtFirstSummary() async {
        let notifications = FakeSummaryNotifications(granting: true)
        let summaries = LidOpenSummaries(notifications: notifications)
        #expect(notifications.permissionRequests == 0)

        await summaries.show(summary)

        #expect(notifications.permissionRequests == 1)
    }
}

/// Notifications that grant or deny permission, as the test says.
final class FakeSummaryNotifications: SummaryNotifications {
    struct Posted: Equatable {
        var title: String
        var body: String
    }

    private struct Stored {
        var posted: [Posted] = []
        var permissionRequests = 0
    }

    private let granting: Bool
    private let stored = Mutex(Stored())

    init(granting: Bool) {
        self.granting = granting
    }

    var posted: [Posted] { stored.withLock { $0.posted } }
    var permissionRequests: Int { stored.withLock { $0.permissionRequests } }

    func requestPermission() async -> Bool {
        stored.withLock { $0.permissionRequests += 1 }
        return granting
    }

    func post(title: String, body: String) async {
        stored.withLock { $0.posted.append(Posted(title: title, body: body)) }
    }
}
