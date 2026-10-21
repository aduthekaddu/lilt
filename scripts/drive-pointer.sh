#!/bin/sh
# Drive the island's pointer and trackpad rules on a running Lilt and report each check.
# Needs the Accessibility and Screen Recording grants and LiltDebugInterface on.
# Exits 0 when every check passed, 1 when one failed (listed in status.txt), 3 when it could not run.
# Stops only Lilt instances built in this repository or one of its worktrees; refuses to run
# while any other Lilt (for example one in /Applications) is running.
# usage: scripts/drive-pointer.sh <Lilt.app> <out-dir>
set -u
[ $# -eq 2 ] || { echo "usage: scripts/drive-pointer.sh <Lilt.app> <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
[ -x "$1/Contents/MacOS/Lilt" ] || { echo "not a Lilt app: $1" >&2; exit 2; }
app=$(CDPATH='' cd -- "$1" && pwd)
mkdir -p "$2"
out=$(CDPATH='' cd -- "$2" && pwd)
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$app/Contents/Helpers/lilt"
player="$root/build/LiltTestPlayer.app"
rm -f "$out/.done" "$out/status.txt" "$out/checks.txt"

finish() {
    "$probe" notify dev.lilt.testplayer.command quit > /dev/null 2>&1
    "$lilt" activity end build > /dev/null 2>&1
    "$lilt" activity end deploy > /dev/null 2>&1
    "$lilt" close > /dev/null 2>&1
    printf '%s\n' "$1" > "$out/status.txt"
    cat "$out/checks.txt" >> "$out/status.txt" 2> /dev/null
    touch "$out/.done"
    exit "$2"
}

# get <state file> <key path, parts separated by "/"> [default]
get() {
    python3 -I - "$1" "$2" "${3:-}" 2>/dev/null <<'PY'
import json, sys
value = json.load(open(sys.argv[1]))
for part in sys.argv[2].split("/"):
    value = value.get(part) if isinstance(value, dict) else None
print(sys.argv[3] if value is None else value)
PY
}

# delta <before file> <after file> <key path>: how much a counter grew over the interval.
delta() {
    echo $(( $(get "$2" "$3" 0) - $(get "$1" "$3" 0) ))
}

# state <name>: a fresh debug state in state-<name>.json.
state() {
    "$lilt" state > "$out/state-$1.json" 2> "$out/state-$1.err" || finish "could not read the debug state ($1): $(cat "$out/state-$1.err")" 3
}

# setup <what> <command...>: a setup step that must succeed.
setup() {
    what=$1; shift
    "$@" > "$out/setup.log" 2>&1 || finish "setup failed: $what: $(cat "$out/setup.log")" 3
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

# --- Which Lilt processes may be stopped ---------------------------------------------------
worktrees=$(git -C "$root" worktree list --porcelain 2> /dev/null | sed -n 's/^worktree //p')
[ -n "$worktrees" ] || worktrees=$root

# ours <executable>: true when it lives in <a worktree of this repository>/build/Lilt.app/.
ours() {
    [ -n "$1" ] || return 1
    printf '%s\n' "$worktrees" | {
        while IFS= read -r tree; do
            case "$1" in "$tree"/build/Lilt.app/*) exit 0 ;; esac
        done
        exit 1
    }
}

lilt_pids() { pgrep -x Lilt; }
exe_of() { ps -p "$1" -o comm= 2> /dev/null; }

for pid in $(lilt_pids); do
    exe=$(exe_of "$pid")
    ours "$exe" || finish "refusing to start: another Lilt is running (pid $pid, $exe). Quit it first; this drive only stops builds from this repository." 3
done

"$probe" guard > "$out/guard.txt" || finish "not started: $(cat "$out/guard.txt")" 3
run away '{"name":"away","steps":[{"at":0.0,"action":"move","x":735,"y":600},{"at":0.2,"action":"end"}]}'
for pid in $(lilt_pids); do
    # Checked again: one could have started since.
    ours "$(exe_of "$pid")" || finish "refusing to stop pid $pid: not a build from this repository" 3
    kill -TERM "$pid"
done
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -z "$(lilt_pids)" ] && break; sleep 0.3; done
[ -z "$(lilt_pids)" ] || finish "a previous Lilt did not quit" 3

# --- Setup ---------------------------------------------------------------------------------
setup "open $app" open "$app"
lilt_pid=
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    for pid in $(lilt_pids); do [ "$(exe_of "$pid")" = "$app/Contents/MacOS/Lilt" ] && lilt_pid=$pid; done
    [ -n "$lilt_pid" ] && break
    sleep 0.25
done
[ -n "$lilt_pid" ] || finish "setup failed: $app did not start" 3
sleep 2.5
state launch
[ "$(get "$out/state-launch.json" pid)" = "$lilt_pid" ] || finish "setup failed: the debug state belongs to another process" 3

[ -d "$player" ] || finish "setup failed: no test player at $player (build it first)" 3
"$probe" notify dev.lilt.testplayer.command quit > /dev/null 2>&1
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do pgrep -f LiltTestPlayer.app/Contents/MacOS > /dev/null || break; sleep 0.25; done
setup "open the test player" open -g "$player" --args --silent --gap 0.3
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do pgrep -f LiltTestPlayer.app/Contents/MacOS > /dev/null && break; sleep 0.25; done
pgrep -f LiltTestPlayer.app/Contents/MacOS > /dev/null || finish "setup failed: the test player did not start" 3
sleep 4
setup "start the build activity" "$lilt" activity start build --title "Building Lilt" --progress 0.4 --priority ambient --quiet
setup "start the deploy activity" "$lilt" activity start deploy --title "Deploying" --symbol paperplane.fill --priority ambient --quiet
setup "close the island" "$lilt" close
sleep 0.8
state setup
python3 -I - "$out/state-setup.json" <<'PY' || finish "setup failed: expected now playing, build and deploy activities (see state-setup.json)" 3
import json, sys
state = json.load(open(sys.argv[1]))
ids = {a["id"] for a in state.get("activities", [])}
templates = {a["template"] for a in state.get("activities", [])}
sys.exit(0 if {"ext:cli/build", "ext:cli/deploy"} <= ids and "nowPlaying" in templates and not state.get("expanded") else 1)
PY

# --- 1. A peek grows under a still pointer: it must never open the island ------------------
state growth-before
run growth-peek '{"name":"growth-peek","steps":[{"at":0.0,"action":"move","x":735,"y":58},{"at":1.0,"action":"notify","command":"dev.lilt.testplayer.command","note":"next"},{"at":1.5,"action":"end"}]}'
state growth-peek
p=$(get "$out/state-growth-peek.json" presentation)
if [ "$p" != peek ]; then
    check "peek-under-still-pointer" 1 "precondition failed: no peek appeared (presentation=$p), so growth was not tested"
else
    run growth-hold '{"name":"growth-hold","steps":[{"at":0.0,"action":"mark","note":"pointer still"},{"at":1.2,"action":"end"}]}'
    state growth-after
    pointer=$(get "$out/state-growth-peek.json" pointer)
    [ "$pointer" = inside ]; check "growth-records-the-pointer" $? "pointer=$pointer while the peek covered it"
    opened=$(delta "$out/state-growth-before.json" "$out/state-growth-after.json" expansions)
    rested=$(delta "$out/state-growth-before.json" "$out/state-growth-after.json" eventCounts/pointerRested)
    [ "$opened" = 0 ] && [ "$rested" = 0 ]; check "peek-under-still-pointer" $? "expansions +$opened, rests +$rested over the interval"
fi
run away2 '{"name":"away2","steps":[{"at":0.0,"action":"glide","x":735,"y":600,"duration":0.15},{"at":3.2,"action":"end"}]}'

# --- 2. Quick flicks through the notch must not open it at any point -----------------------
state flicks-before
run flicks '{"name":"flicks","steps":[{"at":0.0,"action":"move","x":735,"y":300},{"at":0.3,"action":"glide","x":735,"y":4,"duration":0.07},{"at":0.4,"action":"glide","x":735,"y":300,"duration":0.07},{"at":0.9,"action":"glide","x":700,"y":4,"duration":0.07},{"at":1.0,"action":"glide","x":700,"y":280,"duration":0.07},{"at":1.5,"action":"glide","x":770,"y":6,"duration":0.08},{"at":1.62,"action":"glide","x":770,"y":300,"duration":0.08},{"at":2.6,"action":"end"}]}'
state flicks-after
entered=$(delta "$out/state-flicks-before.json" "$out/state-flicks-after.json" eventCounts/pointerEntered)
opened=$(delta "$out/state-flicks-before.json" "$out/state-flicks-after.json" expansions)
rested=$(delta "$out/state-flicks-before.json" "$out/state-flicks-after.json" eventCounts/pointerRested)
if [ "$entered" -lt 1 ]; then
    check "flicks-through-the-notch" 1 "precondition failed: the flicks never reached the island (entries +$entered)"
else
    [ "$opened" = 0 ] && [ "$rested" = 0 ]; check "flicks-through-the-notch" $? "entries +$entered, expansions +$opened, rests +$rested"
fi

# --- 3. Moving in and resting opens it (mouse-moved events reach the panel) ----------------
state rest-before
run rest '{"name":"rest","steps":[{"at":0.0,"action":"move","x":735,"y":300},{"at":0.2,"action":"glide","x":735,"y":16,"duration":0.5},{"at":1.9,"action":"end"}]}'
state rest
p=$(get "$out/state-rest.json" presentation)
origin=$(get "$out/state-rest.json" origin)
opened=$(delta "$out/state-rest-before.json" "$out/state-rest.json" expansions)
[ "$p" = expanded ] && [ "$origin" = hover ] && [ "$opened" = 1 ]; check "move-in-and-rest-opens" $? "presentation=$p origin=$origin expansions +$opened"

# --- 4. Swipes: a vertical swipe down opens the closed island (positive control) -----------
setup "close the island" "$lilt" close
sleep 0.6
state swipe-down-before
swiped=1
if [ "$(get "$out/state-swipe-down-before.json" expanded)" != False ]; then
    check "swipe-down-opens" 1 "precondition failed: the island did not close before the swipe"
else
    # Synthetic scroll direction depends on the scrolling setting; try the other sign if needed.
    for dy in -90 90; do
        run "swipe-down$dy" "{\"name\":\"swipe-down\",\"steps\":[{\"at\":0.0,\"action\":\"swipe\",\"dx\":0,\"dy\":$dy,\"duration\":0.2},{\"at\":0.6,\"action\":\"end\"}]}"
        state swipe-down
        downs=$(delta "$out/state-swipe-down-before.json" "$out/state-swipe-down.json" eventCounts/swipe.down)
        [ "$downs" -ge 1 ] && break
    done
    origin=$(get "$out/state-swipe-down.json" origin)
    [ "$downs" -ge 1 ] && [ "$origin" = swipe ]; swiped=$?
    check "swipe-down-opens" "$swiped" "swipe.down +$downs (dy=$dy), origin=$origin"
fi

# --- 5. A two-finger horizontal swipe over the open island changes nothing -----------------
if [ "$swiped" != 0 ]; then
    check "horizontal-swipe-keeps-the-page" 1 "not judged: the vertical control failed, so swipes may not reach the island"
else
    state swipe-before
    before=$(get "$out/state-swipe-before.json" page closed)
    run swipe '{"name":"swipe","steps":[{"at":0.0,"action":"swipe","dx":-90,"dy":0,"duration":0.25},{"at":0.9,"action":"end"}]}'
    state swipe
    after=$(get "$out/state-swipe.json" page closed)
    selects=$(delta "$out/state-swipe-before.json" "$out/state-swipe.json" eventCounts/selectPage)
    sideways=$(( $(delta "$out/state-swipe-before.json" "$out/state-swipe.json" eventCounts/swipe.left) + $(delta "$out/state-swipe-before.json" "$out/state-swipe.json" eventCounts/swipe.right) ))
    [ "$before" = "$after" ] && [ "$selects" = 0 ] && [ "$sideways" = 0 ]
    check "horizontal-swipe-keeps-the-page" $? "before=$before after=$after selectPage +$selects sideways swipes +$sideways"
fi

# --- 6. A page button opens its page ------------------------------------------------------
"$probe" ax --pid "$lilt_pid" --match "Building Lilt" > "$out/ax-building.txt" 2>&1
target=$(awk -F'\t' '$1 == "AXButton" { split($3, f, " "); printf "%d %d", f[1] + f[3] / 2, f[2] + f[4] / 2; exit }' "$out/ax-building.txt")
if [ -z "$target" ]; then
    check "page-button-opens-its-page" 1 "no page button labelled 'Building Lilt' (see ax-building.txt)"
else
    set -- $target
    run tab "{\"name\":\"tab\",\"steps\":[{\"at\":0.0,\"action\":\"click\",\"x\":$1,\"y\":$2},{\"at\":0.8,\"action\":\"end\"}]}" --owner-pid "$lilt_pid"
    state tab
    page=$(get "$out/state-tab.json" page closed)
    [ "$page" = "activity(ext:cli/build)" ]; check "page-button-opens-its-page" $? "clicked at $1,$2; page=$page"
fi

# --- 7. Reopening soon after returns to the page it closed on ------------------------------
run close '{"name":"close","steps":[{"at":0.0,"action":"glide","x":735,"y":600,"duration":0.15},{"at":1.4,"action":"end"}]}'
setup "close the island" "$lilt" close
sleep 0.6
run reopen '{"name":"reopen","steps":[{"at":0.0,"action":"click","x":735,"y":14},{"at":1.0,"action":"end"}]}' --owner-pid "$lilt_pid"
state reopen
page=$(get "$out/state-reopen.json" page closed)
[ "$page" = "activity(ext:cli/build)" ]; check "reopens-on-the-last-page" $? "page=$page"
run away3 '{"name":"away3","steps":[{"at":0.0,"action":"glide","x":735,"y":600,"duration":0.15},{"at":1.4,"action":"end"}]}'

[ "$failed" = 0 ] && finish "VERIFIED" 0
finish "NOT VERIFIED" 1
