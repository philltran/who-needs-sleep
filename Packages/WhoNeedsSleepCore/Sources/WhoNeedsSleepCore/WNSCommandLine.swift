import Foundation

/// What a `wns` run printed and exits with.
public struct WNSOutcome: Sendable, Equatable {
    public var exitCode: Int32
    /// For stdout.
    public var output: String
    /// For stderr.
    public var errors: String

    public init(exitCode: Int32, output: String = "", errors: String = "") {
        self.exitCode = exitCode
        self.output = output
        self.errors = errors
    }
}

/// The `wns` command line: parses the arguments, asks the app, and says what
/// to print. The executable only prints the outcome and exits with it.
///
/// Exits 0 when the command did what it asked, 1 when it didn't (including
/// when the app isn't running) and 2 for a usage error.
public enum WNSCommandLine {
    public static let usage = """
        usage: wns status [--json]
               wns arm [--for <duration>]
               wns disarm
               wns log [--json]

          status    Whether closing the lid sleeps the Mac, and why. --json prints
                    every field for scripts and agents, null where unknown.
          arm       Start a manual override: until you turn it off, or for
                    --for, in hours and minutes such as 2h, 90m or 1h30m, at
                    most 24h. Exits 1 if the Mac isn't armed afterwards; the
                    override then stays set and arms when the reason clears.
          disarm    Disarm now, whatever the reason, and end any manual
                    override, as the menu's Disarm does. Exits 1 if the
                    lid-sleep flag couldn't be cleared, or can't be
                    confirmed cleared yet.
          log       The last 50 lid-closed sessions, newest first, as the
                    History window shows them. --json prints every field,
                    null where unknown. Exits 1 if the session log can't be
                    read.

        Exits 1 when who-needs-sleep isn't running or the command didn't take
        effect, and 2 for a usage error.

        """

    private enum Command {
        case help
        case status(json: Bool)
        case arm(seconds: TimeInterval?)
        case disarm
        case log(json: Bool)
    }

    private struct UsageError: Error {
        var message: String
        /// A missing or malformed duration needs no usage text after it.
        var showsUsage = true
    }

    /// `arguments` excludes the program name.
    public static func run(_ arguments: [String], endpoint: any CLIEndpoint) -> WNSOutcome {
        let command: Command
        do {
            command = try parse(arguments)
        } catch {
            return WNSOutcome(exitCode: 2, errors: "wns: \(error.message)\n" + (error.showsUsage ? usage : ""))
        }
        let request: CLIRequest
        switch command {
        case .help: return WNSOutcome(exitCode: 0, output: usage)
        case .status: request = .status
        case .arm(let seconds): request = .arm(seconds: seconds)
        case .disarm: request = .disarm
        case .log: request = .log
        }

        let response: CLIResponse
        do {
            response = try endpoint.send(request)
        } catch {
            switch error {
            case .notRunning(let path):
                return failure(
                    "who-needs-sleep isn't running (nothing is listening at \(path)); open the app and try again")
            case .noAnswer: return failure("who-needs-sleep didn't answer in time")
            case .brokenAnswer: return failure(brokenAnswer)
            }
        }

        if case .log(let json) = command {
            switch response {
            case .log(let history):
                return WNSOutcome(exitCode: 0, output: json ? Self.json(history) : history.humanReadable)
            case .refused(let message):
                return failure("can't show the history: \(message)")
            case .status:
                return failure(brokenAnswer)
            }
        }
        let status: AppStatus
        switch response {
        case .status(let answer): status = answer
        case .refused(let message): return failure("who-needs-sleep refused: \(message)")
        case .log: return failure(brokenAnswer)
        }

        let warnings = status.warnings.map { "wns: warning: \($0)\n" }.joined()
        switch command {
        case .help:
            return WNSOutcome(exitCode: 0, output: usage)
        case .status(json: false):
            return WNSOutcome(exitCode: 0, output: status.humanReadable)
        case .status(json: true):
            return WNSOutcome(exitCode: 0, output: json(status))
        case .arm:
            guard status.armed else {
                // The app keeps the override and arms once the reason clears.
                let message =
                    status.override == nil
                    ? "not armed: \(status.reason)"
                    : "not armed yet: \(status.reason); the override stays set and arms when that clears"
                return failure(message, warnings: warnings)
            }
            var output = "Armed: \(status.reason).\n"
            if status.agent != nil, let override = status.override {
                output += "Then: \(ArmingReason.manualOverride(until: override.until)).\n"
            }
            return WNSOutcome(exitCode: 0, output: output, errors: warnings)
        case .disarm:
            guard !status.armed else { return failure("still armed: \(status.reason)", warnings: warnings) }
            switch status.flagProblem {
            case nil:
                break
            case .starting:
                return failure("can't confirm the lid-sleep flag is cleared yet: still starting up", warnings: warnings)
            case .unconfirmable:
                return failure("can't confirm the lid-sleep flag is cleared: \(status.reason)", warnings: warnings)
            case .retrying:
                return failure("couldn't clear the lid-sleep flag; retrying", warnings: warnings)
            }
            return WNSOutcome(exitCode: 0, output: "Disarmed: \(status.reason).\n", errors: warnings)
        case .log:
            // Answered above, before the status is needed.
            return failure(brokenAnswer)
        }
    }

    private static let brokenAnswer = "who-needs-sleep's answer couldn't be read"

    private static func json(_ value: some Encodable) -> String {
        let data = (try? JSONEncoder.cli(pretty: true).encode(value)) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private static func failure(_ message: String, warnings: String = "") -> WNSOutcome {
        WNSOutcome(exitCode: 1, errors: "wns: \(message)\n" + warnings)
    }

    private static func parse(_ arguments: [String]) throws(UsageError) -> Command {
        guard let name = arguments.first else { throw UsageError(message: "missing command") }
        var options = arguments.dropFirst()
        let command: Command
        switch name {
        case "help", "--help", "-h":
            command = .help
        case "status":
            let json = options.first == "--json"
            if json { options = options.dropFirst() }
            command = .status(json: json)
        case "arm":
            command = .arm(seconds: try armDuration(&options))
        case "disarm":
            command = .disarm
        case "log":
            let json = options.first == "--json"
            if json { options = options.dropFirst() }
            command = .log(json: json)
        default:
            throw UsageError(message: "unknown command \"\(name)\"")
        }
        if let extra = options.first { throw UsageError(message: "unexpected argument \"\(extra)\"") }
        return command
    }

    /// Takes `--for <duration>` or `--for=<duration>` off the front of
    /// `options`, if it's there.
    private static func armDuration(_ options: inout ArraySlice<String>) throws(UsageError) -> TimeInterval? {
        let text: String
        switch options.first {
        case "--for":
            guard options.count >= 2 else {
                throw UsageError(message: "--for needs a duration, such as 2h", showsUsage: false)
            }
            text = options.dropFirst().first!
            options = options.dropFirst(2)
        case let option? where option.hasPrefix("--for="):
            text = String(option.dropFirst("--for=".count))
            options = options.dropFirst()
        default:
            return nil
        }
        do {
            return try ArmDuration.parse(text)
        } catch {
            throw UsageError(message: error.description, showsUsage: false)
        }
    }
}
