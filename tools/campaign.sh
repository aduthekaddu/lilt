#!/bin/sh
# Run measurement scenarios against one app; meant for a shell that holds the
# Accessibility and Screen Recording grants. Writes a done marker when finished.
# usage: tools/campaign.sh <label> <pid> <scenario-name>...
set -u
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
label=$1; pid=$2; shift 2
probe="$root/tools/probe/.build/release/lilt-probe"
# Presses must land on the measured app's own windows; its process name is its window owner.
owner=$(basename "$(ps -p "$pid" -o comm=)")
out="$root/research/raw/$label/runs"
mkdir -p "$out"
rm -f "$out/.campaign-done"
for name in "$@"; do
    dir="$out/$name-$(date +%H%M%S)"
    if [ "$name" = mouse-elsewhere ]; then
        "$probe" rusage --pid "$pid" --seconds 30 --label "$label-mouse-elsewhere" --csv "$dir.rusage.csv" > "$dir.rusage.txt" 2>&1 &
    fi
    "$probe" scenario "$root/research/scenarios/$name.json" --out "$dir" --owner "$owner" > "$dir.log" 2>&1
    wait
    sleep 1.5
done
echo "$label: $*" > "$out/.campaign-done"
