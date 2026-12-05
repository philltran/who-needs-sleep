import Darwin
import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// The one lid guard the app and the watchdog share: it opens a fresh
/// connection whenever the one it has can't confirm, so a lost connection
/// never blocks a clear for good. Fakes stand in for the connections; nothing
/// here touches the kernel flag.
@Suite("Reconnecting lid guard")
struct ReconnectingLidGuardTests {
    let calls = CallLog()

    @Test("a healthy connection is kept, not reopened")
    func healthyConnectionKept() throws {
        let opener = GuardOpener([FakeLidGuard(calls)])
        let lidGuard = ReconnectingLidGuard(open: opener.open)

        try lidGuard.arm()
        try lidGuard.disarm()

        #expect(calls.entries == ["arm", "disarm"])
        #expect(opener.opens == 1)
        #expect(lidGuard.health == .ok)
    }

    @Test("a connection that can't confirm is replaced by a fresh one before the next call")
    func lostConnectionReopensBeforeCall() throws {
        let old = CallLog(), fresh = CallLog()
        let dead = FakeLidGuard(old)
        let opener = GuardOpener([dead, FakeLidGuard(fresh)])
        let lidGuard = ReconnectingLidGuard(open: opener.open)
        dead.health = .cannotConfirm(.connectionLost)
        #expect(lidGuard.health == .cannotConfirm(.connectionLost))

        try lidGuard.disarm()

        #expect(old.entries == [])
        #expect(fresh.entries == ["disarm"])
        #expect(lidGuard.health == .ok)
    }

    @Test("a connection that can't be opened reports the loss, and every call fails without crashing")
    func openingFails() {
        let opener = GuardOpener([])
        let lidGuard = ReconnectingLidGuard(open: opener.open)

        #expect(lidGuard.health == .cannotConfirm(.connectionLost))
        #expect(throws: LidGuardError.reconnectFailed) { try lidGuard.arm() }
        #expect(throws: LidGuardError.reconnectFailed) { try lidGuard.disarm() }
        #expect(opener.opens == 3)
        #expect(lidGuard.health == .cannotConfirm(.connectionLost))
    }

    @Test("a call that loses the connection is retried at once on a fresh one", arguments: [true, false])
    func lostDuringCallRetriesOnFresh(arming: Bool) throws {
        let old = CallLog(), fresh = CallLog()
        let dying = FakeLidGuard(old)
        let opener = GuardOpener([dying, FakeLidGuard(fresh)])
        let lidGuard = ReconnectingLidGuard(open: opener.open)
        dying.dropsConnection = true

        if arming { try lidGuard.arm() } else { try lidGuard.disarm() }

        let call = arming ? "arm" : "disarm"
        #expect(old.entries == [call])
        #expect(fresh.entries == [call])
        #expect(opener.opens == 2)
        #expect(lidGuard.health == .ok)
    }

    @Test("a fresh connection that fails too reports the loss again, and the next call opens another")
    func freshConnectionFailsToo() throws {
        let first = FakeLidGuard(calls), second = FakeLidGuard(calls), third = CallLog()
        let opener = GuardOpener([first, second, FakeLidGuard(third)])
        let lidGuard = ReconnectingLidGuard(open: opener.open)
        first.dropsConnection = true
        second.dropsConnection = true

        #expect(throws: LidGuardError.reconnectFailed) { try lidGuard.disarm() }
        #expect(calls.entries == ["disarm", "disarm"])
        #expect(lidGuard.health == .cannotConfirm(.connectionLost))

        try lidGuard.disarm()
        #expect(third.entries == ["disarm"])
        #expect(lidGuard.health == .ok)
    }

    @Test("a lost connection that can't be reopened is still tried, and fails as a failed reconnect")
    func reopenFailsKeepsOldConnection() {
        let dying = FakeLidGuard(calls)
        let opener = GuardOpener([dying])
        let lidGuard = ReconnectingLidGuard(open: opener.open)
        dying.dropsConnection = true

        #expect(throws: LidGuardError.reconnectFailed) { try lidGuard.disarm() }
        #expect(throws: LidGuardError.reconnectFailed) { try lidGuard.disarm() }
        #expect(calls.entries == ["disarm", "disarm"])
        #expect(opener.opens == 3)
        #expect(lidGuard.health == .cannotConfirm(.connectionLost))
    }

    @Test("reconnecting on request opens only when there's no healthy connection")
    func reconnectIfNeeded() {
        let opener = GuardOpener([nil, FakeLidGuard(calls), FakeLidGuard(calls)])
        let lidGuard = ReconnectingLidGuard(open: opener.open)
        #expect(lidGuard.health == .cannotConfirm(.connectionLost))

        lidGuard.reconnectIfNeeded()
        #expect(lidGuard.health == .ok)
        #expect(opener.opens == 2)

        lidGuard.reconnectIfNeeded()
        #expect(opener.opens == 2)
        #expect(calls.entries == [])
    }

    @Test("a call refused on a connection that's still fine fails as it is, without reopening")
    func refusalOnHealthyConnection() {
        let refusing = FakeLidGuard(calls)
        let opener = GuardOpener([refusing, FakeLidGuard(CallLog())])
        let lidGuard = ReconnectingLidGuard(open: opener.open)
        refusing.failsDisarm = true

        #expect(throws: LidGuardError.requestFailed(kernReturn: -1)) { try lidGuard.disarm() }
        #expect(calls.entries == ["disarm"])
        #expect(opener.opens == 1)
        #expect(lidGuard.health == .ok)
    }
}

/// Hands out `guards` in turn, then nil (opening failed), counting the opens.
/// The fake guard factory for the reconnecting guard.
final class GuardOpener: Sendable {
    private struct State {
        var guards: [FakeLidGuard?]
        var opens = 0
    }

    private let state: Mutex<State>

    init(_ guards: [FakeLidGuard?]) {
        state = Mutex(State(guards: guards))
    }

    var opens: Int { state.withLock { $0.opens } }

    func open() -> (any LidGuard)? {
        state.withLock { state in
            state.opens += 1
            return state.guards.isEmpty ? nil : state.guards.removeFirst()
        }
    }
}

/// Whether the guard has ever opened a connection, which holds the app's
/// heartbeat until it has (#70).
@Suite("Reconnecting lid guard: opened once")
struct ReconnectingLidGuardOpenedTests {
    let calls = CallLog()

    @Test("a guard whose opens all fail has never opened")
    func neverOpened() {
        let lidGuard = ReconnectingLidGuard(open: GuardOpener([]).open)
        lidGuard.reconnectIfNeeded()

        #expect(!lidGuard.hasOpened)
    }

    @Test("a guard that opens at once has opened")
    func openedAtOnce() {
        #expect(ReconnectingLidGuard(open: GuardOpener([FakeLidGuard(calls)]).open).hasOpened)
    }

    @Test("a later open counts, and a connection lost after it doesn't undo it")
    func openedLater() {
        let fresh = FakeLidGuard(calls)
        let lidGuard = ReconnectingLidGuard(open: GuardOpener([nil, fresh]).open)
        #expect(!lidGuard.hasOpened)

        lidGuard.reconnectIfNeeded()
        #expect(lidGuard.hasOpened)

        fresh.health = .cannotConfirm(.connectionLost)
        lidGuard.reconnectIfNeeded()
        #expect(lidGuard.health == .cannotConfirm(.connectionLost))
        #expect(lidGuard.hasOpened)
    }
}
