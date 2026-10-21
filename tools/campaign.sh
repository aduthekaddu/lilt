#!/bin/sh
# Run measurement scenarios against one app; meant for a shell that holds the
# Accessibility and Screen Recording grants. Writes a done marker when finished and exits
# non-zero when a scenario was refused or failed (see failures.txt).
# usage: tools/campaign.sh <label> <pid> <scenario-name>...
set -u
[ $# -ge 3 ] || { echo "usage: tools/campaign.sh <label> <pid> <scenario-name>..." >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
label=$1; pid=$2; shift 2
probe="$root/tools/probe/.build/release/lilt-probe"
# Scenario shell steps (features.json) run the CLI through this variable.
LILT_CLI=${LILT_CLI:-$root/build/Lilt.app/Contents/Helpers/lilt}
export LILT_CLI
out="$root/research/raw/$label/runs"
mkdir -p "$out"
rm -f "$out/.campaign-done" "$out/failures.txt"
for name in "$@"; do
    dir="$out/$name-$(date +%H%M%S)"
    if [ "$name" = mouse-elsewhere ]; then
        "$probe" rusage --pid "$pid" --seconds 30 --label "$label-mouse-elsewhere" --csv "$dir.rusage.csv" > "$dir.rusage.txt" 2>&1 &
    fi
    # Presses must reach the measured process itself.
    "$probe" scenario "$root/research/scenarios/$name.json" --out "$dir" --owner-pid "$pid" > "$dir.log" 2>&1
    status=$?
    wait
    if [ "$status" -ne 0 ]; then
        echo "$name: status $status: $(cat "$dir.log")" >> "$out/failures.txt"
        break
    fi
    sleep 1.5
done
echo "$label: $*" > "$out/.campaign-done"
[ -s "$out/failures.txt" ] && exit 1
exit 0
