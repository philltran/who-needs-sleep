# Install and update

## Requirements

- A Mac with Apple Silicon, on macOS 15 or later.
- Xcode 26 or later, to build the app. The Command Line Tools alone can build the core package (`make build`) but not the app or the tests.

## Install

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

   It's a menu-bar app, so it has no Dock icon or window.

3. **Turn on the watchdog.** Until you do, the icon shows a warning and the app won't arm. Choose **Turn On Watchdog** in the menu. If macOS asks you to approve it, choose **Open Login Items Settings** and turn on **WhoNeedsSleep** under **Allow in the Background**.

4. Optionally, choose **Install Command-Line Tool…** to link `wns` into `~/.local/bin`. It tells you if that folder isn't on your PATH.

5. Optionally, have the app open at login: System Settings > General > Login Items & Extensions > **Open at Login**, then add WhoNeedsSleep. The app doesn't offer this itself yet.

Build on each Mac you run it on. An ad-hoc build copied from another Mac is quarantined, and macOS won't open it until you allow it in System Settings > Privacy & Security.

### Updating

Quit the app (**Quit who-needs-sleep** in the menu), build again, and replace the whole app rather than copying over it. The commands are chained, so a failed build leaves the installed app alone:

```sh
make app &&
  rm -rf /Applications/WhoNeedsSleep.app &&
  ditto build/WhoNeedsSleep.app /Applications/WhoNeedsSleep.app &&
  open /Applications/WhoNeedsSleep.app
```

**After installing an ad-hoc rebuild, choose Turn On Watchdog Again** when the menu offers it. macOS ties the watchdog to the exact build that was turned on, and every ad-hoc rebuild is a new one. Until you do, the app says the watchdog changed or isn't responding, and won't arm. A build signed with your own Team ID (see [Signing](https://github.com/philltran/who-needs-sleep#signing-and-notarization)) keeps the watchdog on across rebuilds.
