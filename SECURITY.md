# Security

who-needs-sleep keeps a Mac awake with the lid closed. A few bugs could leave a Mac awake in a bag after it should have slept, draining its battery or overheating. Those are security problems: report them privately.

## Scope

- **The Mac stays awake after the app has quit, crashed or disarmed.**
- **The lid-sleep flag** is set when it shouldn't be, or reported cleared when it isn't.
- **A safety rule fails to fire:** the battery cap, the battery floor, the thermal rule or the hot bag. Or the **safety latch** fails: the app arms again before the lid is seen open, after a safety rule fired with the lid closed or unknown.
- **The watchdog fails:** it doesn't relaunch the app or disarm when the app crashes or hangs while armed, or the app arms without a healthy watchdog.
- **The `wns` socket** lets another user's process talk to the app. Any process running as you can use it, by design.

An ordinary bug, such as the app staying armed too long or arming when it shouldn't have while it's running normally, goes in a [bug report](https://github.com/philltran/who-needs-sleep/issues/new/choose). The [known limitations](docs/user/limitations.md) aren't security problems.

[Safety](docs/user/safety.md) describes what the app promises today, and [How it works without root](docs/user/how-it-works.md) describes the lid-sleep flag.

## How to report

Use GitHub's [private vulnerability reporting](https://github.com/philltran/who-needs-sleep/security/advisories/new). Never open a public issue, discussion or pull request for a security problem.

Say what you saw, on which app version (or the commit you built from), macOS version and Mac model, and how to make it happen again if you can. The output of `wns status --json` helps; check it for anything you'd rather not share first.

## Supported versions

Only the latest release, or, until there is one, the latest commit on `main`. A fix goes into a new release or commit, not into older ones.

## What to expect

This is a personal project, shared as it is. Responses are best-effort, and there's no promise of how soon you'll hear back or when a fix will land.
