#!/bin/sh
# Drive the running Lilt through real pointer input and record what happened.
# Needs a shell with the Accessibility (post event) and Screen Recording grants.
# Stops at the first refused or failed scenario and exits non-zero (see failures.txt).
# usage: scripts/drive-island.sh [Lilt.app] <out-dir> [scenario ...]
#   default scenarios: hover-click-leave hover-jitter mouse-elsewhere click-path
set -u
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
. "$root/scripts/lilt-app.sh"
case ${1-} in
    *.app|*.app/) drive_app "$1"; shift ;;
    *) drive_app "$root/build/Lilt.app" ;;
esac
[ $# -ge 1 ] || { echo "usage: scripts/drive-island.sh [Lilt.app] <out-dir> [scenario ...]" >&2; exit 2; }
out=$1; shift
[ $# -eq 0 ] && set -- hover-click-leave hover-jitter mouse-elsewhere click-path
# Scenario shell steps (features.json) run the CLI through this variable.
LILT_CLI=$lilt
export LILT_CLI
target_lilt || exit 3
mkdir -p "$out"
rm -f "$out/.done" "$out/failures.txt"

state() {
    "$lilt" state > "$out/state-$1.json" || echo "{}" > "$out/state-$1.json"
}

# Runs one scenario against Lilt; records a refusal or failure and returns its status.
run() {
    "$probe" scenario "$root/research/scenarios/$1.json" --out "$out/$2" --owner-pid "$LILT_PID" > "$out/$2.log" 2>&1
    status=$?
    [ "$status" -eq 0 ] || echo "$1: status $status: $(cat "$out/$2.log")" >> "$out/failures.txt"
    return "$status"
}

state start
for name in "$@"; do
    case $name in
        mouse-elsewhere)
            "$probe" rusage --pid "$LILT_PID" --seconds 30 --label lilt-mouse-elsewhere --csv "$out/mouse-elsewhere.rusage.csv" > "$out/mouse-elsewhere.rusage.txt" 2>&1 &
            run mouse-elsewhere mouse-elsewhere
            wait
            ;;
        click-path)
            defaults write "$domain" expandOnHover -bool false
            relaunch
            state click-path-start
            run click-toggle click-toggle
            state click-path-end
            defaults delete "$domain" expandOnHover 2>/dev/null
            relaunch
            ;;
        *)
            run "$name" "$name"
            ;;
    esac
    [ -s "$out/failures.txt" ] && break
    sleep 1
    state "after-$name"
done
echo "$*" > "$out/.done"
[ -s "$out/failures.txt" ] && exit 1
exit 0
