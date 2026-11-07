#!/bin/sh
# Wraps the wns-spike CLI in a minimal app bundle for network proof tests 8–9
# (docs/spike/m0-proof-runbook.md).
#
# macOS hides Wi‑Fi network names from any process without Location
# permission, and a bare command-line binary can't be given it. The bundle
# gives wns-spike an identity and a Location usage string, so macOS can ask.
#
# This is throwaway spike tooling, not how the app is built. The real app is
# bundled and signed by its Xcode project (ADR-0004); nothing here carries
# forward.
#
# usage: make-spike-app.sh
#
# Builds the package, then writes and ad-hoc signs
# Packages/WhoNeedsSleepCore/.build/WNSSpike.app. Needs only the Command Line
# Tools. Rebuilding changes the ad-hoc signature, so macOS may ask again for
# Location and for keychain access.

set -eu

package="$(cd "$(dirname "$0")/../Packages/WhoNeedsSleepCore" && pwd)"
bundle_id="dev.who-needs-sleep.spike"

cd "$package"
swift build --product wns-spike
binary="$(swift build --product wns-spike --show-bin-path)/wns-spike"

app="$package/.build/WNSSpike.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$binary" "$app/Contents/MacOS/wns-spike"

cat >"$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key>
	<string>$bundle_id</string>
	<key>CFBundleName</key>
	<string>WNSSpike</string>
	<key>CFBundleExecutable</key>
	<string>wns-spike</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.0.0</string>
	<key>CFBundleVersion</key>
	<string>0</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSLocationUsageDescription</key>
	<string>The who-needs-sleep proof spike reads Wi‑Fi network names to find and join your hotspot.</string>
	<key>NSLocationWhenInUseUsageDescription</key>
	<string>The who-needs-sleep proof spike reads Wi‑Fi network names to find and join your hotspot.</string>
</dict>
</plist>
EOF
plutil -lint -s "$app/Contents/Info.plist"

codesign --force --sign - --identifier "$bundle_id" "$app"

echo "built $app"
echo "run network commands as: $app/Contents/MacOS/wns-spike <command>"
