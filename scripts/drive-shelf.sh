#!/bin/sh
# Drag a real file from a fixture window onto the notch and record what Lilt does.
# Needs a shell with the Accessibility (post event) and Screen Recording grants.
# usage: scripts/drive-shelf.sh <out-dir>
set -u
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
out=$1
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$root/build/Lilt.app/Contents/Helpers/lilt"
mkdir -p "$out"
rm -f "$out/.done" /tmp/lilt-drag-handle.json
if ! "$probe" guard > "$out/guard-before.txt"; then
    touch "$out/.done"
    exit 3
fi

"$lilt" state > "$out/state-before.json"
open "$root/build/LiltDragSource.app" --args --report /tmp/lilt-drag-handle.json --file /tmp/lilt-shelf-sample.txt
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s /tmp/lilt-drag-handle.json ] && break; sleep 0.3; done
sleep 0.8
x=$(python3 -I -c "import json; print(round(json.load(open('/tmp/lilt-drag-handle.json'))['x']))")
y=$(python3 -I -c "import json; print(round(json.load(open('/tmp/lilt-drag-handle.json'))['y']))")
# The file touches the notch, which opens the drop zone, then rests inside the zone below the
# menu bar: holding a drag at the top edge for about a second opens Mission Control.
cat > "$out/scenario.json" <<EOF
{"name":"shelf-drop","capture":{"rect":[235,0,1000,430],"fps":60,"scale":1,"saveEvery":4,"threshold":10},
 "steps":[
  {"at":0.0,"action":"move","x":$x,"y":$y},
  {"at":0.3,"action":"drag","owner":"Lilt Drag Source","path":[[$x,$y],[$((x+30)),$((y-30))],[560,180],[700,60],[735,14],[735,80]],"duration":1.2},
  {"at":2.2,"action":"mark","note":"holding the file inside the drop zone"},
  {"at":2.6,"action":"up","x":735,"y":80},
  {"at":5.0,"action":"glide","x":735,"y":620,"duration":0.2},
  {"at":7.5,"action":"end"}]}
EOF
"$probe" scenario "$out/scenario.json" --out "$out/run" > "$out/run.log" 2>&1
echo "probe exit $?" >> "$out/run.log"
"$lilt" state > "$out/state-after.json"
# A drop must not leave Mission Control open. If it did, record that and close it again.
if ! "$probe" guard > "$out/guard-after.txt"; then
    open -a "Mission Control"
    sleep 1.2
    "$probe" guard >> "$out/guard-after.txt"
fi
pkill_target=$(pgrep -f "LiltDragSource.app/Contents/MacOS/fixture")
[ -n "$pkill_target" ] && kill -TERM "$pkill_target"
touch "$out/.done"
