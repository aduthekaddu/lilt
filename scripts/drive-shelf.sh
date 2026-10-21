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

"$lilt" state > "$out/state-before.json"
open "$root/build/LiltDragSource.app" --args --report /tmp/lilt-drag-handle.json --file /tmp/lilt-shelf-sample.txt
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s /tmp/lilt-drag-handle.json ] && break; sleep 0.3; done
sleep 0.8
x=$(python3 -I -c "import json; print(round(json.load(open('/tmp/lilt-drag-handle.json'))['x']))")
y=$(python3 -I -c "import json; print(round(json.load(open('/tmp/lilt-drag-handle.json'))['y']))")
cat > "$out/scenario.json" <<EOF
{"name":"shelf-drop","capture":{"rect":[235,0,1000,430],"fps":60,"scale":1,"saveEvery":4,"threshold":10},
 "steps":[
  {"at":0.0,"action":"move","x":$x,"y":$y},
  {"at":0.3,"action":"drag","path":[[$x,$y],[$((x+30)),$((y-30))],[560,180],[700,60],[735,14]],"duration":1.0},
  {"at":2.2,"action":"mark","note":"hovering with the file over the notch"},
  {"at":2.6,"action":"up","x":735,"y":14},
  {"at":5.0,"action":"glide","x":735,"y":620,"duration":0.2},
  {"at":7.5,"action":"end"}]}
EOF
"$probe" scenario "$out/scenario.json" --out "$out/run" > "$out/run.log" 2>&1
"$lilt" state > "$out/state-after.json"
pkill_target=$(pgrep -f "LiltDragSource.app/Contents/MacOS/fixture")
[ -n "$pkill_target" ] && kill -TERM "$pkill_target"
touch "$out/.done"
