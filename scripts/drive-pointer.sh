#!/bin/sh
# Drive the island's pointer and trackpad rules on a running Lilt and report each check.
# Needs the Accessibility and Screen Recording grants and LiltDebugInterface on.
# Exits 0 when every check passed, 1 when one failed (listed in status.txt), 3 when it could not run.
# usage: scripts/drive-pointer.sh <Lilt.app> <out-dir>
set -u
[ $# -eq 2 ] || { echo "usage: scripts/drive-pointer.sh <Lilt.app> <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
app=$1
mkdir -p "$2"
out=$(CDPATH='' cd -- "$2" && pwd)
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$app/Contents/Helpers/lilt"
rm -f "$out/.done" "$out/status.txt" "$out/checks.txt"

finish() {
    "$probe" notify dev.lilt.testplayer.command quit
    "$lilt" activity end build > /dev/null 2>&1
    "$lilt" activity end deploy > /dev/null 2>&1
    "$lilt" close > /dev/null 2>&1
    printf '%s\n' "$1" > "$out/status.txt"
    cat "$out/checks.txt" >> "$out/status.txt" 2> /dev/null
    touch "$out/.done"
    exit "$2"
}

field() {
    python3 -I - "$1" "$2" 2>/dev/null <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
print(state.get(sys.argv[2], "closed" if sys.argv[2] == "page" else ""))
PY
}

failed=0
check() {
    # check <name> <ok:0|1> <detail>
    if [ "$2" = 0 ]; then echo "PASS $1: $3" >> "$out/checks.txt"; else echo "FAIL $1: $3" >> "$out/checks.txt"; failed=1; fi
}

run() {
    # run <name> <json> [extra probe args]
    name=$1; shift
    printf '%s\n' "$1" > "$out/$name.json"; shift
    "$probe" scenario "$out/$name.json" --out "$out/$name" "$@" > "$out/$name.log" 2>&1 || finish "could not run $name: $(cat "$out/$name.log")" 3
}

"$probe" guard > "$out/guard.txt" || finish "not started: $(cat "$out/guard.txt")" 3
run away '{"name":"away","steps":[{"at":0.0,"action":"move","x":735,"y":600},{"at":0.2,"action":"end"}]}'
pid=$(pgrep -x Lilt)
[ -n "$pid" ] && kill -TERM "$pid"
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Lilt > /dev/null || break; sleep 0.3; done
open "$app"
sleep 3
"$probe" notify dev.lilt.testplayer.command quit
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do pgrep -f LiltTestPlayer.app/Contents/MacOS > /dev/null || break; sleep 0.25; done
open -g "$root/build/LiltTestPlayer.app" --args --silent --gap 0.3
sleep 4
"$lilt" activity start build --title "Building Lilt" --progress 0.4 --priority ambient --quiet
"$lilt" activity start deploy --title "Deploying" --symbol paperplane.fill --priority ambient --quiet
"$lilt" close > /dev/null 2>&1
sleep 0.8
lilt_pid=$(pgrep -x Lilt)

# 1. A peek grows under a still pointer: it must not open the island.
run growth '{"name":"growth","steps":[{"at":0.0,"action":"move","x":735,"y":58},{"at":1.0,"action":"notify","command":"dev.lilt.testplayer.command","note":"next"},{"at":2.6,"action":"end"}]}'
"$lilt" state > "$out/state-growth.json"
p=$(field "$out/state-growth.json" presentation)
[ "$p" != expanded ]; check "peek-under-still-pointer" $? "presentation=$p"
run away2 '{"name":"away2","steps":[{"at":0.0,"action":"glide","x":735,"y":600,"duration":0.15},{"at":3.2,"action":"end"}]}'

# 2. Quick flicks through the notch toward the menu bar must not open it.
run flicks '{"name":"flicks","steps":[{"at":0.0,"action":"move","x":735,"y":300},{"at":0.3,"action":"glide","x":735,"y":4,"duration":0.07},{"at":0.4,"action":"glide","x":735,"y":300,"duration":0.07},{"at":0.9,"action":"glide","x":700,"y":4,"duration":0.07},{"at":1.0,"action":"glide","x":700,"y":280,"duration":0.07},{"at":1.5,"action":"glide","x":770,"y":6,"duration":0.08},{"at":1.62,"action":"glide","x":770,"y":300,"duration":0.08},{"at":2.6,"action":"end"}]}'
"$lilt" state > "$out/state-flicks.json"
p=$(field "$out/state-flicks.json" presentation)
[ "$p" != expanded ]; check "flicks-through-the-notch" $? "presentation=$p"

# 3. Moving in and resting opens it (this also shows mouse-moved events reach the panel).
run rest '{"name":"rest","steps":[{"at":0.0,"action":"move","x":735,"y":300},{"at":0.2,"action":"glide","x":735,"y":16,"duration":0.5},{"at":1.9,"action":"end"}]}'
"$lilt" state > "$out/state-rest.json"
p=$(field "$out/state-rest.json" presentation)
[ "$p" = expanded ]; check "move-in-and-rest-opens" $? "presentation=$p"

# 4. A two-finger horizontal swipe over the open island must not change the page.
before=$(field "$out/state-rest.json" page)
run swipe '{"name":"swipe","steps":[{"at":0.0,"action":"swipe","dx":-90,"dy":0,"duration":0.25},{"at":0.9,"action":"end"}]}'
"$lilt" state > "$out/state-swipe.json"
after=$(field "$out/state-swipe.json" page)
[ "$before" = "$after" ]; check "horizontal-swipe-keeps-the-page" $? "before=$before after=$after"

# 5. A page button opens its page.
"$probe" ax --pid "$lilt_pid" --match "Building Lilt" > "$out/ax-building.txt" 2>&1
target=$(awk -F'\t' '$1 == "AXButton" { split($3, f, " "); printf "%d %d", f[1] + f[3] / 2, f[2] + f[4] / 2; exit }' "$out/ax-building.txt")
if [ -z "$target" ]; then
    check "page-button-opens-its-page" 1 "no page button labelled 'Building Lilt' (see ax-building.txt)"
else
    set -- $target
    run tab "{\"name\":\"tab\",\"steps\":[{\"at\":0.0,\"action\":\"click\",\"x\":$1,\"y\":$2},{\"at\":0.8,\"action\":\"end\"}]}" --owner-pid "$lilt_pid"
    "$lilt" state > "$out/state-tab.json"
    page=$(field "$out/state-tab.json" page)
    [ "$page" = "activity(ext:cli/build)" ]; check "page-button-opens-its-page" $? "clicked at $1,$2; page=$page"
fi

# 6. Reopening soon after returns to the page it closed on.
run close '{"name":"close","steps":[{"at":0.0,"action":"glide","x":735,"y":600,"duration":0.15},{"at":1.4,"action":"end"}]}'
"$lilt" close > /dev/null 2>&1
sleep 0.6
run reopen '{"name":"reopen","steps":[{"at":0.0,"action":"click","x":735,"y":14},{"at":1.0,"action":"end"}]}' --owner-pid "$lilt_pid"
"$lilt" state > "$out/state-reopen.json"
page=$(field "$out/state-reopen.json" page)
[ "$page" = "activity(ext:cli/build)" ]; check "reopens-on-the-last-page" $? "page=$page"
run away3 '{"name":"away3","steps":[{"at":0.0,"action":"glide","x":735,"y":600,"duration":0.15},{"at":1.4,"action":"end"}]}'

[ "$failed" = 0 ] && finish "VERIFIED" 0
finish "NOT VERIFIED" 1
