# Install and update

## Requirements

- A Mac with Apple Silicon, on macOS 15 or later.
- To build from source rather than download: Xcode 26 or later. The Command Line Tools alone can build the core package (`make build`) but not the app or the tests.

## Install

### Download the app

1. Download `WhoNeedsSleep.zip` from the [latest release](https://github.com/philltran/who-needs-sleep/releases/latest). It's signed with Developer ID and notarized by Apple, so macOS opens it without a warning.

2. Optionally, check the download. Download `WhoNeedsSleep.zip.sha256` from the same release into the same folder, then run this there:

   ```sh
   shasum -c WhoNeedsSleep.zip.sha256
   ```

   It prints `WhoNeedsSleep.zip: OK`.

3. Open the zip to unzip it, move `WhoNeedsSleep.app` to `/Applications` (or `~/Applications`) and open it from there. It's a menu-bar app, so it has no Dock icon or window.

Then [set it up](#set-it-up).

### Or build it from source

1. Build the app:

   ```sh
   git clone https://github.com/philltran/who-needs-sleep.git
   cd who-needs-sleep
   make app
   ```

   This makes `build/WhoNeedsSleep.app`, signed ad hoc, so it needs no Apple Developer account.

2. Copy it to `/Applications` (or `~/Applications`) and open it from there:

   ```sh
   ditto build/WhoNeedsSleep.app /Applications/WhoNeedsSleep.app &&
     open /Applications/WhoNeedsSleep.app
   ```

Build on each Mac you run it on. An ad-hoc build copied from another Mac is quarantined, and macOS won't open it until you allow it in System Settings > Privacy & Security.

### Set it up

1. **Turn on the watchdog.** Until you do, the icon shows a warning and the app won't arm. The welcome window the app opens the first time offers **Turn On Watchdog**, and so does the menu. If macOS asks you to approve it, choose **Open Login Items Settings** and turn on **WhoNeedsSleep** under **Allow in the Background**. See [First run and Settings](first-run-and-settings.md#first-run).

2. **Start at login** is on by default in the welcome window, and you can change it later in **Settings…** > General.

3. Optionally, choose **Install Command-Line Tool…**, in the menu or in Settings > General, to link `wns` into `~/.local/bin`. It tells you if that folder isn't on your PATH.

## Updating

### A downloaded app

Quit the app (**Quit who-needs-sleep** in the menu) and download the new `WhoNeedsSleep.zip`. Unzip it, then replace the whole app in `/Applications` rather than copying over it: move the old `WhoNeedsSleep.app` to the Bin, move the new one in, and open it. Releases are all signed with the same Developer ID.

### A build from source

Quit the app, build again, and replace the whole app rather than copying over it. The commands are chained, so a failed build leaves the installed app alone:

```sh
make app &&
  rm -rf /Applications/WhoNeedsSleep.app &&
  ditto build/WhoNeedsSleep.app /Applications/WhoNeedsSleep.app &&
  open /Applications/WhoNeedsSleep.app
```

**After installing an ad-hoc rebuild, choose Turn On Watchdog Again** when the menu offers it. macOS ties the watchdog to the exact build that was turned on, and every ad-hoc rebuild is a new one. Until you do, the app says the watchdog changed or isn't responding, and won't arm. A build signed with your own Team ID (see [Signing](https://github.com/philltran/who-needs-sleep#signing-and-notarization)) keeps the watchdog on across rebuilds.
