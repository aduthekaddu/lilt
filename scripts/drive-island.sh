#!/bin/sh
# Drive the running Lilt through real pointer input and record what happened.
# Needs a shell with the Accessibility (post event) and Screen Recording grants.
# usage: scripts/drive-island.sh <out-dir> [scenario ...]
#   default scenarios: hover-click-leave hover-jitter mouse-elsewhere click-path
set -u
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
out=$1; shift
probe="$root/tools/probe/.build/release/lilt-probe"
state_file="$HOME/Library/Caches/dev.lilt.Lilt/debug-state.json"
mkdir -p "$out"
rm -f "$out/.done"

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

scenarios=${*:-hover-click-leave hover-jitter mouse-elsewhere click-path}
state start
for name in $scenarios; do
    case $name in
        mouse-elsewhere)
            pid=$(pgrep -x Lilt)
            "$probe" rusage --pid "$pid" --seconds 30 --label lilt-mouse-elsewhere --csv "$out/mouse-elsewhere.rusage.csv" > "$out/mouse-elsewhere.rusage.txt" 2>&1 &
            "$probe" scenario "$root/research/scenarios/mouse-elsewhere.json" --out "$out/mouse-elsewhere" --owner Lilt > "$out/mouse-elsewhere.log" 2>&1
            wait
            ;;
        click-path)
            defaults write dev.lilt.Lilt expandOnHover -bool false
            relaunch
            state click-path-start
            "$probe" scenario "$root/research/scenarios/click-toggle.json" --out "$out/click-toggle" --owner Lilt > "$out/click-toggle.log" 2>&1
            state click-path-end
            defaults delete dev.lilt.Lilt expandOnHover 2>/dev/null
            relaunch
            ;;
        *)
            "$probe" scenario "$root/research/scenarios/$name.json" --out "$out/$name" --owner Lilt > "$out/$name.log" 2>&1
            ;;
    esac
    sleep 1
    state "after-$name"
done
echo "$scenarios" > "$out/.done"
