# who-needs-sleep

A macOS menu-bar app that keeps a MacBook awake with the lid closed while a coding agent is working, so you can close the lid on a busy agent and carry the Mac somewhere else without the agent stopping. The rest of the time the Mac sleeps as it normally would.

It's a personal tool, built for one workflow (Claude Code and Codex on Apple Silicon MacBooks) and shared under the MIT licence as it is. It is still in development: the features listed under [Planned](#planned) aren't built yet.

## What it does

The app is **armed** only while a **watched agent** is **busy**, or while you've chosen a **manual override**. While it's armed, closing the lid doesn't sleep the Mac. The rest of the time it's **disarmed**, and closing the lid sleeps the Mac as usual.

- **Watched agents** are the Claude Code and Codex command-line tools, and T3 Code. Other desktop agent apps aren't watched, because they ask macOS to stay awake all day whether they're working or not.
- **Busy** means the agent, or anything it launched, is asking macOS to stay awake or is running a tool command (a build, a test run, a shell command). An agent sitting idle at its prompt isn't busy. It stays busy for a short hold-off after both stop: by default 90 seconds for Claude Code and 5 minutes for Codex, which makes no keep-awake requests of its own. T3 Code is busy only while its own setting, "Keep awake while agents work", keeps the Mac awake, and for 90 seconds after.
- The app checks every 2 seconds, so it arms within a few seconds of an agent getting busy.
- **Manual override:** **Keep Awake Manually** in the menu arms the app for 1, 2 or 4 hours (or the durations you set in Settings), or until you turn it off. A timed override ends on its own. A busy agent still counts as the reason while the override runs, and the override takes over when the agent finishes.
- **Disarm** in the menu disarms at once, whatever the reason, and ends any override. It holds off the agent sessions busy at that moment until each is idle or has exited, or until the lid opens after being closed. Any other Claude Code or Codex session that gets busy arms as usual, and so does a manual override chosen meanwhile. T3 Code is held off as a whole, including runs it starts later, but a Claude Code session in it can arm the app again: see [T3 Code](docs/user/first-run-and-settings.md#t3-code). **Allow Agents Again** in the menu releases them all at once.
- While armed, the app also keeps the Mac from idle-sleeping with the lid open. The display can still sleep.
- **History…** in the menu opens a window listing the last 50 lid-closed sessions, newest first: start, end, arming reason, disarm reason, battery used, peak thermal state and network gaps and switches, with desk-mode sessions and ones the app stopped during marked. It shows a session as soon as it's recorded.
- When the lid closes while armed, the app turns the display off, so macOS locks as it does whenever the display turns off (see [Recommended macOS settings](docs/user/settings.md)). It leaves the displays alone while an external display is connected.

## Install

Download [`WhoNeedsSleep.zip`](https://github.com/philltran/who-needs-sleep/releases/latest/download/WhoNeedsSleep.zip) from the [latest release](https://github.com/philltran/who-needs-sleep/releases/latest), unzip it, move `WhoNeedsSleep.app` to Applications and open it. It needs a Mac with Apple Silicon, on macOS 15 or later. Its welcome window asks you to turn on the watchdog (crash protection): the app won't arm until you do.

[Install and update](docs/user/install.md) has the details, and how to build the app from source instead.

## User guide

- [Overview](docs/user/overview.md): what the app does, and the terms the guide uses (armed, busy, watched agent, manual override, watchdog…).
- [Install and update](docs/user/install.md): requirements, downloading or building the app, and updating.
- [First run and Settings](docs/user/first-run-and-settings.md): the welcome window, the Settings window and its Permissions section.
- [The menu-bar icon](docs/user/menu-bar-icon.md).
- [The `wns` command](docs/user/cli.md).
- [Safety](docs/user/safety.md).
- [How it works without root](docs/user/how-it-works.md), checking the state yourself, and the event log.
- [Recommended macOS settings](docs/user/settings.md).
- [Known limitations](docs/user/limitations.md).
- [Uninstall](docs/user/uninstall.md).

For questions, use [Discussions](https://github.com/philltran/who-needs-sleep/discussions).

## Planned

Not built yet:

- **Hotspot failover** onto your phone's hotspot when Wi‑Fi drops during a lid-closed session ([#17](https://github.com/philltran/who-needs-sleep/issues/17)), and **switch-back** to a known network ([#18](https://github.com/philltran/who-needs-sleep/issues/18)), with the hotspot's name and password and the Location permission in Settings.

## Development

```sh
make build      # build the core package (the Command Line Tools are enough)
make test       # run the core package's tests (needs Xcode)
make app        # build build/WhoNeedsSleep.app (needs Xcode)
make clean      # remove what these built
```

Run them with macOS's own `make`. The app is a thin Xcode project (the app, the watchdog and `wns`); all the logic is in the local Swift package `Packages/WhoNeedsSleepCore`, tested with `swift test` and Swift Testing.

- [`CONTEXT.md`](CONTEXT.md) defines the project's terms (armed, watched agent, busy, lid-closed session…).
- Design decisions live in [`docs/adr/`](docs/adr/).
- [`docs/user/cli.md`](docs/user/cli.md) documents `wns` and its socket protocol.

### Signing and notarization

Builds are signed ad hoc by default, so a fresh clone builds with no Apple Developer account. Signing comes from `Config/Signing.xcconfig`, which optionally includes `Config/Signing.local.xcconfig`. That file is gitignored, so your identity and Team ID stay out of the repo.

**To sign with your own identity,** copy the example and fill it in:

```sh
cp -n Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
```

Set `CODE_SIGN_IDENTITY` to a certificate in your keychain and `DEVELOPMENT_TEAM` to your Team ID, then run `make app` again. After switching signing either way, choose **Turn On Watchdog Again** once.

**To notarize,** which needs a paid Apple Developer membership:

1. Set `CODE_SIGN_IDENTITY = Developer ID Application` in `Config/Signing.local.xcconfig`, with your Team ID.
2. Save your notarization credentials in the keychain once, under the profile name `who-needs-sleep`. It asks for an app-specific password:

   ```sh
   xcrun notarytool store-credentials who-needs-sleep --apple-id you@example.com --team-id YOUR_TEAM_ID
   ```

3. Build, notarize and staple:

   ```sh
   make app notarize
   ```

   `make notarize` zips `build/WhoNeedsSleep.app`, submits it with `xcrun notarytool` and waits, staples the ticket to the app, and checks it with Gatekeeper. It refuses an app that isn't signed with a Developer ID Application identity, before uploading anything. To use another keychain profile, run `make notarize NOTARY_PROFILE=<name>`. If Apple rejects the build, `xcrun notarytool log <submission id> --keychain-profile who-needs-sleep` says why.

`make app` always builds the way notarization needs: without the debugger entitlement, and with a secure timestamp, so a Developer ID build needs the network.

**To publish a release,** follow the checklist in [`docs/release.md`](docs/release.md). `make release` zips the notarized, stapled app to `build/release/WhoNeedsSleep.zip` for GitHub Releases. It refuses an app that isn't signed with Developer ID or has no stapled ticket.

## Licence

[MIT](LICENSE).

To report a security problem, see [`SECURITY.md`](SECURITY.md).
