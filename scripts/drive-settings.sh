#!/bin/sh
# Change the motion preset through the settings window and read it back two ways.
# Exits non-zero when a scenario was refused or a readback failed (see failures.txt).
# usage: scripts/drive-settings.sh [Lilt.app] <out-dir>
set -u
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
. "$root/scripts/lilt-app.sh"
case ${1-} in
    *.app|*.app/) drive_app "$1"; shift ;;
    *) drive_app "$root/build/Lilt.app" ;;
esac
[ $# -eq 1 ] || { echo "usage: scripts/drive-settings.sh [Lilt.app] <out-dir>" >&2; exit 2; }
out=$1
mkdir -p "$out"; rm -f "$out/.done" "$out/failures.txt"

fail() { echo "$*" >> "$out/failures.txt"; }
finish() {
    touch "$out/.done"
    [ -s "$out/failures.txt" ] && exit 1
    exit 0
}

readback() {
    echo "defaults motionPreset=$(defaults read "$domain" motionPreset 2>/dev/null)" > "$out/$1.txt"
    if "$lilt" state > "$out/$1.state.json" 2>&1; then
        grep -A3 '"motion"' "$out/$1.state.json" >> "$out/$1.txt"
    else
        fail "readback $1: lilt state failed: $(cat "$out/$1.state.json")"
    fi
}

run() {
    "$probe" scenario "$root/research/scenarios/$1.json" --out "$out/$2" --owner-pid "$LILT_PID" > "$out/$2.log" 2>&1
    status=$?
    [ "$status" -eq 0 ] && return 0
    fail "$1: status $status: $(cat "$out/$2.log")"
    finish
}

target_lilt || exit 3
readback before
run settings-lively lively
sleep 0.5
readback after-lively
screencapture -x -o -l "$("$probe" windows --owner Lilt | grep 'layer=0 ' | sed 's/.* id=\([0-9]*\) .*/\1/')" "$out/settings-lively.png"
run settings-balanced balanced
sleep 0.5
readback after-balanced
finish
