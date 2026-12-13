import Foundation
import Security
import Testing
import WhoNeedsSleepCore

/// How each end of the heartbeat checks the other, chosen from the two code
/// signatures (#77). Pure: no connection is made and no signature is read.
@Suite("Watchdog peer check")
struct WatchdogPeerCheckTests {
    @Test("both sides signed by the same team require the peer's identifier from that team")
    func sameTeam() throws {
        let check = WatchdogPeerCheck(
            own: .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.watchdog"),
            peer: .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.app"))

        #expect(
            check
                == .codeSignature(
                    team: "ABCDE12345",
                    requirement:
                        #"anchor apple generic and identifier "dev.who-needs-sleep.app" and certificate leaf[subject.OU] = "ABCDE12345""#
                ))
        guard case .codeSignature(_, let requirement) = check else { return }
        #expect(Self.compiles(requirement))
    }

    /// Pairs where no side has a Team ID to hold the other to, and nothing
    /// says the build should have one: the check stays as before #77. A Team
    /// ID with an unreadable peer stays here too (D77-1): a watchdog restarted
    /// while an update is half-copied mustn't refuse the app until the
    /// watchdog is turned on again.
    @Test(
        "with no Team ID to hold the peer to, no code signature is required",
        arguments: [
            (WatchdogIdentity.cdhash("aa"), WatchdogIdentity.cdhash("bb")),
            (.cdhash("aa"), nil),
            (nil, .cdhash("bb")),
            (nil, nil),
            (.team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.watchdog"), nil),
        ] as [(WatchdogIdentity?, WatchdogIdentity?)])
    func noTeamToHoldTo(own: WatchdogIdentity?, peer: WatchdogIdentity?) {
        #expect(WatchdogPeerCheck(own: own, peer: peer) == .adHoc)
    }

    /// Only bundle tampering or a broken build mixes them, since one build
    /// signs both with one identity. Fail closed (D77-1).
    @Test(
        "a Team ID facing an ad-hoc signature, or another team's, refuses the peer",
        arguments: [
            (
                WatchdogIdentity.team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.watchdog"),
                WatchdogIdentity.cdhash("bb")
            ),
            (.cdhash("aa"), .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.app")),
            (
                .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.watchdog"),
                .team(id: "ZYXWV98765", signingIdentifier: "dev.who-needs-sleep.app")
            ),
        ])
    func mixedSigning(own: WatchdogIdentity, peer: WatchdogIdentity) {
        #expect(WatchdogPeerCheck(own: own, peer: peer) == .refuse(.mixed(own: own, peer: peer)))
    }

    @Test("a mixed refusal names both identities")
    func mixedDescription() {
        let refusal = WatchdogPeerCheck.Refusal.mixed(
            own: .team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.watchdog"), peer: .cdhash("bb01"))

        #expect(
            refusal.description
                == "the signatures don't match: this side is team ABCDE12345 (dev.who-needs-sleep.watchdog), "
                + "the peer is ad hoc (code hash bb01)")
    }

    /// The peer's Team ID says this build should have one, so a side that
    /// can't read its own can't build the requirement: it talks to no one
    /// (fail closed).
    @Test("an unreadable own signature, with a peer that has a Team ID, refuses the peer")
    func unreadableOwnSignature() {
        let peer = WatchdogIdentity.team(id: "ABCDE12345", signingIdentifier: "dev.who-needs-sleep.app")

        let check = WatchdogPeerCheck(own: nil, peer: peer)

        #expect(check == .refuse(.ownUnreadable(peer: peer)))
        #expect(
            WatchdogPeerCheck.Refusal.ownUnreadable(peer: peer).description
                == "this side's own code signature can't be read, "
                + "and the peer is team ABCDE12345 (dev.who-needs-sleep.app)")
    }

    /// Bundle identifiers and Team IDs never hold these, so only a malformed
    /// signature does. Quoting can't carry them all (the requirement language
    /// has no escape for a backslash), and a quote could end the string and
    /// add a clause. Both sides share a Team ID, so the build should be
    /// checked, and can't be: fail closed.
    @Test(
        "a shared Team ID whose requirement can't be written safely refuses the peer",
        arguments: [
            ("ABCDE12345", #"dev.app" or identifier "x"#),
            ("ABCDE12345", #"dev\app"#),
            ("ABCDE12345", "dev app"),
            ("ABCDE12345", ""),
            (#"ABC" or anchor apple"#, "dev.who-needs-sleep.app"),
            ("", "dev.who-needs-sleep.app"),
        ])
    func unsafeToQuote(team: String, identifier: String) {
        let own = WatchdogIdentity.team(id: team, signingIdentifier: "dev.who-needs-sleep.watchdog")
        let peer = WatchdogIdentity.team(id: team, signingIdentifier: identifier)

        #expect(WatchdogPeerCheck(own: own, peer: peer) == .refuse(.unquotable(own: own, peer: peer)))
    }

    @Test("identifiers made of letters, digits, dots, hyphens and underscores are written as they are")
    func safeCharacters() throws {
        let check = WatchdogPeerCheck(
            own: .team(id: "A1B2C3D4E5", signingIdentifier: "w"),
            peer: .team(id: "A1B2C3D4E5", signingIdentifier: "Dev.who-needs_sleep.App9"))

        guard case .codeSignature(let team, let requirement) = check else {
            Issue.record("expected a code-signing requirement, got \(check)")
            return
        }
        #expect(team == "A1B2C3D4E5")
        #expect(requirement.contains(#"identifier "Dev.who-needs_sleep.App9""#))
        #expect(Self.compiles(requirement))
    }

    /// Whether the code-signing requirement language accepts the string, as
    /// `setCodeSigningRequirement` would. Read-only.
    static func compiles(_ requirement: String) -> Bool {
        var compiled: SecRequirement?
        return SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess
            && compiled != nil
    }
}
