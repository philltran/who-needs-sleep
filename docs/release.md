# Releasing

A release is a notarized, stapled build of the app, zipped and uploaded to GitHub Releases. The website's Download button links to `releases/latest/download/WhoNeedsSleep.zip`, so the zip's name never changes. The version goes in the release's tag and title.

You need a Developer ID signing setup and saved notarization credentials first: see [Signing and notarization](../README.md#signing-and-notarization).

1. **Bump the version and commit it.** Set `MARKETING_VERSION` (the version, like `0.2.0`) and `CURRENT_PROJECT_VERSION` (the build number) in `WhoNeedsSleep.xcodeproj`. Each is set separately in the Debug and Release configurations of every target (the app, the watchdog and `wns`) in `project.pbxproj`: change them all. Commit the bump and push it, so the release's tag lands on it.

2. **Build, notarize and package,** with the network on:

   ```sh
   make app notarize release
   ```

   `make release` refuses an app that isn't signed with Developer ID, or whose stapled ticket it can't validate, before it writes anything. That check asks Apple, so offline it refuses too. It zips the stapled app to `build/release/WhoNeedsSleep.zip`, writes the zip's SHA-256 to `build/release/WhoNeedsSleep.zip.sha256`, and prints the version and the `gh release create` command for step 4. It doesn't publish anything. It warns if `build/release/notes.md` is missing or older than the new zip, since that's likely the last release's notes.

   Don't ship `build/WhoNeedsSleep.zip`. It's the copy `make notarize` uploaded, made before the ticket was stapled, so the app in it opens only while the Mac can reach Apple.

3. **On a Mac that didn't build it, check that the zip opens without a Gatekeeper warning.** Copy `WhoNeedsSleep.zip` and `WhoNeedsSleep.zip.sha256` over with AirDrop or a download, so they're quarantined like a user's download.

   **While online,** in the folder holding them:

   ```sh
   shasum -c WhoNeedsSleep.zip.sha256
   ditto -x -k WhoNeedsSleep.zip .
   xcrun stapler validate WhoNeedsSleep.app
   ```

   `xcrun stapler validate` looks the ticket up with Apple, so it needs the network, and the Command Line Tools on that Mac.

   **Then turn off Wi-Fi,** so only the stapled ticket can vouch for the app:

   ```sh
   spctl --assess --type execute --verbose WhoNeedsSleep.app
   ```

   It should say `accepted` and `source=Notarized Developer ID`. Then open the app for the first time: it should open with no warning.

4. **Publish.** Write the release notes to `build/release/notes.md`, then run the command `make release` printed. `make release` leaves that file alone, but `make clean` deletes it along with the rest of `build/`, so don't clean with notes you haven't published. For version 0.2.0 the command is:

   ```sh
   gh release create v0.2.0 build/release/WhoNeedsSleep.zip build/release/WhoNeedsSleep.zip.sha256 --title "who-needs-sleep 0.2.0" --notes-file build/release/notes.md
   ```

   If the tag doesn't exist yet, `gh` makes it from the latest commit on GitHub's default branch, which is why step 1 pushes the bump.

5. **If the menu's wording changed,** retake the website's screenshots. philltran/who-needs-sleep-site#10 lists them.

6. **The website rebuilds itself** from the published release: the Rebuild website workflow calls the site's build hook (the `NETLIFY_BUILD_HOOK` secret). If a rebuild doesn't start, run that workflow by hand from the repo's Actions tab.
