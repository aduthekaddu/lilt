#!/bin/sh
# Drive the running Lilt through real pointer input and record what happened.
# Needs a shell with the Accessibility (post event) and Screen Recording grants.
# Stops at the first refused or failed scenario and exits non-zero (see failures.txt).
# usage: scripts/drive-island.sh <out-dir> [scenario ...]
#   default scenarios: hover-click-leave hover-jitter mouse-elsewhere click-path
set -u
[ $# -ge 1 ] || { echo "usage: scripts/drive-island.sh <out-dir> [scenario ...]" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
out=$1; shift
[ $# -eq 0 ] && set -- hover-click-leave hover-jitter mouse-elsewhere click-path
probe="$root/tools/probe/.build/release/lilt-probe"
# Scenario shell steps (features.json) run the CLI through this variable.
LILT_CLI=${LILT_CLI:-$root/build/Lilt.app/Contents/Helpers/lilt}
export LILT_CLI
state_file="$HOME/Library/Caches/dev.lilt.Lilt/debug-state.json"
mkdir -p "$out"
rm -f "$out/.done" "$out/failures.txt"

state() {
    rm -f "$state_file"
    "$probe" notify dev.lilt.debug state
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$state_file" ] && break; sleep 0.2; done
    cp "$state_file" "$out/state-$1.json" 2>/dev/null || echo "{}" > "$out/state-$1.json"
}

relaunch() {
    pid=$(pgrep -x Lilt)
    [ -n "$pid" ] && kill -TERM "$pid"
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Lilt >/dev/null || break; sleep 0.3; done
    open "$root/build/Lilt.app"
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Lilt >/dev/null && break; sleep 0.3; done
    sleep 1.5
}

# Runs one scenario against Lilt; records a refusal or failure and returns its status.
run() {
    "$probe" scenario "$root/research/scenarios/$1.json" --out "$out/$2" --owner-pid "$(pgrep -x Lilt)" > "$out/$2.log" 2>&1
    status=$?
    [ "$status" -eq 0 ] || echo "$1: status $status: $(cat "$out/$2.log")" >> "$out/failures.txt"
    return "$status"
}

state start
for name in "$@"; do
    case $name in
        mouse-elsewhere)
            pid=$(pgrep -x Lilt)
            "$probe" rusage --pid "$pid" --seconds 30 --label lilt-mouse-elsewhere --csv "$out/mouse-elsewhere.rusage.csv" > "$out/mouse-elsewhere.rusage.txt" 2>&1 &
            run mouse-elsewhere mouse-elsewhere
            wait
            ;;
        click-path)
            defaults write dev.lilt.Lilt expandOnHover -bool false
            relaunch
            state click-path-start
            run click-toggle click-toggle
            state click-path-end
            defaults delete dev.lilt.Lilt expandOnHover 2>/dev/null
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
