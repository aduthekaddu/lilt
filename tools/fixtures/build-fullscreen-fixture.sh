#!/bin/sh
# Build the fullscreen fixture into build/LiltFullscreenFixture.app (ad-hoc signed).
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
app="$root/build/LiltFullscreenFixture.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
swiftc -O -swift-version 5 -o "$app/Contents/MacOS/fixture" "$root/tools/fixtures/FullscreenWindow/main.swift"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.lilt.fullscreen-fixture</string>
  <key>CFBundleName</key><string>Lilt Fullscreen Fixture</string>
  <key>CFBundleExecutable</key><string>fixture</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$app" >/dev/null
echo "$app"
