#!/bin/sh
# Build Lilt.app from the Swift package: the app, the media bridge helper, the CLI and the Liltlets that come with it.
# usage: scripts/build-app.sh [debug|release]   (default: release)
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
. "$root/scripts/lilt-app.sh"
bundle_id=${LILT_BUNDLE_ID:-$installed_id}
check_bundle_id "$bundle_id"
config=${1:-release}
version=${LILT_VERSION:-1.2.0}
build_number=${LILT_BUILD:-1}

# Written straight into the plists. Digits and dots need no escaping; anything else is refused
# so a value cannot break out of the string element.
case $version in
    ''|*[!0-9.]*) echo "LILT_VERSION must be made of digits and dots" >&2; exit 1 ;;
esac
case $build_number in
    ''|*[!0-9.]*) echo "LILT_BUILD must be made of digits and dots" >&2; exit 1 ;;
esac

cd "$root"
swift build -c "$config" --product Lilt
swift build -c "$config" --product LiltMediaBridge
swift build -c "$config" --product LiltCLI
swift build -c "$config" --product WorldClock
swift build -c "$config" --product Connection
bin=$(swift build -c "$config" --show-bin-path)

app="$root/build/Lilt.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
cp "$bin/Lilt" "$app/Contents/MacOS/Lilt"
cp "$bin/LiltCLI" "$app/Contents/Helpers/lilt"

# SwiftPM with the Command Line Tools marks the app as built with the macOS 14 SDK, so newer
# systems draw its windows in the old style. Mark it with the SDK it was built with.
vtool -set-build-version macos 14.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace \
    -output "$app/Contents/MacOS/Lilt" "$app/Contents/MacOS/Lilt"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>Lilt</string>
  <key>CFBundleDisplayName</key><string>Lilt</string>
  <key>CFBundleExecutable</key><string>Lilt</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build_number</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHumanReadableCopyright</key><string>Open source. A little motion. A lot of magic.</string>
  <key>NSAppleEventsUsageDescription</key><string>Lilt shows the Terminal or iTerm tab a coding agent works in. Only asked when you press the button that goes there.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Lilt shows your next event in the island ten minutes before it starts, with a button to join its video call. Only asked when you turn on Upcoming events.</string>
</dict>
</plist>
PLIST

# The bridge's bundle ID must start with com.apple.: MediaRemote only answers callers
# whose identifier does (verified on macOS 27, see docs/research/comparison.md).
bridge="$app/Contents/Helpers/LiltMediaBridge.app"
mkdir -p "$bridge/Contents/MacOS"
cp "$bin/LiltMediaBridge" "$bridge/Contents/MacOS/LiltMediaBridge"
cat > "$bridge/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.apple.lilt.media-bridge</string>
  <key>CFBundleName</key><string>LiltMediaBridge</string>
  <key>CFBundleExecutable</key><string>LiltMediaBridge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build_number</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSBackgroundOnly</key><true/>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# Each is a folder as a Liltlet of the user's own is: its manifest and its program.
for liltlet in WorldClock:world-clock Connection:connection; do
    folder="$app/Contents/Resources/Liltlets/${liltlet#*:}"
    mkdir -p "$folder"
    cp "$root/Liltlets/${liltlet#*:}/liltlet.json" "$folder/liltlet.json"
    cp "$bin/${liltlet%%:*}" "$folder/${liltlet#*:}"
done

if [ -f "$root/Resources/AppIcon.icns" ]; then
    cp "$root/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
fi

# The license travels with the app. The helpers (the media bridge and the lilt command) ship
# only inside Lilt.app, so this one copy covers them. Required, so a missing file fails the build.
cp "$root/LICENSE" "$app/Contents/Resources/LICENSE"

"$root/scripts/sign-app.sh" "$app" >/dev/null
echo "$app"
