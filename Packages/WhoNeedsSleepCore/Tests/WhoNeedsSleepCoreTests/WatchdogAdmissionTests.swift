import Foundation
import Testing
import WhoNeedsSleepCore

/// What each end of the heartbeat does with a new connection, given its peer
/// check (#77): whether it uses the connection, and the code-signing
/// requirement it sets on it. Driven with a fake connection, never XPC.
@Suite("Watchdog admission")
struct WatchdogAdmissionTests {
    static let sameTeam = WatchdogPeerCheck(
        own: .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.watchdog"),
        peer: .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.app"))
    static let mixed = WatchdogPeerCheck(
        own: .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.watchdog"), peer: .cdhash("bb"))
    static let app = URL(filePath: "/Applications/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleep")
    static let other = URL(filePath: "/tmp/WhoNeedsSleep")

    @Test("a shared Team ID sets its requirement on the connection and uses it")
    func codeSignature() throws {
        let connection = RecordingConnection()
        guard case .codeSignature(_, let requirement) = Self.sameTeam else {
            Issue.record("expected a code-signing requirement, got \(Self.sameTeam)")
            return
        }

        #expect(Self.sameTeam.admit(connection))
        #expect(connection.requirements == [requirement])
    }

    @Test("an ad-hoc build uses the connection with no requirement")
    func adHoc() {
        let connection = RecordingConnection()

        #expect(WatchdogPeerCheck.adHoc.admit(connection))
        #expect(connection.requirements.isEmpty)
    }

    @Test("a refusal doesn't use the connection")
    func refuse() {
        let connection = RecordingConnection()

        #expect(!Self.mixed.admit(connection))
        #expect(connection.requirements.isEmpty)
    }

    @Test(
        "the watchdog accepts only the app's executable, and only when its peer check admits it",
        arguments: [
            (Self.app, Self.sameTeam, true),
            (Self.app, WatchdogPeerCheck.adHoc, true),
            (Self.app, Self.mixed, false),
            (Self.other, Self.sameTeam, false),
            (Self.other, .adHoc, false),
            (nil, .adHoc, false),
        ] as [(URL?, WatchdogPeerCheck, Bool)])
    func watchdogAccepts(executable: URL?, peerCheck: WatchdogPeerCheck, accepted: Bool) {
        let connection = RecordingConnection()

        let result = WatchdogRunner.accepts(
            connection, from: 42, executable: executable, appExecutable: Self.app, peerCheck: peerCheck)

        #expect(result == accepted)
        if case .codeSignature(_, let requirement) = peerCheck, accepted {
            #expect(connection.requirements == [requirement])
        } else {
            // Nothing is set on a connection that isn't used.
            #expect(connection.requirements.isEmpty)
        }
    }
}

final class RecordingConnection: PeerConnection {
    private(set) var requirements: [String] = []

    func setCodeSigningRequirement(_ requirement: String) {
        requirements.append(requirement)
    }
}
