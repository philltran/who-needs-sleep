import Darwin
import Foundation
import WhoNeedsSleepCore

// Network probes for proof tests 8–9 (issue #4). The adapters they drive live
// in the core package behind protocols, so NetworkFailover can reuse them.
// Each command parses its options, builds the real adapters, and hands them to
// a function that sees only the protocols.

/// Builds the real Wi‑Fi adapter, or exits 1 if there's no usable interface.
private func openWiFi() -> any WiFiInterface {
    do {
        let wifi = try CoreWLANWiFi()
        guard wifi.isPoweredOn else {
            logError("Wi‑Fi is turned off")
            exit(1)
        }
        return wifi
    } catch {
        logError("no Wi‑Fi interface: \(error)")
        exit(1)
    }
}

/// Parses the only option the hotspot commands share, `--ssid <name>`, plus
/// any flags in `flags`. Returns the hotspot name and the flags that were set.
private func parseHotspotOptions(_ arguments: [String], flags: Set<String> = []) -> (ssid: String, flags: Set<String>) {
    var ssid: String?
    var set: Set<String> = []
    var remaining = arguments[...]
    while let option = remaining.popFirst() {
        switch option {
        case "--ssid":
            guard let name = remaining.popFirst(), !name.isEmpty else {
                usageError("--ssid needs the configured hotspot's network name")
            }
            ssid = name
        case _ where flags.contains(option):
            set.insert(option)
        default:
            usageError("unknown option \(option)")
        }
    }
    guard let ssid else { usageError("--ssid <name> is required") }
    return (ssid, set)
}

private func formatSeconds(_ duration: Duration) -> String {
    let (whole, attoseconds) = duration.components
    return String(format: "%.1f s", Double(whole) + Double(attoseconds) / 1e18)
}

private func describe(_ sighting: WiFiSighting) -> String {
    let channel = sighting.channel.map { ", channel \($0)" } ?? ""
    return "RSSI \(sighting.rssi) dBm, noise \(sighting.noise) dBm\(channel)"
}

private func describe(_ network: CurrentWiFiNetwork?) -> String {
    guard let network else { return "no Wi‑Fi network" }
    let name = network.ssid ?? "a network whose name macOS hides from this process"
    return "\(name) (RSSI \(network.rssi) dBm)"
}

/// Compares networks by name only, so signal changes don't count as a move.
private func isSameNetwork(_ a: CurrentWiFiNetwork?, _ b: CurrentWiFiNetwork?) -> Bool {
    (a == nil) == (b == nil) && a?.ssid == b?.ssid
}

/// Scans for the hotspot and returns its sightings, strongest first.
private func scan(_ wifi: any WiFiInterface, ssid: String) -> [WiFiSighting] {
    log("scanning for \(ssid)")
    let clock = ContinuousClock()
    let start = clock.now
    let sightings: [WiFiSighting]
    do {
        sightings = try wifi.scan(ssid: ssid)
    } catch {
        logError("scan failed: \(error)")
        exit(1)
    }
    let took = formatSeconds(clock.now - start)
    if sightings.isEmpty {
        log("not visible: \(ssid) (scan took \(took))")
    }
    for sighting in sightings {
        log("visible: \(ssid), \(describe(sighting)) (scan took \(took))")
    }
    return sightings
}

@MainActor
func hotspotScan(_ arguments: [String]) -> Never {
    let ssid = parseHotspotOptions(arguments).ssid
    requireLocationAuthorization()
    let sightings = scan(openWiFi(), ssid: ssid)
    exit(sightings.isEmpty ? 1 : 0)
}

@MainActor
func hotspotJoin(_ arguments: [String]) -> Never {
    let ssid = parseHotspotOptions(arguments).ssid
    join(ssid: ssid, passwords: HotspotPasswordStore(), openWiFi: openWiFi)
}

@MainActor
private func join(ssid: String, passwords: any HotspotPasswordStoring, openWiFi: () -> any WiFiInterface) -> Never {
    // Read the password first, so a missing one fails before any scan.
    let password: String
    do {
        password = try passwords.password(ssid: ssid)
    } catch .notFound {
        logError("no password stored for \(ssid). Run `wns-spike hotspot-password --ssid \(ssid)` first.")
        exit(1)
    } catch {
        logError("couldn't read the hotspot password from the keychain: \(error)")
        exit(1)
    }
    requireLocationAuthorization()
    let wifi = openWiFi()
    guard let strongest = scan(wifi, ssid: ssid).first else { exit(1) }

    log("joining \(ssid)")
    let clock = ContinuousClock()
    let start = clock.now
    do {
        try wifi.join(strongest, password: password)
    } catch {
        log("join failed after \(formatSeconds(clock.now - start)): \(error)")
        exit(1)
    }
    let current = wifi.currentNetwork()
    guard current?.ssid == ssid else {
        log("join reported success, but the Mac reads as on \(describe(current))")
        exit(1)
    }
    log("joined \(describe(current)) in \(formatSeconds(clock.now - start))")
    exit(0)
}

func hotspotPassword(_ arguments: [String]) -> Never {
    let (ssid, flags) = parseHotspotOptions(arguments, flags: ["--delete"])
    storePassword(ssid: ssid, delete: flags.contains("--delete"), passwords: HotspotPasswordStore())
}

private func storePassword(ssid: String, delete: Bool, passwords: any HotspotPasswordStoring) -> Never {
    if delete {
        do {
            try passwords.delete(ssid: ssid)
        } catch .notFound {
            log("no password stored for \(ssid)")
            exit(0)
        } catch {
            logError("couldn't delete the hotspot password: \(error)")
            exit(1)
        }
        log("deleted the password for \(ssid)")
        exit(0)
    }

    guard let password = readPassword(prompt: "Password for \(ssid): ") else {
        logError("no password read")
        exit(1)
    }
    // WPA2/WPA3 personal passphrases are 8 to 63 bytes.
    guard (8...63).contains(password.utf8.count) else {
        logError("a hotspot password is 8 to 63 bytes")
        exit(1)
    }
    do {
        try passwords.save(password, ssid: ssid)
    } catch {
        logError("couldn't store the hotspot password: \(error)")
        exit(1)
    }
    log("stored the password for \(ssid) in the login keychain (service \(HotspotPasswordStore.service))")
    exit(0)
}

/// Reads a password without echo from the terminal, or one line from stdin
/// when it isn't a terminal.
private func readPassword(prompt: String) -> String? {
    guard isatty(STDIN_FILENO) == 1 else {
        return readLine(strippingNewline: true).flatMap { $0.isEmpty ? nil : $0 }
    }
    var buffer = [CChar](repeating: 0, count: 128)
    defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else { return nil }
    let password = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    return password.isEmpty ? nil : password
}

@MainActor
func disassociate(_ arguments: [String]) -> Never {
    var watch: TimeInterval = 30
    var dryRun = false
    var remaining = arguments[...]
    while let option = remaining.popFirst() {
        switch option {
        case "--dry-run":
            dryRun = true
        case "--watch":
            guard let text = remaining.popFirst(), let value = parseDuration(text), value <= 3600 else {
                usageError("--watch needs a duration like 30s or 5m, at most 1h")
            }
            watch = value
        default:
            usageError("unknown option \(option)")
        }
    }

    requireLocationAuthorization()
    watchNetworks(wifi: openWiFi(), for: watch, leaving: !dryRun)
}

/// Optionally leaves the current network, then logs every network macOS moves
/// to for `watch` seconds and summarises the first one it joined.
private func watchNetworks(wifi: any WiFiInterface, for watch: TimeInterval, leaving: Bool) -> Never {
    let pollInterval: TimeInterval = 0.5
    let before = wifi.currentNetwork()
    log("on \(describe(before))")
    if leaving {
        guard before != nil else {
            logError("not on a Wi‑Fi network, so there's nothing to leave")
            exit(1)
        }
        wifi.disassociate()
        log("left \(describe(before)); watching what macOS joins for \(Int(watch)) s")
    } else {
        log("dry run: staying on this network; watching what macOS does for \(Int(watch)) s")
    }

    // Poll rather than subscribe: CoreWLAN events would need a delegate and
    // add nothing at this resolution.
    let clock = ContinuousClock()
    let start = clock.now
    let end = start + .seconds(watch)
    var last = before
    // The Mac has departed once it's seen off `before`: on no network, or
    // straight onto a different one. The first network seen after that is
    // the first join, which may be `before` again.
    var departed = false
    var firstJoin: (network: CurrentWiFiNetwork, at: Duration)?
    while clock.now < end {
        let current = wifi.currentNetwork()
        if !isSameNetwork(current, last) {
            let at = clock.now - start
            log("+\(formatSeconds(at)): \(describe(current))")
            if let current {
                if !isSameNetwork(current, before) { departed = true }
                if departed, firstJoin == nil { firstJoin = (current, at) }
            } else {
                departed = true
            }
            last = current
        }
        Thread.sleep(forTimeInterval: pollInterval)
    }

    let window = "\(Int(watch)) s"
    if let firstJoin {
        let at = formatSeconds(firstJoin.at)
        if isSameNetwork(firstJoin.network, before) {
            let what = leaving ? "rejoined the network it left," : "dropped and rejoined the same network,"
            log("macOS \(what) \(describe(firstJoin.network)), after \(at)")
        } else {
            log("macOS \(leaving ? "joined" : "moved to") \(describe(firstJoin.network)) after \(at)")
        }
    } else if departed {
        log("no network joined within \(window) after leaving \(describe(before))")
    } else if leaving {
        // Inconclusive, not a proven failure: a rejoin faster than one poll
        // never shows the Mac off the network.
        log(
            "no departure observed in \(window): macOS either never left \(describe(before)), "
                + "or rejoined it within one \(pollInterval) s poll")
        exit(1)
    } else {
        log("no change in \(window)")
    }
    exit(0)
}

func probe(_ arguments: [String]) -> Never {
    var url = HTTPSReachabilityProbe.defaultURL
    var timeout: TimeInterval = 5
    var remaining = arguments[...]
    while let option = remaining.popFirst() {
        switch option {
        case "--url":
            guard let text = remaining.popFirst(), let parsed = URL(string: text), parsed.scheme == "https",
                parsed.host() != nil
            else {
                usageError("--url needs an https:// URL")
            }
            url = parsed
        case "--timeout":
            guard let text = remaining.popFirst(), let seconds = TimeInterval(text), (0.5...60).contains(seconds)
            else {
                usageError("--timeout needs a number of seconds from 0.5 to 60")
            }
            timeout = seconds
        default:
            usageError("unknown option \(option)")
        }
    }

    log("probing \(url.absoluteString) (timeout \(timeout) s)")
    checkReachability(HTTPSReachabilityProbe(url: url), timeout: timeout)
}

private func checkReachability(_ prober: any ReachabilityProbing, timeout: TimeInterval) -> Never {
    Task {
        let result = await prober.check(timeout: timeout)
        let verdict = result.isReachable ? "reachable" : "unreachable"
        log("\(verdict) after \(formatSeconds(result.elapsed)): \(result.detail)")
        exit(result.isReachable ? 0 : 1)
    }
    dispatchMain()
}
