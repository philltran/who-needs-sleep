import Darwin
import Foundation
import WhoNeedsSleepCore

// The `wns` command (#14), bundled at Contents/Helpers/wns and linked into
// ~/.local/bin from the app's menu. It talks to the running app over its
// socket; all of its logic lives in WhoNeedsSleepCore.

// A write to a closed pipe must fail quietly, not kill the process.
signal(SIGPIPE, SIG_IGN)

// WNS_SOCKET_PATH points wns at another socket, for testing only. The app
// always listens on the standard path.
let socketPath = ProcessInfo.processInfo.environment["WNS_SOCKET_PATH"] ?? CLISocket.standardPath()
let outcome = WNSCommandLine.run(
    Array(CommandLine.arguments.dropFirst()), endpoint: UnixSocketEndpoint(path: socketPath))
try? FileHandle.standardOutput.write(contentsOf: Data(outcome.output.utf8))
try? FileHandle.standardError.write(contentsOf: Data(outcome.errors.utf8))
exit(outcome.exitCode)
