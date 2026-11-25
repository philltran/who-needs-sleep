# Uninstall

1. Choose **Quit who-needs-sleep** in the menu. Quitting disarms.
2. Turn off the watchdog: System Settings > General > Login Items & Extensions, and turn off **WhoNeedsSleep** under **Allow in the Background**. If you added the app under **Open at Login**, remove it there too.
3. Delete the app and what it keeps:

   ```sh
   rm -rf /Applications/WhoNeedsSleep.app                    # or ~/Applications
   [ -L ~/.local/bin/wns ] && rm ~/.local/bin/wns            # the wns link, if you installed it
   rm -rf ~/Library/Application\ Support/who-needs-sleep     # the journal and wns's socket
   defaults delete dev.who-needs-sleep.app                   # the app's settings
   ```

4. If you added `~/.local/bin` to your PATH just for `wns`, remove that line from your shell's startup file.

The lid-sleep flag doesn't outlive a restart, so restarting the Mac clears anything a crashed copy left behind.
