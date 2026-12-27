import Foundation

/// The app's own folder in Application Support. The journals, the logs and the `wns`
/// socket all live here, so the CLI and the app agree on where to look.
enum AppSupport {
    /// `~/Library/Application Support/who-needs-sleep/`.
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("who-needs-sleep", isDirectory: true)
    }
}
