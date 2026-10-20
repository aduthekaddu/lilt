#!/bin/sh
# Build the Now Playing test fixture into build/LiltTestPlayer.app (ad-hoc signed).
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
app="$root/build/LiltTestPlayer.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
swiftc -O -swift-version 5 -o "$app/Contents/MacOS/LiltTestPlayer" "$root/tools/fixtures/TestPlayer/main.swift"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.lilt.testplayer</string>
  <key>CFBundleName</key><string>Lilt Test Player</string>
  <key>CFBundleDisplayName</key><string>Lilt Test Player</string>
  <key>CFBundleExecutable</key><string>LiltTestPlayer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app" >/dev/null
echo "$app"
