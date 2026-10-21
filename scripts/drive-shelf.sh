#!/bin/sh
# Drag a real file from a fixture window onto the notch and record what Lilt does.
# Needs a shell with the Accessibility (post event) and Screen Recording grants.
# Exits non-zero when the drag was refused, or when the drop left Mission Control open.
# Exits 3 without launching the fixture when exactly one Lilt is not running and answering
# `lilt state`, so a file is never dragged into another app. The drop is owned by that Lilt
# (--owner-pid); the drag fixture is launched and stopped by its pid with `lilt-probe launch`.
# usage: scripts/drive-shelf.sh <out-dir>
set -u
[ $# -eq 1 ] || { echo "usage: scripts/drive-shelf.sh <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# Apps opened through Launch Services start in /, so the output folder must be absolute.
mkdir -p "$1" && out=$(CDPATH='' cd -- "$1" && pwd) || { echo "cannot create $1" >&2; exit 2; }
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$root/build/Lilt.app/Contents/Helpers/lilt"
rm -f "$out/.done" "$out/status.txt" /tmp/lilt-drag-handle.json

finish() {
    echo "$1" > "$out/status.txt"
    touch "$out/.done"
    exit "$2"
}

"$probe" guard > "$out/guard-before.txt" || finish "not started: $(cat "$out/guard-before.txt")" 3

# Exactly one Lilt must be running and answering, and the state's pid must be that process.
lilt_pid=$(pgrep -x Lilt)
lilt_count=$(pgrep -x Lilt | wc -l | tr -d ' ')
if [ "$lilt_count" != 1 ] || ! "$lilt" state > "$out/state-before.json" 2> "$out/state-before.err" ||
    ! python3 -I -c "import json, sys; sys.exit(0 if json.load(open(sys.argv[1])).get('pid') == int(sys.argv[2]) else 1)" \
        "$out/state-before.json" "$lilt_pid" 2> /dev/null; then
    finish "not started: Lilt is not running or not answering" 3
fi

# Launch the fixture; `lilt-probe launch` prints "<pid> <start>" as soon as the instance exists.
launch_file="$out/launch-source.txt"
"$probe" launch "$root/build/LiltDragSource.app" -- --report /tmp/lilt-drag-handle.json --file /tmp/lilt-shelf-sample.txt \
    > "$launch_file" 2> "$out/launch-source.err"
launch_status=$?
source_pid=$(head -n 1 "$launch_file" 2> /dev/null | cut -d ' ' -f 1)
source_start=$(head -n 1 "$launch_file" 2> /dev/null | cut -s -d ' ' -f 2)
case "$source_pid" in '' | *[!0-9]*) source_pid= ;; esac

# Stops the fixture only while its pid still has the start time it was launched with.
stop_source() {
    [ -n "$source_pid" ] || return 0
    now=$("$probe" identity "$source_pid" 2> /dev/null)
    [ -n "$now" ] && [ "${now%% *}" = "$source_start" ] && kill -TERM "$source_pid" 2> /dev/null
    return 0
}

if [ "$launch_status" -ne 0 ] || [ -z "$source_pid" ]; then
    stop_source
    finish "not started: could not launch the drag fixture (status $launch_status): $(cat "$out/launch-source.err")" 3
fi
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s /tmp/lilt-drag-handle.json ] && break; sleep 0.3; done
sleep 0.8
x=$(python3 -I -c "import json; print(round(json.load(open('/tmp/lilt-drag-handle.json'))['x']))")
y=$(python3 -I -c "import json; print(round(json.load(open('/tmp/lilt-drag-handle.json'))['y']))")
# The file touches the notch, which opens the drop zone, then rests inside the zone below the
# menu bar: holding a drag at the top edge opens Mission Control.
cat > "$out/scenario.json" <<EOF
{"name":"shelf-drop","capture":{"rect":[235,0,1000,430],"fps":60,"scale":1,"saveEvery":4,"threshold":10},
 "steps":[
  {"at":0.0,"action":"move","x":$x,"y":$y},
  {"at":0.3,"action":"drag","ownerPid":$source_pid,"path":[[$x,$y],[$((x+30)),$((y-30))],[560,180],[700,60],[735,14],[735,80]],"duration":1.2},
  {"at":2.2,"action":"mark","note":"holding the file inside the drop zone"},
  {"at":2.6,"action":"up","x":735,"y":80},
  {"at":5.0,"action":"glide","x":735,"y":620,"duration":0.2},
  {"at":7.5,"action":"end"}]}
EOF
"$probe" scenario "$out/scenario.json" --out "$out/run" --owner-pid "$lilt_pid" > "$out/run.log" 2>&1
drag_status=$?
"$lilt" state > "$out/state-after.json"
stop_source

# A drop must not leave Mission Control open. Close it only when the guard says it is open.
"$probe" guard > "$out/guard-after.txt"
guard_status=$?
if [ "$guard_status" -eq 3 ]; then
    open -a "Mission Control"
    sleep 1.2
    "$probe" guard >> "$out/guard-after.txt"
    finish "the drop left Mission Control open (closed it again)" 4
fi
[ "$drag_status" -eq 0 ] || finish "drag refused or failed (status $drag_status): $(cat "$out/run.log")" 3
[ "$guard_status" -eq 0 ] || finish "could not check Mission Control after the drop: $(cat "$out/guard-after.txt")" 4
finish ok 0
