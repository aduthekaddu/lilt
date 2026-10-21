#!/bin/sh
# Change the motion preset through the settings window and read it back two ways.
# usage: scripts/drive-settings.sh <out-dir>
set -u
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
out=$1
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$root/build/Lilt.app/Contents/Helpers/lilt"
mkdir -p "$out"; rm -f "$out/.done"
readback() {
    echo "defaults motionPreset=$(defaults read dev.lilt.Lilt motionPreset 2>/dev/null)" > "$out/$1.txt"
    "$lilt" state | grep -A3 '"motion"' >> "$out/$1.txt"
}
readback before
"$probe" scenario "$root/research/scenarios/settings-lively.json" --out "$out/lively" --owner Lilt > /dev/null 2>&1
sleep 0.5
readback after-lively
screencapture -x -o -l "$("$probe" windows --owner Lilt | grep 'Lilt Settings' | sed 's/.* id=\([0-9]*\) .*/\1/')" "$out/settings-lively.png"
"$probe" scenario "$root/research/scenarios/settings-balanced.json" --out "$out/balanced" --owner Lilt > /dev/null 2>&1
sleep 0.5
readback after-balanced
touch "$out/.done"
