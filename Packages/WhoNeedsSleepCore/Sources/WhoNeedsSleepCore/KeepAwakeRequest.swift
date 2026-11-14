/// The app's own keep-awake request. The lid-sleep flag only gates lid sleep,
/// so the app holds a `PreventUserIdleSystemSleep` request for exactly as long
/// as it is armed (ADR-0007).
public protocol KeepAwakeRequest: Sendable {
    /// Creates the request. False if macOS refused it.
    func acquire() -> Bool
    func release()
}
