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

    @Test("a link that must refuse the watchdog never connects, so no reply ever comes (fail closed)")
    func refusedWatchdog() async throws {
        let refusal = WatchdogPeerCheck.Refusal.mixed(
            own: .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.app"), peer: .cdhash("bb"))
        let link = WatchdogLink(
            machServiceName: "dev.who-needs-sleep.tests.nobody-\(UUID().uuidString)", peerCheck: .refuse(refusal))
        var replied = false

        link.heartbeat(armed: true) { _ in replied = true }
        // A connected link holds its connection at once (above), so this
        // isn't one XPC has already dropped.
        #expect(!link.isConnected)
        try await Task.sleep(for: .milliseconds(200))

        #expect(!link.isConnected)
        #expect(!replied)
    }

    /// Nothing answers here, so this shows only that a link holding a
    /// requirement still connects and sends without trapping, not that the
    /// requirement is enforced. That the requirement is set on the real
    /// connection on each side, and holds a mismatched peer off, is the
    /// maintainer's hand check (ADR-0003, #77); which requirement is set is
    /// tested through `WatchdogPeerCheck.admit`.
    @Test("a link with a code-signing requirement still connects and sends, and an unanswered heartbeat drops it")
    func linkWithRequirementSends() async throws {
        let check = WatchdogPeerCheck(
            own: .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.app"),
            peer: .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.watchdog"))
        let link = WatchdogLink(
            machServiceName: "dev.who-needs-sleep.tests.nobody-\(UUID().uuidString)", peerCheck: check)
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
