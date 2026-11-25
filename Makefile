# Builds, tests and packages who-needs-sleep. Plain make, so macOS's own
# /usr/bin/make runs it.
#
#   make build      builds the core package (the Command Line Tools are enough)
#   make test       runs the core package's tests (needs Xcode)
#   make app        builds build/WhoNeedsSleep.app (needs Xcode)
#   make notarize   notarizes and staples a Developer ID build of the app
#   make release    zips the notarized, stapled app for GitHub Releases
#   make clean      removes what these targets built
#
# Signing comes from Config/Signing.xcconfig: ad hoc unless you add
# Config/Signing.local.xcconfig (see the README).

PACKAGE = Packages/WhoNeedsSleepCore
PROJECT = WhoNeedsSleep.xcodeproj
SCHEME = WhoNeedsSleep
CONFIGURATION = Release
BUILD_DIR = build
DERIVED_DATA = $(BUILD_DIR)/DerivedData
APP = $(BUILD_DIR)/WhoNeedsSleep.app
NOTARY_ZIP = $(BUILD_DIR)/WhoNeedsSleep.zip
# The keychain profile `xcrun notarytool store-credentials` saved.
NOTARY_PROFILE = who-needs-sleep
RELEASE_DIR = $(BUILD_DIR)/release
RELEASE_ZIP = $(RELEASE_DIR)/WhoNeedsSleep.zip
RELEASE_NOTES = $(RELEASE_DIR)/notes.md

.PHONY: build test app notarize release clean

# notarize must never run alongside the app build it notarizes, nor release
# alongside the stapling it packages, even under -j.
.NOTPARALLEL:

build:
	swift build --package-path $(PACKAGE)

# The guard kills a run that hangs or runs away with memory, along with the
# swiftpm-testing-helper that killing swift test alone would leave running.
test:
	scripts/guarded-swift-test.sh --package-path $(PACKAGE)

# xcodebuild makes the scheme itself, since the project has no shared one.
# The build is one notarization accepts: no debugger entitlement
# (get-task-allow) and a secure timestamp, which a Developer ID build fetches
# from Apple, so it needs the network. An ad-hoc build skips the timestamp.
# Any flags set in Signing.local.xcconfig are kept. The app is copied out of
# DerivedData so it has a fixed path, and the old copy goes first, so a failed
# build leaves no app to install or notarize.
app:
	rm -rf $(APP)
	xcodebuild build -quiet -project $(PROJECT) -scheme $(SCHEME) \
		-configuration $(CONFIGURATION) -destination 'generic/platform=macOS' \
		-derivedDataPath $(DERIVED_DATA) \
		CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS='$$(inherited) --timestamp'
	ditto $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/WhoNeedsSleep.app $(APP)
	@codesign -dv $(APP) 2>&1 | grep -E '^(Identifier|Signature|TeamIdentifier)='

# Apple notarizes only Developer ID builds, so an ad-hoc or Apple Development
# build is refused before anything is uploaded. The requirement is Apple's own
# for Developer ID: a chain to Apple's root through the Developer ID CA, with a
# Developer ID Application leaf, so a look-alike certificate doesn't pass.
DEVELOPER_ID = anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
	and certificate leaf[field.1.2.840.113635.100.6.1.13] exists

notarize:
	@test -d $(APP) || { echo "$(APP) is missing. Run make app first." >&2; exit 1; }
	@codesign --verify -R='$(DEVELOPER_ID)' $(APP) 2>/dev/null || { \
		echo "$(APP) isn't signed with a Developer ID Application identity, so Apple won't notarize it." >&2; \
		echo "Set one in Config/Signing.local.xcconfig (see the README), then run make app again." >&2; \
		exit 1; }
	rm -f $(NOTARY_ZIP)
	ditto -c -k --keepParent $(APP) $(NOTARY_ZIP)
	xcrun notarytool submit $(NOTARY_ZIP) --keychain-profile "$(NOTARY_PROFILE)" --wait
	xcrun stapler staple $(APP)
	spctl --assess --type execute --verbose $(APP)

# notarize's zip is the one it uploaded, made before the ticket was stapled,
# so the app in it passes Gatekeeper only while the Mac can reach Apple. The
# release zip is made from the stapled app instead. Its name never changes,
# since the website's Download button links to
# releases/latest/download/WhoNeedsSleep.zip; the version goes in the
# release's tag and title. Both checks run before anything is written, and
# nothing is published: the gh command is printed, not run. The stapler check
# looks the ticket up with Apple, so it needs the network; offline it fails,
# and nothing is written. The release notes in $(RELEASE_NOTES) are left
# alone, with a warning if they're missing or older than the new zip, so the
# last release's notes don't go out again unnoticed.
release:
	@test -d $(APP) || { echo "$(APP) is missing. Run make app notarize first." >&2; exit 1; }
	@codesign --verify -R='$(DEVELOPER_ID)' $(APP) 2>/dev/null || { \
		echo "$(APP) isn't signed with a Developer ID Application identity, so it can't be released." >&2; \
		echo "Set one in Config/Signing.local.xcconfig (see the README), then run make app notarize again." >&2; \
		exit 1; }
	@xcrun stapler validate $(APP) >/dev/null 2>&1 || { \
		echo "Couldn't validate a stapled notarization ticket on $(APP), so it can't be released." >&2; \
		echo "This check needs the network. If the app has no ticket, run make notarize first: it notarizes the app and staples the ticket." >&2; \
		exit 1; }
	rm -f $(RELEASE_ZIP) $(RELEASE_ZIP).sha256
	mkdir -p $(dir $(RELEASE_ZIP))
	ditto -c -k --keepParent $(APP) $(RELEASE_ZIP)
	cd $(dir $(RELEASE_ZIP)) && shasum -a 256 $(notdir $(RELEASE_ZIP)) > $(notdir $(RELEASE_ZIP)).sha256
	@version=$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' $(APP)/Contents/Info.plist) && \
		build=$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' $(APP)/Contents/Info.plist) && \
		echo && \
		echo "Packaged version $$version (build $$build) as $(RELEASE_ZIP)." && \
		echo "Write the release notes to $(RELEASE_NOTES), then publish it with:" && \
		echo && \
		echo "  gh release create v$$version $(RELEASE_ZIP) $(RELEASE_ZIP).sha256 --title \"who-needs-sleep $$version\" --notes-file $(RELEASE_NOTES)"
	@test $(RELEASE_NOTES) -nt $(RELEASE_ZIP) || { \
		echo >&2; \
		echo "Warning: $(RELEASE_NOTES) is missing or older than this zip, so it may hold the last release's notes." >&2; \
		echo "Write this release's notes there before you publish." >&2; }

clean:
	rm -rf $(BUILD_DIR)
	swift package --package-path $(PACKAGE) clean
