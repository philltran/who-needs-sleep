import AppKit
import os
import WhoNeedsSleepCore

/// "Install Command-Line Tool…": links `~/.local/bin/wns` to the copy in
/// this bundle, without sudo, and says what happened and whether
/// `~/.local/bin` is on the user's PATH.
@MainActor
enum CommandLineToolInstall {
    private static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "wns")
    /// An install is running, so a second click does nothing.
    private static var installing = false

    static func run() async {
        guard !installing else { return }
        installing = true
        defer { installing = false }
        let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/wns").path
        let files = LocalFileSystem()
        let result: CLIInstallResult
        // What would fail anyway fails before the PATH read, which can take
        // seconds.
        if let failure = CLIInstaller.precheck(binary: binary, fileSystem: files) {
            result = CLIInstallResult(outcome: .failed(failure), link: "", onPath: nil)
        } else {
            let path = await LoginShellPath.read()
            if path == nil {
                logger.error("couldn't read the login shell's PATH")
            }
            result = CLIInstaller.install(binary: binary, home: NSHomeDirectory(), pathVariable: path, fileSystem: files)
        }
        logger.notice("install wns: \(String(describing: result.outcome), privacy: .public)")

        let alert = NSAlert()
        alert.messageText = result.title
        alert.informativeText = result.message
        if case .failed = result.outcome { alert.alertStyle = .warning }
        // A menu-bar app must come forward for its alert to be seen.
        NSApp.activate()
        alert.runModal()
    }
}
