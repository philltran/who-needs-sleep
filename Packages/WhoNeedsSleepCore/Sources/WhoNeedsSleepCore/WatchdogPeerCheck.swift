import Foundation

/// How one end of the heartbeat checks the other, chosen from the two code
/// signatures (#77, ADR-0003). The watchdog's own pid and path check stays in
/// every case: a requirement built from a Team ID and signing identifier
/// can't tell two copies of the app apart, and the path check can.
public enum WatchdogPeerCheck: Sendable, Equatable {
    /// Both sides are signed by `team`: the peer must meet `requirement`,
    /// which XPC checks on every message.
    case codeSignature(team: String, requirement: String)
    /// Neither side has a Team ID to hold the other to, as in an ad-hoc
    /// build, or this side has one and can't read the peer's signature: no
    /// code signature is required. The watchdog's path check alone applies,
    /// as before #77.
    case adHoc
    /// The build should be checked and can't be: this side talks to no one
    /// (fail closed).
    case refuse(Refusal)

    /// Why a side refuses its peer.
    public enum Refusal: Sendable, Equatable, CustomStringConvertible {
        /// This side can't read its own signature, while the peer's has a
        /// Team ID.
        case ownUnreadable(peer: WatchdogIdentity)
        /// One side has a Team ID and the other is ad hoc, or they have
        /// different Team IDs. One build signs both with one identity, so
        /// only tampering or a broken build mixes them (D77-1).
        case mixed(own: WatchdogIdentity, peer: WatchdogIdentity)
        /// The shared Team ID or the peer's signing identifier can't be
        /// written into a requirement safely.
        case unquotable(own: WatchdogIdentity, peer: WatchdogIdentity)

        public var description: String {
            switch self {
            case .ownUnreadable(let peer):
                "this side's own code signature can't be read, and the peer is \(Self.describe(peer))"
            case .mixed(let own, let peer):
                "the signatures don't match: this side is \(Self.describe(own)), the peer is \(Self.describe(peer))"
            case .unquotable(let own, let peer):
                "the Team ID or signing identifier can't be written into a requirement safely: "
                    + "this side is \(Self.describe(own)), the peer is \(Self.describe(peer))"
            }
        }

        private static func describe(_ identity: WatchdogIdentity) -> String {
            switch identity {
            case .team(let id, let signingIdentifier): "team \(id) (\(signingIdentifier))"
            case .cdhash(let hash): "ad hoc (code hash \(hash))"
            }
        }
    }

    /// Chooses from this side's own signature and the peer executable's.
    public init(own: WatchdogIdentity?, peer: WatchdogIdentity?) {
        // An unreadable peer is held to nothing, even by a Team ID (D77-1).
        guard let peer else {
            self = .adHoc
            return
        }
        guard let own else {
            if case .team = peer {
                self = .refuse(.ownUnreadable(peer: peer))
            } else {
                self = .adHoc
            }
            return
        }
        switch (own, peer) {
        case (.cdhash, .cdhash):
            self = .adHoc
        case (.team(let team, _), .team(let peerTeam, let identifier)) where peerTeam == team:
            guard Self.isSafeToQuote(team), Self.isSafeToQuote(identifier) else {
                self = .refuse(.unquotable(own: own, peer: peer))
                return
            }
            self = .codeSignature(
                team: team,
                requirement: #"anchor apple generic and identifier "\#(identifier)" "#
                    + #"and certificate leaf[subject.OU] = "\#(team)""#)
        default:
            self = .refuse(.mixed(own: own, peer: peer))
        }
    }

    /// Letters, digits, dots, hyphens and underscores, as bundle identifiers
    /// and Team IDs are made of. Nothing else is let into the quotes: the
    /// requirement language can't escape a backslash, and a quote would end
    /// the string and could add a clause.
    private static func isSafeToQuote(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy(quotable.contains)
    }

    private static let quotable = Set(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-".unicodeScalars)
}

extension WatchdogPeerCheck {
    /// Applies the check to a new connection before it's resumed: sets the
    /// requirement, if there is one. False when the connection mustn't be
    /// used, and then nothing is set on it.
    package func admit(_ connection: some PeerConnection) -> Bool {
        switch self {
        case .codeSignature(_, let requirement):
            connection.setCodeSigningRequirement(requirement)
            return true
        case .adHoc:
            return true
        case .refuse:
            return false
        }
    }
}

/// What a peer check does to a connection: a seam over `NSXPCConnection`, so
/// tests can fake it.
package protocol PeerConnection: AnyObject {
    func setCodeSigningRequirement(_ requirement: String)
}

extension NSXPCConnection: PeerConnection {}
