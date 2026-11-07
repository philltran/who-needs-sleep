# M0 proof-spike runbook (tests 1–7)

The hard gate before anything else is built (spec #1, "M0 proof spike tests"). Run every test on **both** Macs: the M1 Max on macOS 15 and the M4 Max on macOS 26. Tests 8–10 (hotspot, switch-back, end-to-end walk) need the network-failover work and are not covered here.

**If test 1 fails on either Mac, stop and revisit [ADR-0001](../adr/0001-lid-sleep-via-unprivileged-clamshell-flag.md).**

## Tools

- **`wns-spike`:** throwaway CLI in `Packages/WhoNeedsSleepCore` (`Sources/wns-spike`). It sets the kernel lid-sleep flag through `IOPMrootDomain`'s `kPMSetClamshellSleepState` selector and reads back `AppleClamshellCausesSleep`. No root, sudo or `pmset disablesleep`.
  - `status`: read-only. Prints armed, disarmed or can't confirm.
  - `arm [--for <duration>] [--poll <seconds>] [--reapply]`: sets the flag, holds a `PreventUserIdleSystemSleep` keep-awake request and reads the observed state every `--poll` seconds (default 1, so a clear inside a 2 s window is caught). Every change is logged with a timestamp, and the state is also logged every 10 s. It disarms on Ctrl-C, Ctrl-\, SIGTERM, SIGHUP or when `--for` ends (at most 7 days).
    - **Observe-only (default):** if macOS clears the flag, it logs `observed: disarmed …, flag cleared while armed` and **keeps running**. That is deliberate: it gathers data for tests 2–3 about which transitions clear the flag. It is not the product's fail-closed behaviour, which disarms and warns.
    - **`--reapply`:** when it sees the flag cleared, it re-arms and reads it back, logging `re-applied:`. If the read-back isn't armed, it disarms and exits 1 (fail closed).
  - `disarm`: clears the flag.
  - `arm --dry-run`: the same lifecycle against an in-memory guard. The kernel flag is untouched, but the `PreventUserIdleSystemSleep` request is real. Sending it SIGUSR1 clears the in-memory flag; SIGUSR2 also makes re-arming fail.
- **`scripts/awake-logger.sh [log-file]`:** appends `epoch time lid= power= battery=` every 10 s (default `~/wns-awake.log`). A sleeping Mac writes nothing, so gaps show sleep. It holds no keep-awake request. `scripts/awake-logger.sh --gaps [log-file]` lists gaps longer than 30 s.

## Safety

- A crash or `kill -9` of `wns-spike arm` **leaves the flag set** (that's the point of test 5). Afterwards run `wns-spike disarm`, or reboot.
- Bound every armed run with `--for` so a forgotten run ends itself.
- Don't leave an armed Mac in a closed bag. Nothing in the spike watches battery or temperature.
- End every session with `wns-spike status` reading `disarmed`.

## Setup (each Mac)

```sh
cd Packages/WhoNeedsSleepCore
swift build
alias wns-spike="$PWD/.build/debug/wns-spike"
wns-spike status                          # expect: disarmed
wns-spike arm --dry-run --for 5s          # lifecycle check; kernel flag untouched
```

Record for each Mac: model, macOS version (`sw_vers`), and whether the account is an admin or a standard user. The spec lists standard-user behaviour as an unverified inference. If a standard account is available, repeat test 1 under it.

Leave the logger running in its own Terminal window for every test:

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

## Cleanup

```sh
wns-spike status    # must read: disarmed
```

If it reads `armed` with no external display, run `wns-spike disarm`.

## Results

Record results in issue #3.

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
