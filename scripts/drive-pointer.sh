#!/bin/sh
# Drive the island's pointer and trackpad rules on a Lilt this script starts, and report each check.
# Needs the Accessibility and Screen Recording grants and LiltDebugInterface on.
# Exits 0 when every check passed, 1 when one failed (listed in status.txt), 3 when it could not run.
# Refuses to run, touching nothing, while any Lilt or LiltTestPlayer is running. It starts Lilt
# and the test player with `lilt-probe launch`, addresses every command to their pids, and quits
# only what it started (by pid), so the machine is left as it was found, with no Lilt running.
# A run whose checks passed but whose processes could not be quit reports CLEANUP FAILED, exit 1.
# A base build hears every command whatever its pid, so before each one the drive checks that
# the only Lilt running is its own; a Lilt started in the instant between that check and the
# command could still hear it. An interrupt (INT, TERM, HUP) still cleans up, then exits 128+signal.
# `lilt-probe launch` prints "<pid> <start>" as soon as the instance exists, into launch-*.txt in
# the out-dir, with the kernel's start time for that pid. The drive adopts a process only when
# `lilt-probe identity` reports that same start time and an executable inside the launched app,
# so a pid reused before adoption is never adopted; cleanup recovers a pid or identity a signal
# kept it from recording. A launched process is signalled only while its pid, start time and
# executable still match; a pid that now belongs to something else counts as already stopped.
# A locked screen is not a failed check: the drive refuses to start while the screen is locked
# and stops with "could not run: the screen is locked" if it locks during the run.
# usage: scripts/drive-pointer.sh <Lilt.app> <out-dir>
set -u
[ $# -eq 2 ] || { echo "usage: scripts/drive-pointer.sh <Lilt.app> <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
[ -x "$1/Contents/MacOS/Lilt" ] || { echo "not a Lilt app: $1" >&2; exit 2; }
app=$(CDPATH='' cd -- "$1" && pwd -P)
mkdir -p "$2"
out=$(CDPATH='' cd -- "$2" && pwd)
probe="$root/tools/probe/.build/release/lilt-probe"
# The drive's own CLI, which knows --pid, so a base build without it can still be driven.
cli="$root/build/Lilt.app/Contents/Helpers/lilt"
player="$root/build/LiltTestPlayer.app"
rm -f "$out/.done" "$out/status.txt" "$out/checks.txt" "$out/cleanup.txt" \
    "$out/launch-lilt.txt" "$out/launch-lilt.err" "$out/launch-player.txt" "$out/launch-player.err"

# What this run started; cleanup acts on these and nothing else.
lilt_pid=
player_pid=
# "<start> <executable>" of each, as `lilt-probe identity` prints it, recorded with its pid.
lilt_id=
player_id=
created=
cleanup_failed=0
cleaned=0
cleaning=0

# Only to detect other instances; the run's own pids come from `lilt-probe launch`.
lilt_pids() { pgrep -x Lilt; }
player_pids() { pgrep -f LiltTestPlayer.app/Contents/MacOS; }

# identity <pid>: "<start> <executable>" from the kernel, or nothing when there is no such process.
identity() { "$probe" identity "$1" 2> /dev/null; }

# adopt <pid> <announced start> <executable prefix>: the identity of the process this run
# launched, or nothing when the pid now has another start time (it was reused) or runs another
# executable.
adopt() {
    [ -n "$1" ] && [ -n "$2" ] || return 0
    id=$(identity "$1")
    [ "${id%% *}" = "$2" ] || return 0
    case "${id#* }" in "$3"*) printf '%s\n' "$id" ;; esac
}

# owned <pid> <identity>: the pid is still the process recorded with that identity.
owned() { [ -n "$1" ] && [ -n "$2" ] && [ "$(identity "$1")" = "$2" ]; }

# launched_pid <file> / launched_start <file>: the fields of the first line `lilt-probe launch` printed.
launched_pid() {
    value=$(head -n 1 "$1" 2> /dev/null | cut -d ' ' -f 1)
    case "$value" in '' | *[!0-9]*) return 1 ;; esac
    printf '%s\n' "$value"
}
launched_start() { head -n 1 "$1" 2> /dev/null | cut -s -d ' ' -f 2; }

# locked: the probe's guard reports a locked screen.
locked() {
    "$probe" guard > /dev/null 2>&1
    [ $? = 5 ]
}

lilt_exe="$app/Contents/MacOS/"
player_exe="$player/Contents/MacOS/"

# lilt <command...>: the drive's CLI, addressed to the Lilt this run launched. A base build
# ignores the pid, so the command goes out only while the one running Lilt is the run's own;
# otherwise nothing is sent and the run stops (during cleanup, the command is just skipped).
lilt() {
    running=$(lilt_pids | tr '\n' ' ' | sed 's/ $//')
    if [ "$running" != "$lilt_pid" ]; then
        [ "$cleaning" = 1 ] && return 1
        if [ -z "$running" ]; then
            finish "stopped: the run's Lilt (pid $lilt_pid) is no longer running" 3
        fi
        finish "stopped: another Lilt started during the run (running: $running; the run's: $lilt_pid)" 3
    fi
    "$cli" --pid "$lilt_pid" "$@"
}

# stop <pid> <identity> <what>: SIGTERM and up to 3 s; then SIGKILL and up to 2 s. Each signal
# goes only to the recorded process: once the pid stops matching its identity, the run's
# process has exited. Needing SIGKILL, or a process that survives it, fails the run.
stop() {
    owned "$1" "$2" || return 0
    kill -TERM "$1" 2> /dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do owned "$1" "$2" || return 0; sleep 0.3; done
    owned "$1" "$2" || return 0
    cleanup_failed=1
    kill -KILL "$1" 2> /dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        owned "$1" "$2" || { echo "cleanup: $3 (pid $1) ignored SIGTERM for 3 s and needed SIGKILL" >> "$out/cleanup.txt"; return 0; }
        sleep 0.2
    done
    echo "cleanup: $3 (pid $1) still exists after SIGKILL" >> "$out/cleanup.txt"
}

# recover: a pid, or an identity for a known pid, that a launch printed before a signal kept
# the drive from recording it.
recover() {
    [ -n "$player_pid" ] || player_pid=$(launched_pid "$out/launch-player.txt")
    if [ -n "$player_pid" ] && [ -z "$player_id" ]; then
        player_id=$(adopt "$player_pid" "$(launched_start "$out/launch-player.txt")" "$player_exe")
    fi
    [ -n "$lilt_pid" ] || lilt_pid=$(launched_pid "$out/launch-lilt.txt")
    if [ -n "$lilt_pid" ] && [ -z "$lilt_id" ]; then
        lilt_id=$(adopt "$lilt_pid" "$(launched_start "$out/launch-lilt.txt")" "$lilt_exe")
    fi
}

# A base build ignores the pid in a command, so commands go out only while the one running
# Lilt is the one this run started.
cleanup() {
    [ "$cleaned" = 1 ] && return 0
    cleaned=1
    cleaning=1
    # Cleanup runs to the end once started; a second signal must not cut it short.
    trap '' INT TERM HUP
    recover
    [ -n "$player_pid" ] && stop "$player_pid" "$player_id" "the test player"
    if [ -n "$lilt_pid" ]; then
        if owned "$lilt_pid" "$lilt_id" && [ "$(lilt_pids)" = "$lilt_pid" ]; then
            for id in $created; do lilt activity end "$id" > /dev/null 2>&1; done
            lilt close > /dev/null 2>&1
        elif [ -n "$(lilt_pids)" ]; then
            echo "cleanup: skipped ending activities: another Lilt is running ($(lilt_pids | tr '\n' ' '))" >> "$out/cleanup.txt"
        fi
        stop "$lilt_pid" "$lilt_id" "Lilt"
    fi
}

write_status() {
    printf '%s\n' "$1" > "$out/status.txt"
    cat "$out/checks.txt" >> "$out/status.txt" 2> /dev/null
    cat "$out/cleanup.txt" >> "$out/status.txt" 2> /dev/null
    touch "$out/.done"
}

finish() {
    cleanup
    if [ "$cleanup_failed" = 1 ]; then
        write_status "CLEANUP FAILED
$1"
        [ "$2" = 0 ] && exit 1
        exit "$2"
    fi
    write_status "$1"
    exit "$2"
}

# interrupted <exit status>: a signal arrived; clean up as usual and say so.
interrupted() {
    finish "interrupted" "$1"
}
trap 'interrupted 130' INT
trap 'interrupted 143' TERM
trap 'interrupted 129' HUP

# refuse <reason>: nothing was started, so nothing is sent, signalled or cleaned up.
refuse() {
    write_status "refused: $1"
    exit 3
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
    lilt state > "$out/state-$1.json" 2> "$out/state-$1.err" || finish "could not read the debug state ($1): $(cat "$out/state-$1.err")" 3
}

# setup <what> <command...>: a setup step that must succeed.
setup() {
    what=$1; shift
    "$@" > "$out/setup.log" 2>&1 || finish "setup failed: $what: $(cat "$out/setup.log")" 3
}

failed=0
check() {
    # check <name> <ok:0|1> <detail>
    if [ "$2" = 0 ]; then echo "PASS $1: $3" >> "$out/checks.txt"; return; fi
    # A check that failed because the screen locked says nothing about the island.
    locked && finish "could not run: the screen is locked" 3
    echo "FAIL $1: $3" >> "$out/checks.txt"
    failed=1
}

run() {
    # run <name> <json> [extra probe args]
    name=$1; shift
    printf '%s\n' "$1" > "$out/$name.json"; shift
    "$probe" scenario "$out/$name.json" --out "$out/$name" "$@" > "$out/$name.log" 2>&1 && return
    locked && finish "could not run: the screen is locked" 3
    finish "could not run $name: $(cat "$out/$name.log")" 3
}

# --- Preconditions: nothing of ours may be running ----------------------------------------
running=$(lilt_pids | tr '\n' ' ')
[ -z "$running" ] || refuse "Lilt is already running (pid $running). Quit it first; this drive only quits what it starts."
running=$(player_pids | tr '\n' ' ')
[ -z "$running" ] || refuse "LiltTestPlayer is already running (pid $running). Quit it first; this drive only quits what it starts."
[ -d "$player" ] || refuse "no test player at $player (build it first)"
[ -x "$cli" ] || refuse "no lilt command at $cli (build the app in this checkout first)"
# `help` posts nothing; a CLI without --pid rejects the option.
"$cli" --pid 1 help > /dev/null 2>&1 || refuse "$cli does not support --pid (rebuild the app in this checkout)"
[ -x "$probe" ] || refuse "no probe at $probe (build it with swift build -c release in tools/probe)"
"$probe" guard > "$out/guard.txt"
case $? in
    0) ;;
    5) refuse "the screen is locked" ;;
    *) refuse "$(cat "$out/guard.txt")" ;;
esac
run away '{"name":"away","steps":[{"at":0.0,"action":"move","x":735,"y":600},{"at":0.2,"action":"end"}]}'

# --- Setup ---------------------------------------------------------------------------------
# Each launch prints "<pid> <start>" into launch-*.txt as soon as the instance exists; the drive
# adopts it only if its identity matches. A failed launch has already terminated its instance.
"$probe" launch "$app" > "$out/launch-lilt.txt" 2> "$out/launch-lilt.err"
status=$?
# Both into locals, then assigned in one command, so a signal sees both or neither.
new_pid=$(launched_pid "$out/launch-lilt.txt")
new_id=$(adopt "$new_pid" "$(launched_start "$out/launch-lilt.txt")" "$lilt_exe")
lilt_pid=$new_pid lilt_id=$new_id
[ "$status" = 0 ] && [ -n "$lilt_id" ] || finish "setup failed: could not launch $app (status $status): $(cat "$out/launch-lilt.err")" 3
[ "$(lilt_pids)" = "$lilt_pid" ] || finish "setup failed: another Lilt started alongside this run's" 3
sleep 2.5
state launch
[ "$(get "$out/state-launch.json" pid)" = "$lilt_pid" ] || finish "setup failed: the debug state belongs to another process" 3

# --- 0. With nothing on the island, a pointer that clicks it and then jumps out closes it ---
# A pen or screen sharing: no moves between. Before the player starts, as it never failed with music on.
run click '{"name":"click","steps":[{"at":0.0,"action":"glide","x":720,"y":17,"duration":0.15},{"at":0.35,"action":"click","x":720,"y":17},{"at":1.2,"action":"end"}]}' --owner-pid "$lilt_pid"
state click
run jump '{"name":"jump","steps":[{"at":0.0,"action":"move","x":735,"y":600},{"at":1.4,"action":"end"}]}'
state jump
before=$(get "$out/state-click.json" presentation)
p=$(get "$out/state-jump.json" presentation)
[ "$before" = expanded ] && [ "$p" != expanded ]; check "jump-out-closes" $? "presentation=$p, $before before the jump"

"$probe" launch "$player" --background -- --silent --gap 0.3 > "$out/launch-player.txt" 2> "$out/launch-player.err"
status=$?
new_pid=$(launched_pid "$out/launch-player.txt")
new_id=$(adopt "$new_pid" "$(launched_start "$out/launch-player.txt")" "$player_exe")
player_pid=$new_pid player_id=$new_id
[ "$status" = 0 ] && [ -n "$player_id" ] || finish "setup failed: could not launch $player (status $status): $(cat "$out/launch-player.err")" 3
[ "$(player_pids)" = "$player_pid" ] || finish "setup failed: another test player started alongside this run's" 3
sleep 4
setup "start the build activity" lilt activity start build --title "Building Lilt" --progress 0.4 --priority ambient --quiet
created="$created build"
setup "start the deploy activity" lilt activity start deploy --title "Deploying" --symbol paperplane.fill --priority ambient --quiet
created="$created deploy"
setup "close the island" lilt close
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
run growth-peek "{\"name\":\"growth-peek\",\"steps\":[{\"at\":0.0,\"action\":\"move\",\"x\":735,\"y\":58},{\"at\":1.0,\"action\":\"notify\",\"command\":\"dev.lilt.testplayer.command\",\"note\":\"next\",\"pid\":$player_pid},{\"at\":1.5,\"action\":\"end\"}]}"
# The player clears its Now Playing info for its --gap after `next`, so the peek comes about
# 0.84 s later, after the scenario has ended. Poll for it for up to 3 s without touching the
# pointer, which stays where the scenario left it; state-growth-peek.json is the state that
# showed the peek, or the last one read.
poll_end=$(python3 -I -c 'import time; print(time.monotonic() + 3)')
while :; do
    state growth-peek
    p=$(get "$out/state-growth-peek.json" presentation)
    [ "$p" = peek ] && break
    python3 -I -c 'import sys, time; sys.exit(0 if time.monotonic() < float(sys.argv[1]) else 1)' "$poll_end" || break
    sleep 0.1
done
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
setup "close the island" lilt close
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

# --- 5. A two-finger sideways swipe over the open island turns one page, and one back -------
if [ "$swiped" != 0 ]; then
    check "sideways-swipe-turns-one-page" 1 "not judged: the vertical control failed, so swipes may not reach the island"
else
    # Home, the last page, is never the one a swipe down opens while something is live, so there is a
    # page after this one. Synthetic events scroll the same way whatever the setting: dx below zero brings it.
    state swipe-before
    first=$(get "$out/state-swipe-before.json" page closed)
    run swipe '{"name":"swipe","steps":[{"at":0.0,"action":"swipe","dx":-240,"dy":0,"duration":0.4,"momentum":30},{"at":1.6,"action":"end"}]}'
    state swipe
    next=$(get "$out/state-swipe.json" page closed)
    run swipe-back '{"name":"swipe-back","steps":[{"at":0.0,"action":"swipe","dx":240,"dy":0,"duration":0.4,"momentum":30},{"at":1.6,"action":"end"}]}'
    state swipe-back
    back=$(get "$out/state-swipe-back.json" page closed)
    held=$(get "$out/state-swipe-back.json" pageSwipe/held missing)
    offset=$(get "$out/state-swipe-back.json" pageSwipe/offset missing)
    [ "$next" != closed ] && [ "$next" != "$first" ] && [ "$back" = "$first" ] && [ "$held" = False ] && [ "$offset" = 0 ]
    check "sideways-swipe-turns-one-page" $? "from $first to $next and back to $back; held=$held offset=$offset"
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
setup "close the island" lilt close
sleep 0.6
run reopen '{"name":"reopen","steps":[{"at":0.0,"action":"click","x":735,"y":14},{"at":1.0,"action":"end"}]}' --owner-pid "$lilt_pid"
state reopen
page=$(get "$out/state-reopen.json" page closed)
[ "$page" = "activity(ext:cli/build)" ]; check "reopens-on-the-last-page" $? "page=$page"
run away3 '{"name":"away3","steps":[{"at":0.0,"action":"glide","x":735,"y":600,"duration":0.15},{"at":1.4,"action":"end"}]}'

[ "$failed" = 0 ] && finish "VERIFIED" 0
finish "NOT VERIFIED" 1
