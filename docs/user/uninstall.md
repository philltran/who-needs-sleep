# Uninstall

1. Turn off the watchdog: choose **Turn Off Watchdog** in the menu, or in **Settings…** > Permissions.
   - It's greyed out while the app is armed: choose **Disarm** first. It's also greyed out for a moment while the app is starting up.
   - If it stays greyed out because the lid-sleep flag couldn't be cleared, restart the Mac, which clears the flag, open the app, then turn the watchdog off. If it's still greyed out, turn it off in System Settings as below.
   - If the app won't open, it doesn't offer the item, or the item stays greyed out, turn the watchdog off in System Settings instead: General > Login Items & Extensions, and turn off **WhoNeedsSleep** under **Allow in the Background**.
2. Turn off start at login: in **Settings…** > General, turn off **Open who-needs-sleep at login**. If the app won't open, remove **WhoNeedsSleep** under **Open at Login** in System Settings > General > Login Items & Extensions. If you added the app under **Open at Login** yourself, remove it there.
3. Choose **Quit who-needs-sleep** in the menu. Quitting disarms.
4. Delete the app and what it keeps:

   ```sh
   rm -rf /Applications/WhoNeedsSleep.app                    # or ~/Applications
   [ -L ~/.local/bin/wns ] && rm ~/.local/bin/wns            # the wns link, if you installed it
   rm -rf ~/Library/Application\ Support/who-needs-sleep     # the journal, the logs and wns's socket
   defaults delete dev.who-needs-sleep.app                   # the app's settings
   ```

5. If you added `~/.local/bin` to your PATH just for `wns`, remove that line from your shell's startup file.

The lid-sleep flag doesn't outlive a restart, so restarting the Mac clears anything a crashed copy left behind.
