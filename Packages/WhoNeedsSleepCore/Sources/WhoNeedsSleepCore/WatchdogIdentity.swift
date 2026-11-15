/// What macOS pins a registered watchdog to. With a Team ID it pins the team
/// and signing identifier, which survive a rebuild. Without one it pins the
/// code hash (cdhash), which every ad-hoc rebuild changes, and launchd then
/// refuses to start the rebuilt watchdog.
public enum WatchdogIdentity: Sendable, Equatable, Codable {
    case team(id: String, signingIdentifier: String)
    /// The code hash, as hex.
    case cdhash(String)
}
