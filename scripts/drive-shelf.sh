#!/bin/sh
# Drag a real file from a fixture window onto the notch and record what Lilt does.
# Needs a shell with the Accessibility (post event) and Screen Recording grants.
# Exits non-zero when the drag was refused, or when the drop left Mission Control open.
# usage: scripts/drive-shelf.sh <out-dir>
set -u
[ $# -eq 1 ] || { echo "usage: scripts/drive-shelf.sh <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
out=$1
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$root/build/Lilt.app/Contents/Helpers/lilt"
mkdir -p "$out"
rm -f "$out/.done" "$out/status.txt" /tmp/lilt-drag-handle.json

finish() {
    echo "$1" > "$out/status.txt"
    touch "$out/.done"
    exit "$2"
}

"$probe" guard > "$out/guard-before.txt" || finish "not started: $(cat "$out/guard-before.txt")" 3

"$lilt" state > "$out/state-before.json"
open "$root/build/LiltDragSource.app" --args --report /tmp/lilt-drag-handle.json --file /tmp/lilt-shelf-sample.txt
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s /tmp/lilt-drag-handle.json ] && break; sleep 0.3; done
sleep 0.8
source_pid=$(pgrep -f "LiltDragSource.app/Contents/MacOS/fixture")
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
"$probe" scenario "$out/scenario.json" --out "$out/run" > "$out/run.log" 2>&1
drag_status=$?
"$lilt" state > "$out/state-after.json"
fixture=$(pgrep -f "LiltDragSource.app/Contents/MacOS/fixture")
[ -n "$fixture" ] && kill -TERM "$fixture"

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
