# M0 proof-spike runbook (tests 1–9)

The hard gate before anything else is built (spec #1, "M0 proof spike tests"). Run every test on **both** Macs: the M1 Max on macOS 15 and the M4 Max on macOS 26. Tests 8–9 (hotspot and switch-back) are the network tests. Test 10, the end-to-end walk, needs the real app and is covered by the dogfooding issue.

**If test 1 fails on either Mac, stop and revisit [ADR-0001](../adr/0001-lid-sleep-via-unprivileged-clamshell-flag.md).**

## Tools

- **`wns-spike`:** throwaway CLI in `Packages/WhoNeedsSleepCore` (`Sources/wns-spike`). It sets the kernel lid-sleep flag through `IOPMrootDomain`'s `kPMSetClamshellSleepState` selector and reads back `AppleClamshellCausesSleep`. No root, sudo or `pmset disablesleep`.
  - `status`: read-only. Prints armed, disarmed or can't confirm.
  - `arm [--for <duration>] [--poll <seconds>] [--reapply]`: sets the flag, holds a `PreventUserIdleSystemSleep` keep-awake request and reads the observed state every `--poll` seconds (default 1, so a clear inside a 2 s window is caught). Every change is logged with a timestamp, and the state is also logged every 10 s. It disarms on Ctrl-C, Ctrl-\, SIGTERM, SIGHUP or when `--for` ends (at most 7 days).
    - **`--reapply-on-power`:** re-arms on every power-source change and again 0.5, 1, 2 and 5 s later, without waiting for the observed state, which can lag the flag. It logs each re-apply and what the registry reads. If `arm` refuses with `arm not confirmed` from a fresh `Yes`, sleep and wake the Mac once first.
    - **`--reapply-on-wake`:** the same re-arm sequence after the Mac wakes, including a dark wake. A poll arriving more than 1 s late counts as a wake.
    - **`--prevent-system-sleep`:** also holds a `PreventSystemSleep` request while armed. macOS honours it only on AC.
    - **Observe-only (default):** if macOS clears the flag, it logs `observed: disarmed …, flag cleared while armed` and **keeps running**. That is deliberate: it gathers data for tests 2–3 about which transitions clear the flag. It is not the product's fail-closed behaviour, which disarms and warns.
    - **`--reapply`:** when it sees the flag cleared, it re-arms and reads it back, logging `re-applied:`. If the read-back isn't armed, it disarms and exits 1 (fail closed).
  - `disarm`: clears the flag.
  - `arm --dry-run`: the same lifecycle against an in-memory guard. The kernel flag is untouched, but the `PreventUserIdleSystemSleep` request is real. Sending it SIGUSR1 clears the in-memory flag; SIGUSR2 also makes re-arming fail.
  - **Network commands (tests 8–9).** These use the same CoreWLAN, Keychain and HTTPS adapters the real hotspot failover will use. The configured hotspot is named with `--ssid` on each command.
    - `hotspot-password --ssid <name> [--delete]`: stores the hotspot's password in the app's own keychain item (login keychain, service `who-needs-sleep.hotspot`, account = the network name). It reads the password without echo, or one line from stdin when stdin isn't a terminal. `--delete` removes it.
    - `hotspot-scan --ssid <name>`: one scan filtered to that name. It prints `visible:` with RSSI, noise and channel for each access point, or `not visible:`, plus how long the scan took. Exits 1 if not visible.
    - `hotspot-join --ssid <name>`: reads the stored password, scans, then joins the strongest sighting. It prints `joined … in N s` only if the Mac then reads as on that network. Otherwise it exits 1 with one of: `no password stored for …`, `not visible: …` (the scan didn't find it), `join failed after N s: …` (macOS refused the join), or `join reported success, but the Mac reads as on …` (the read-back didn't match).
    - `disassociate [--watch <duration>]`: leaves the current network, then logs every network macOS moves to, with the seconds since leaving, for `--watch` (default 30s, at most 1h). The summary says which network macOS joined first and when, or that it rejoined the one it left. If it never sees the Mac off the network it exits 1 with `no departure observed`: macOS either never left or rejoined within one 0.5 s poll. `--dry-run` stays on the network and only watches; a drop and rejoin of the same network is reported as `dropped and rejoined the same network`.
    - `probe [--url <https-url>] [--timeout <seconds>]`: one uncached HTTPS GET (default `https://www.apple.com/library/test/success.html`, 5 s). Reachable means a 2xx within the timeout, and exits 1 otherwise. TLS must validate, so a captive portal reads as unreachable.
    - `hotspot-scan`, `hotspot-join` and `disassociate` ask for Location permission the first time they run, because macOS hides network names without it. They exit 1 if it's refused or not answered within 60 s. `probe` and `hotspot-password` never ask.
- **`scripts/make-spike-app.sh`:** builds the package and wraps `wns-spike` in a minimal ad-hoc-signed bundle, `Packages/WhoNeedsSleepCore/.build/WNSSpike.app`, with a Location usage string. A bare command-line binary can't be given Location permission, so **run every network command from the bundle**. This is throwaway spike tooling only: the real app is bundled and signed by its Xcode project (ADR-0004).
- **`scripts/awake-logger.sh [log-file]`:** appends `epoch time lid= power= battery=` every 10 s (default `~/wns-awake.log`). A sleeping Mac writes nothing, so gaps show sleep. It holds no keep-awake request. `scripts/awake-logger.sh --gaps [log-file]` lists gaps longer than 30 s.

## Safety

- A crash or `kill -9` of `wns-spike arm` **leaves the flag set** (that's the point of test 5). Afterwards run `wns-spike disarm`, or reboot.
- Bound every armed run with `--for` so a forgotten run ends itself.
- Don't leave an armed Mac in a closed bag. Nothing in the spike watches battery or temperature.
- End every session with `wns-spike status` reading `disarmed`.
- The network commands change Wi‑Fi but never the lid flag. `hotspot-join` and `disassociate` drop the current connection, so don't run them while a remote session or an agent depends on it.

## Setup (each Mac)

```sh
cd Packages/WhoNeedsSleepCore
swift build
alias wns-spike="$PWD/.build/debug/wns-spike"
wns-spike status                          # expect: disarmed
wns-spike arm --dry-run --for 5s          # lifecycle check; kernel flag untouched
```

Record for each Mac: model, macOS version (`sw_vers`), and whether the account is an admin or a standard user. The spec lists standard-user behaviour as an unverified inference. If a standard account is available, repeat test 1 under it.

For tests 8–9, also build the spike bundle and point a second alias at it:

```sh
../../scripts/make-spike-app.sh
alias wns-spike-app="$PWD/.build/WNSSpike.app/Contents/MacOS/wns-spike"
wns-spike-app probe                       # expect: reachable
```

Leave the logger running in its own Terminal window for tests 1–7:

```sh
scripts/awake-logger.sh ~/wns-awake-<mac>-<test>.log
```

## Tests

### 1. Arm on battery, lid closed 10 min

1. Unplug AC and disconnect any external display.
2. `wns-spike arm --for 15m`
3. Wait for `armed:`, then close the lid for 10 minutes.
4. Open the lid. Stop the logger.

**Pass:** `--gaps` reports no gaps, the log shows `lid=closed power=battery` lines throughout, and `wns-spike` logged `observed: armed` every 10 s.
**Fail:** stop and revisit ADR-0001.

### 2. Plug and unplug AC while lid-closed and armed

Run it twice: observe-only first, then with `--reapply`.

**2a. Observe-only**

1. On battery, `wns-spike arm --for 15m`, then close the lid.
2. After 2 min, plug in AC. After 2 more min, unplug. Wait 2 min, then open the lid.

Record any `flag cleared while armed` lines and when they appear relative to each plug and unplug. They show which power transitions clear the flag and so set the re-apply event list.

**2b. With re-apply**

1. Repeat 2a with `wns-spike arm --reapply --for 15m`.

**Pass:** no gaps in either run, or no gaps in 2b with each clear followed by a `re-applied:` line. If `wns-spike` exits with `re-apply not confirmed`, the Mac sleeps (fail closed); record it as a fail.

### 3. Docked lid-open, unplug, close the lid within 2 s

Run it twice: observe-only first, then with `--reapply`. The default 1 s poll catches a clear inside the 2 s window.

**3a. Observe-only**

1. Lid open, on AC with an external display. `wns-spike arm --for 15m`.
2. Unplug both power and the display, then close the lid within 2 s. Wait 2 min, then open it.

Record whether `flag cleared while armed` appeared after the unplug, and its timestamp relative to the unplug.

**3b. With re-apply**

1. Repeat 3a with `wns-spike arm --reapply --for 15m`.

**Pass:** no gaps in either run, or no gaps in 3b with the clear followed by `re-applied:` within a second or two. A gap in 3b means re-apply is too slow for this case, so record it.

### 4. Docked lid-closed, unplug (informational)

1. Lid open, on AC with an external display. `wns-spike arm --for 15m`.
2. Close the lid onto the external display (desk mode) and wait 1 min.
3. Unplug power and the display. Wait 2 min.

**Expected:** the Mac sleeps (gap in the log). powerd clears the bit and the kernel re-checks the lid in the same call. This is the known limitation in ADR-0001. Record what actually happens.

### 5. Reboot clears the flag

> **Sanctioned exception.** This test deliberately leaves the flag set across a simulated crash and a reboot. That breaks the project rule that the flag is never left set, and is allowed only here, run by hand by the maintainer, never by an agent or a test. Keep the lid open throughout.

1. Lid open. `wns-spike arm` (no `--for`).
2. From another Terminal, `kill -9 <pid>` to simulate a crash. `wns-spike status` should still read `armed`, which confirms the flag outlives the process.
3. Reboot without disarming. Log in, then run `wns-spike status`.

**Pass:** `disarmed` after the reboot.
**Cleanup:** if it still reads `armed` after the reboot, run `wns-spike disarm` at once, confirm `status` reads `disarmed`, and record test 5 as a fail.

### 6. Display off on lid close, without root; panel dark; macOS locks

1. Check that System Settings > Lock Screen requires a password immediately after the display turns off.
2. On battery, `wns-spike arm --for 15m`, then close the lid for 2 min.
3. Note whether the built-in panel goes dark on its own. If it doesn't, work down the spec's fallback chain by hand, one per run, stopping at the first that darkens the panel without root:
   1. `pmset displaysleepnow` as the normal user, just before closing. It changes no settings. Note whether it needs root.
   2. An IOKit display-idle request: setting `IORequestIdle` to true on the `IODisplayWrangler` service (check it exists with `ioreg -c IODisplayWrangler`). There's no command for this, so use a few-line throwaway Swift script, and note whether it needs root. The spike doesn't build this.
   3. Brightness 0: turn the built-in display's brightness all the way down with the brightness keys, then close the lid. This stands in for the app setting brightness to 0.
4. Open the lid.

**Pass:** the panel is dark while closed (`pmset -g log | grep -i display` shows it turning off, for options 1 and 2), and opening the lid shows the lock screen. Record which option darkened the panel and whether it needed root. For option 3, also note whether macOS still locks, since the display never turns off.

### 7. Agent keep-awake requests

`wns-spike` isn't needed for this one.

1. Start a Claude Code task that runs for several minutes. While it's busy, run `pmset -g assertions` and record the keep-awake requests and their owning processes (expect a `caffeinate` child holding `PreventUserIdleSystemSleep`).
2. Let it finish and sit idle at the prompt. Re-run `pmset -g assertions` and record how long until its request is released.
3. Repeat both steps for Codex CLI and record what it holds, busy and idle.

**Pass:** Claude Code's request is released when idle. For Codex, the result is information for AgentDetector, so there's no pass or fail.

### Network setup (once per Mac, before tests 8–9)

1. Build the bundle and set the `wns-spike-app` alias (see Setup). Everything below runs from the bundle, never the bare `wns-spike`.
2. Store the hotspot password from the bundle, so the bundle owns the keychain item and reads it without a prompt:

   ```sh
   wns-spike-app hotspot-password --ssid "<hotspot name>"
   ```

3. Grant Location: run `wns-spike-app hotspot-scan --ssid "<hotspot name>"` with the hotspot on, and allow the prompt. If no prompt appears and it exits after 60 s with `no answer`, launch it once through Launch Services instead, then retry from Terminal:

   ```sh
   open -W --stdout "$(tty)" --stderr "$(tty)" .build/WNSSpike.app --args hotspot-scan --ssid "<hotspot name>"
   ```

   Check that WNSSpike is listed and on in System Settings > Privacy & Security > Location Services.

Rebuilding the bundle changes its ad-hoc signature. macOS may then ask for Location again, and show a one-time keychain prompt the first time `hotspot-join` reads the password; choose Always Allow. Record whether either happens.

### 8. Hotspot found and joined with the iPhone locked in a pocket

1. On the iPhone, turn on Personal Hotspot and note whether "Allow Others to Join" (or "Maximize Compatibility") is on. Lock it and put it in a pocket, at least 1 minute before step 2.
2. On the Mac, stay on known Wi‑Fi. `wns-spike-app hotspot-scan --ssid "<hotspot name>"`. Repeat up to 5 times, 10 s apart, until it reports `visible:`, and record how many scans it took and the RSSI.
3. `wns-spike-app hotspot-join --ssid "<hotspot name>"`. Record the result and the join time.
4. `wns-spike-app probe`. Record whether it's reachable.
5. If the scan never sees it, unlock the phone and open the Personal Hotspot screen, then repeat steps 2–4. Record which condition was needed.

**Pass:** found and joined with the phone locked, then `probe` reads reachable. Record any condition it needed (for example, the Personal Hotspot screen open, or "Allow Others to Join" on).

### 9. Switch-back to a known network

Both parts need a known network in range while the Mac is on the hotspot.

**9a. Does macOS switch back by itself?**

1. Join the hotspot (`wns-spike-app hotspot-join --ssid "<hotspot name>"`) within range of a known network.
2. `wns-spike-app disassociate --dry-run --watch 10m`. This stays on the hotspot and logs any network change.

Record whether macOS moved to the known network on its own, and after how long.

**9b. Does disassociating trigger auto-join of the known network?**

1. On the hotspot, near a known network: `wns-spike-app disassociate`.
2. Read the summary: `macOS joined <known network> after N s` (the hoped-for result), `macOS rejoined the network it left, <hotspot>` (it re-picked the hotspot), or `no network joined within 30 s after leaving …`. `no departure observed` (exit 1) is inconclusive, so rerun it.
3. `wns-spike-app probe`. Record whether the new network is reachable.
4. Run it 3 times and record each result.
5. If it re-picks the hotspot, turn off Auto-Join for the hotspot (System Settings > Wi‑Fi > the hotspot's Details > Auto-Join), rejoin it with `hotspot-join`, and repeat steps 1–4. ADR-0006 names this as the fallback, so record whether it fixes it and update the ADR.

**Pass (9b):** macOS joins the known network within about 15 s, and `probe` reads reachable. After about 15 s with no internet on a non-hotspot network, the app rejoins the hotspot itself (ADR-0006), so a slower auto-join would be undone. If macOS doesn't join the known network, ADR-0006 needs revisiting, and the result goes into the ADR.

## Cleanup

```sh
wns-spike status    # must read: disarmed
```

If it reads `armed` with no external display, run `wns-spike disarm`.

After tests 8–9, delete the hotspot password and, if you like, the bundle:

```sh
wns-spike-app hotspot-password --ssid "<hotspot name>" --delete
rm -rf .build/WNSSpike.app
```

Remove WNSSpike from Location Services in System Settings if you won't rerun the tests.

## Results

Record results for tests 1–7 in issue #3. Record results for tests 8–9 in `docs/research/proof-spike.md`, as issue #5 asks.

| Test | M1 Max · macOS 15 | M4 Max · macOS 26 | Notes |
|---|---|---|---|
| 1. Battery, lid closed 10 min | | | |
| 1b. As a standard user (optional) | | | |
| 2a. AC plug/unplug while closed, observe-only | | | |
| 2b. AC plug/unplug while closed, `--reapply` | | | |
| 3a. Docked lid-open, unplug, close ≤ 2 s, observe-only | | | |
| 3b. Docked lid-open, unplug, close ≤ 2 s, `--reapply` | | | |
| 4. Docked lid-closed, unplug (info) | | | |
| 5. Reboot clears the flag | | | |
| 6. Display off, dark panel, locks | | | |
| 7. Agent keep-awake requests | | | |
| 8. Hotspot found and joined, iPhone locked in a pocket | | | |
| 9a. On the hotspot, macOS switches back by itself | | | |
| 9b. Disassociate: known network auto-joined, not the hotspot | | | |
| 9b. With hotspot Auto-Join off (only if 9b re-picked the hotspot) | | | |
