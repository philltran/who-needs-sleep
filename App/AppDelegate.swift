import AppKit

/// Starts the agent-armed loop at launch and disarms on every way out it can
/// catch: Quit, logout and the termination signals. A crash or SIGKILL can't be
/// caught; the next launch clears the flag (ADR-0007).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private let firstRun = FirstRunWindow()
    private var signalSources: [any DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        handleTerminationSignals()
        model.start()
        // After start, which ends a second copy before it shows anything.
        firstRun.showIfNeeded(model: model)
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }

    private func handleTerminationSignals() {
        for signalNumber in [SIGTERM, SIGINT, SIGHUP, SIGQUIT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [model] in
                MainActor.assumeIsolated { model.stop() }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }
}
