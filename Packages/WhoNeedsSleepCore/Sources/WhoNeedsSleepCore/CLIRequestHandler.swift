import Foundation

/// The app as `wns` requests see it. The app model provides it with the
/// methods its menu calls, so `wns arm` and `wns disarm` take the menu's path
/// through `AgentArming` and share its precedence (ADR-0010), and `wns log`
/// reads the history the History window shows.
@MainActor
public protocol CLIApp: AnyObject {
    func status() -> AppStatus
    /// The session history, as the History window reads it.
    func history() throws(JournalError) -> SessionHistory
    /// The menu's "Keep Awake Manually", for `duration` or until the user
    /// turns it off when nil.
    func keepAwakeManually(for duration: TimeInterval?)
    /// The menu's "Disarm".
    func disarm()
}

/// What the app does for each `wns` request.
public enum CLIRequestHandler {
    @MainActor
    public static func respond(to request: CLIRequest, app: some CLIApp) -> CLIResponse {
        switch request {
        case .status:
            break
        case .arm(let seconds):
            // Checked again here, as anything running as the user can write
            // to the socket.
            if let seconds, !(seconds > 0 && seconds <= ArmDuration.longest) {
                return .refused("the override must be longer than 0m and at most 24h")
            }
            app.keepAwakeManually(for: seconds)
        case .disarm:
            app.disarm()
        case .log:
            do {
                return .log(try app.history())
            } catch {
                return .refused(SessionHistory.unreadable)
            }
        }
        return .status(app.status())
    }
}
