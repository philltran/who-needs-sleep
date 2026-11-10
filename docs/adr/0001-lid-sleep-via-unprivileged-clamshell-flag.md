---
status: accepted
---

# Suppress lid-close sleep with the unprivileged clamshell flag, not root

We keep a closed Mac awake by setting the kernel's lid-sleep-disable flag through `IOPMrootDomain`'s `kPMSetClamshellSleepState` user-client call (the approach Clamshell and Amphetamine use), not via `pmset disablesleep` / `SleepDisabled` (Sleepless, Insomnia, LidRun and most 2025–26 tools). It needs no root, sudoers rule or privileged helper. Nothing persists across reboot. The kernel's own low-battery and thermal emergency sleep keep working, because the flag only gates the lid decision. `SleepDisabled` is checked before those emergency exceptions. Verified against xnu source for macOS 10.13 through 26 (`RootDomainUserClient.cpp`: no entitlement or privilege check).

Amended by ADR-0007: the mechanism stands, but how arming is confirmed and re-applied is replaced.

## Consequences

- The call is undocumented, so Apple may break it. The mechanism sits behind a swappable lid-guard backend so a `SleepDisabled` backend can be added without rework.
- ~~powerd writes the same kernel bit on its own transitions (wake, display hot-plug, AC change), so the app must read back `AppleClamshellCausesSleep` and re-apply after those events.~~ Superseded by ADR-0007: the read-back is a stale snapshot, so the app re-applies on events and on a timer instead.
- Undocking while the lid is closed is expected to sleep the Mac: powerd clears the bit and the kernel re-evaluates the lid in the same call, faster than we can re-apply. Accepted as a known limitation, because the user docks lid-open. An undock-only `SleepDisabled` helper is the escape hatch if that changes.
- A proof spike on both target Macs (macOS 15 / M1 Max, macOS 26 / M4 Max) gates all further work. If arming fails there, revisit this ADR.

## Considered Options

- **`SleepDisabled` via scoped sudoers rule.** Rejected: any process running as the user can toggle it; it survives crashes and reboots; and it disables kernel emergency sleep.
- **`SleepDisabled` via an `SMAppService` root daemon.** Rejected for v1: the most secure route to root, but it doubles the risky surface (root helper, heartbeat, our own emergency cutoffs) for a personal tool whose lid-closed stretches last minutes.
