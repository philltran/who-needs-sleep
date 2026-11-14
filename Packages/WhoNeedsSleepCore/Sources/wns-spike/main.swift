import Foundation
import IOKit.pwr_mgt
import WhoNeedsSleepCore

// Throwaway M0 proof-spike CLI (issues #2 and #4). It exists to prove the
// clamshell flag and the hotspot behaviour on real hardware
// (docs/spike/m0-proof-runbook.md) and is replaced by the real `wns` CLI
// later. No root, sudo or `pmset disablesleep` (ADR-0001).

let dryRunPowerNotifyName = "dev.who-needs-sleep.spike.power-change"

let usage = """
    usage: wns-spike status
           wns-spike arm [--for <duration>] [--poll <seconds>] [--reapply] [--reapply-on-power]
                         [--reapply-on-wake] [--prevent-system-sleep] [--dry-run]
           wns-spike disarm

      status    Read AppleClamshellCausesSleep. Read-only.
      arm       Set the lid-sleep flag, hold a PreventUserIdleSystemSleep
                keep-awake request, and watch the observed state: every change
                is logged, plus the state every 10 s.
                Disarms on Ctrl-C, Ctrl-\\, SIGTERM, SIGHUP or when --for ends.
                --for       e.g. 90s, 10m, 1h, at most 7 days (default: until stopped)
                --poll      seconds between reads, 0.1 to 60 (default: 1)
                --reapply   re-arm when the flag is observed cleared; disarm and
                            exit 1 if that can't be confirmed (default: only log)
                --reapply-on-power
                            re-arm on every power-source change and again over
                            the next 5 s, without waiting for the observed state
                --reapply-on-wake
                            the same re-arm after the Mac wakes, detected by a
                            late poll
                --prevent-system-sleep
                            also hold a PreventSystemSleep request, which macOS
                            honours only on AC
                --dry-run   use an in-memory guard; the kernel flag is untouched,
                            but the PreventUserIdleSystemSleep request is real.
                            SIGUSR1 clears the in-memory flag; SIGUSR2 also
                            makes re-arming fail. Posting the notification
                            \(dryRunPowerNotifyName) stands in for a power-source change.
      disarm    Clear the lid-sleep flag, e.g. after a crash or SIGKILL.

    network (proof tests 8–9):
      wns-spike hotspot-password --ssid <name> [--delete]
      wns-spike hotspot-scan --ssid <name>
      wns-spike hotspot-join --ssid <name>
      wns-spike disassociate [--watch <duration>] [--dry-run]
      wns-spike probe [--url <https-url>] [--timeout <seconds>]

      hotspot-password  Store the configured hotspot's password in the app's own
                        keychain item, read without echo (or one line from
                        stdin). --delete removes it.
      hotspot-scan      Scan for the configured hotspot; report whether it's
                        visible and its signal strength. Exit 1 if not visible.
      hotspot-join      Scan, then join the hotspot with the stored password;
                        report success or failure and how long it took.
      disassociate      Leave the current Wi‑Fi network, then log every network
                        macOS moves to, and when, for --watch (default 30s, at
                        most 1h). --dry-run stays on the network and only
                        watches.
      probe             One HTTPS GET; reachable on a 2xx within --timeout
                        (0.5 to 60, default 5). Exit 1 if unreachable.
                        Default URL: \(HTTPSReachabilityProbe.defaultURL.absoluteString)

      hotspot-scan, hotspot-join and disassociate ask for Location permission
      the first time, because macOS hides network names without it.
    """

let maxDuration: TimeInterval = 7 * 24 * 3600

// A write to a closed pipe or terminal must fail quietly, never kill the
// process before it disarms.
signal(SIGPIPE, SIG_IGN)

let timestampStyle = Date.ISO8601FormatStyle(
    dateSeparator: .dash, dateTimeSeparator: .standard, timeSeparator: .colon,
    timeZoneSeparator: .omitted, includingFractionalSeconds: false, timeZone: .current)

/// Writes a timestamped line. Output errors are ignored: they must never stop
/// a disarm.
func log(_ message: String) {
    try? FileHandle.standardOutput.write(contentsOf: Data("\(timestampStyle.format(Date())) \(message)\n".utf8))
}

func logError(_ message: String) {
    try? FileHandle.standardError.write(contentsOf: Data("wns-spike: \(message)\n".utf8))
}

func stateDescription(_ state: LidGuardState, readsRegistry: Bool = true) -> String {
    let (summary, registry) =
        switch state {
        case .armed: ("armed", "AppleClamshellCausesSleep = No")
        case .disarmed: ("disarmed", "AppleClamshellCausesSleep = Yes")
        case .cannotConfirm: ("can't confirm", "AppleClamshellCausesSleep missing or unreadable")
        }
    return readsRegistry ? "\(summary) (\(registry))" : "\(summary) (in-memory)"
}

func usageError(_ message: String) -> Never {
    logError(message)
    try? FileHandle.standardError.write(contentsOf: Data("\(usage)\n".utf8))
    exit(2)
}

/// Parses `90`, `90s`, `10m` or `1h` into seconds, up to `maxDuration`.
func parseDuration(_ text: String) -> TimeInterval? {
    let units: [Character: TimeInterval] = ["s": 1, "m": 60, "h": 3600]
    var digits = Substring(text)
    var multiplier: TimeInterval = 1
    if let last = text.last, let unit = units[last] {
        multiplier = unit
        digits = digits.dropLast()
    }
    guard let value = Int(digits), value > 0 else { return nil }
    let seconds = TimeInterval(value) * multiplier
    return seconds <= maxDuration ? seconds : nil
}

func status() -> Never {
    let state = ClamshellFlagLidGuard.readObservedState()
    print(stateDescription(state))
    exit(state == .cannotConfirm ? 1 : 0)
}

func disarm() -> Never {
    do {
        try ClamshellFlagLidGuard().disarm()
    } catch {
        logError("disarm failed: \(error)")
        exit(1)
    }
    let state = ClamshellFlagLidGuard.readObservedState()
    print(stateDescription(state))
    exit(state == .disarmed ? 0 : 1)
}

/// Dry-run test hooks: SIGUSR1 clears the in-memory flag as macOS might, and
/// SIGUSR2 also makes re-arming fail.
func installDryRunHooks(_ dryRunGuard: DryRunLidGuard) -> [any DispatchSourceSignal] {
    [(SIGUSR1, false), (SIGUSR2, true)].map { signalNumber, stuck in
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
        source.setEventHandler { dryRunGuard.simulateClear(stuck: stuck) }
        source.resume()
        return source
    }
}

@MainActor
func arm(_ arguments: [String]) -> Never {
    var options = ArmOptions()
    var dryRun = false
    var preventSystemSleep = false
    var remaining = arguments[...]
    while let option = remaining.popFirst() {
        switch option {
        case "--dry-run":
            dryRun = true
        case "--reapply":
            options.reapply = true
        case "--reapply-on-power":
            options.reapplyOnPower = true
        case "--reapply-on-wake":
            options.reapplyOnWake = true
        case "--prevent-system-sleep":
            preventSystemSleep = true
        case "--for":
            guard let text = remaining.popFirst(), let seconds = parseDuration(text) else {
                usageError("--for needs a duration like 90s, 10m or 1h, at most 7 days")
            }
            options.duration = seconds
        case "--poll":
            guard let text = remaining.popFirst(), let seconds = TimeInterval(text),
                (0.1...60).contains(seconds)
            else {
                usageError("--poll needs a number of seconds from 0.1 to 60")
            }
            options.poll = seconds
        default:
            usageError("unknown option \(option)")
        }
    }

    let lidGuard: any ObservableLidGuard
    var dryRunHooks: [any DispatchSourceSignal] = []
    if dryRun {
        log("dry run: the kernel flag is not touched")
        let dryRunGuard = DryRunLidGuard()
        dryRunHooks = installDryRunHooks(dryRunGuard)
        lidGuard = dryRunGuard
        options.readsRegistry = false
        options.powerNotifyName = dryRunPowerNotifyName
    } else {
        do {
            lidGuard = try ClamshellFlagLidGuard()
        } catch {
            logError("can't open IOPMrootDomain: \(error)")
            exit(1)
        }
    }

    // Fail closed: no keep-awake request, no arming.
    guard
        let assertion = SleepAssertion(
            type: kIOPMAssertPreventUserIdleSystemSleep as CFString, name: "who-needs-sleep spike: armed")
    else {
        logError("couldn't create the PreventUserIdleSystemSleep keep-awake request; not arming")
        exit(1)
    }
    var systemSleepAssertion: SleepAssertion?
    if preventSystemSleep {
        systemSleepAssertion = SleepAssertion(
            type: kIOPMAssertionTypePreventSystemSleep as CFString, name: "who-needs-sleep spike: armed")
        guard systemSleepAssertion != nil else {
            logError("couldn't create the PreventSystemSleep keep-awake request; not arming")
            exit(1)
        }
        log("holding a PreventSystemSleep request (honoured on AC only)")
    }
    withExtendedLifetime(dryRunHooks) {
        ArmSession(
            lidGuard: lidGuard, assertion: assertion, systemSleepAssertion: systemSleepAssertion, options: options
        ).run()
    }
}

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "status": status()
case "arm": arm(Array(arguments.dropFirst()))
case "disarm": disarm()
case "hotspot-password": hotspotPassword(Array(arguments.dropFirst()))
case "hotspot-scan": hotspotScan(Array(arguments.dropFirst()))
case "hotspot-join": hotspotJoin(Array(arguments.dropFirst()))
case "disassociate": disassociate(Array(arguments.dropFirst()))
case "probe": probe(Array(arguments.dropFirst()))
case "-h", "--help", "help": print(usage)
default: usageError(arguments.first.map { "unknown command \($0)" } ?? "missing command")
}
