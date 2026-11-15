import Foundation
import Testing
import WhoNeedsSleepCore

/// The app's end of the heartbeat, driven against a Mach service nothing
/// provides, so XPC fails it on XPC's own queue. Never the real watchdog's.
@Suite("Watchdog link")
@MainActor
struct WatchdogLinkTests {
    @Test("a heartbeat nothing answers fails off the main actor without crashing, and the link drops the connection")
    func unansweredHeartbeat() async throws {
        let link = WatchdogLink(machServiceName: "dev.who-needs-sleep.tests.nobody-\(UUID().uuidString)")
        var replied = false

        link.heartbeat(armed: true) { _ in replied = true }
        #expect(link.isConnected)
        let deadline = ContinuousClock.now + .seconds(5)
        while link.isConnected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(!link.isConnected)
        #expect(!replied)
    }
}
