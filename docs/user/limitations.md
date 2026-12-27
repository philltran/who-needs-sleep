# Known limitations

- **Undocking with the lid closed is expected to sleep the Mac.** macOS resets the lid-sleep flag as power or the external display is disconnected, and decides about the lid in the same moment, before the app can set the flag again. This hasn't been measured yet. Dock and undock with the lid open.
- **Plugging in power with the lid closed sleeps the Mac.** This was measured on macOS 26: the Mac began to sleep within about a second of the charger going in, before the app could set the flag again. Plug in with the lid open. Afterwards, the menu reports a guard failure.
- **Codex thinking for longer than its hold-off without running a command looks idle,** so with the lid closed the Mac sleeps. The hold-off is 5 minutes by default, and you can raise it to 1 hour in [Settings](first-run-and-settings.md#agents) > Agents.
- **T3 Code is detected only through its own setting,** "Keep awake while agents work". With that off, or if a T3 Code update changes how it keeps the Mac awake, a Codex run in T3 Code looks idle, so with the lid closed the Mac sleeps. If you delete or replace the T3 Code app while it's open, relaunch it. A T3 Code server started from the command line isn't watched. See [T3 Code](first-run-and-settings.md#t3-code).
- **Claude Code installed with an old npm release** that runs as a Node script isn't watched. Update it, or use the native installer.
- **A timed manual override follows the wall clock.** Setting the clock back makes it last longer. The battery cap and the hot-bag clock follow the wall clock too, so setting it back delays them.
- **Display-off is skipped while any other display is connected,** including Sidecar and AirPlay displays, so the built-in display can stay on with the lid closed then.
- **Some behaviour has only been checked on macOS 26 so far:** setting the flag again after power changes, and turning the display off. Their runs on macOS 15 are still to do.
