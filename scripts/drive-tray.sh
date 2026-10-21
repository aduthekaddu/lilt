#!/bin/sh
# Drive the shake-summoned tray and the early drop zone with real drag sessions from the drag
# fixture, and report each check. Needs the Accessibility and Screen Recording grants and
# LiltDebugInterface on. Every file it drags lives in /tmp.
# Exits 0 when every check passed, 1 when one failed (listed in status.txt), 3 when it could not run.
# usage: scripts/drive-tray.sh <Lilt.app> <out-dir>
set -u
[ $# -eq 2 ] || { echo "usage: scripts/drive-tray.sh <Lilt.app> <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
app=$1
mkdir -p "$2"
out=$(CDPATH='' cd -- "$2" && pwd)
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$app/Contents/Helpers/lilt"
source_proc="LiltDragSource.app/Contents/MacOS/fixture"
rm -f "$out/.done" "$out/status.txt" "$out/checks.txt"

quit_source() {
    pid=$(pgrep -f "$source_proc")
    [ -n "$pid" ] && kill -TERM $pid
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$source_proc" > /dev/null || break; sleep 0.2; done
}

finish() {
    quit_source
    "$lilt" close > /dev/null 2>&1
    printf '%s\n' "$1" > "$out/status.txt"
    cat "$out/checks.txt" >> "$out/status.txt" 2> /dev/null
    touch "$out/.done"
    exit "$2"
}

failed=0
check() {
    if [ "$2" = 0 ]; then echo "PASS $1: $3" >> "$out/checks.txt"; else echo "FAIL $1: $3" >> "$out/checks.txt"; failed=1; fi
}

# Launches the drag fixture holding <file> and sets $sx $sy (handle centre) and $spid.
start_source() {
    quit_source
    rm -f /tmp/lilt-drag-handle.json
    open "$root/build/LiltDragSource.app" --args --report /tmp/lilt-drag-handle.json --file "$1"
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do [ -s /tmp/lilt-drag-handle.json ] && break; sleep 0.3; done
    sleep 0.8
    spid=$(pgrep -f "$source_proc")
    sx=$(python3 -I -c "import json; print(round(json.load(open('/tmp/lilt-drag-handle.json'))['x']))")
    sy=$(python3 -I -c "import json; print(round(json.load(open('/tmp/lilt-drag-handle.json'))['y']))")
}

shelf_has() {
    "$lilt" state > "$out/state-$2.json"
    grep -q "$1" "$out/state-$2.json"
}

"$probe" guard > "$out/guard.txt" || finish "not started: $(cat "$out/guard.txt")" 3
printf '%s\n' '{"name":"away","steps":[{"at":0.0,"action":"move","x":735,"y":600},{"at":0.2,"action":"end"}]}' > "$out/away.json"
"$probe" scenario "$out/away.json" --out "$out/away" > /dev/null 2>&1
pid=$(pgrep -x Lilt)
[ -n "$pid" ] && kill -TERM "$pid"
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Lilt > /dev/null || break; sleep 0.3; done
defaults delete dev.lilt.Lilt shelfPaths 2> /dev/null
rm -f /tmp/lilt-tray-keep.txt /tmp/lilt-tray-near.txt /tmp/lilt-tray-compress.txt /tmp/lilt-tray-compress*.zip /tmp/Archive.zip
open "$app"
sleep 3
lilt_pid=$(pgrep -x Lilt)

# 1. Shake a drag mid-screen: the tray appears at the pointer; drop on Keep puts the file on the shelf.
start_source /tmp/lilt-tray-keep.txt
cat > "$out/keep.json" <<EOF
{"name":"shake-keep","capture":{"rect":[300,250,800,500],"fps":30,"scale":0.5,"saveEvery":3,"threshold":10},
 "steps":[
  {"at":0.0,"action":"move","x":$sx,"y":$sy},
  {"at":0.3,"action":"drag","ownerPid":$spid,"path":[[$sx,$sy],[$((sx+40)),$((sy-20))],[700,520],[780,520],[680,524],[790,518],[670,522],[785,520],[700,520]],"duration":1.3},
  {"at":2.3,"action":"mark","note":"after the shake"},
  {"at":2.4,"action":"dragto","label":"Keep","labelPid":$lilt_pid,"duration":0.5},
  {"at":3.3,"action":"up"},
  {"at":5.0,"action":"end"}]}
EOF
"$probe" scenario "$out/keep.json" --out "$out/keep" > "$out/keep.log" 2>&1
"$probe" windows --owner Lilt > "$out/windows-after-keep.txt" 2>&1
shelf_has lilt-tray-keep.txt keep; check "shake-then-keep" $? "$(tail -1 "$out/keep.log")"

# 2. Drag slowly toward the notch and stop below the menu bar: the drop zone opens there and
#    the drop lands, without Mission Control.
start_source /tmp/lilt-tray-near.txt
cat > "$out/near.json" <<EOF
{"name":"near-notch","capture":{"rect":[435,0,600,300],"fps":30,"scale":1,"saveEvery":3,"threshold":10},
 "steps":[
  {"at":0.0,"action":"move","x":$sx,"y":$sy},
  {"at":0.3,"action":"drag","ownerPid":$spid,"path":[[$sx,$sy],[$((sx+30)),$((sy-30))],[620,320],[735,170],[735,110]],"duration":1.4},
  {"at":2.6,"action":"mark","note":"resting below the menu bar"},
  {"at":2.8,"action":"up"},
  {"at":4.5,"action":"end"}]}
EOF
"$probe" scenario "$out/near.json" --out "$out/near" > "$out/near.log" 2>&1
shelf_has lilt-tray-near.txt near; check "drop-zone-opens-before-the-top" $? "$(tail -1 "$out/near.log")"
"$probe" guard > "$out/guard-after.txt"
g=$?
if [ "$g" -eq 3 ]; then open -a "Mission Control"; sleep 1.2; fi
[ "$g" -eq 0 ]; check "mission-control-stays-closed" $? "$(cat "$out/guard-after.txt")"

# 3. Shake and drop on Compress: a zip appears next to the file.
start_source /tmp/lilt-tray-compress.txt
cat > "$out/compress.json" <<EOF
{"name":"shake-compress","steps":[
  {"at":0.0,"action":"move","x":$sx,"y":$sy},
  {"at":0.3,"action":"drag","ownerPid":$spid,"path":[[$sx,$sy],[$((sx+40)),$((sy-20))],[700,520],[780,520],[680,524],[790,518],[670,522],[785,520],[700,520]],"duration":1.3},
  {"at":2.4,"action":"dragto","label":"Compress","labelPid":$lilt_pid,"duration":0.5},
  {"at":3.3,"action":"up"},
  {"at":6.0,"action":"end"}]}
EOF
"$probe" scenario "$out/compress.json" --out "$out/compress" > "$out/compress.log" 2>&1
zip=$(ls /tmp/lilt-tray-compress*.zip 2> /dev/null | head -1)
[ -n "$zip" ] && unzip -l "$zip" > "$out/zip-listing.txt" 2>&1
[ -n "$zip" ]; check "shake-then-compress" $? "zip=${zip:-none}; $(tail -1 "$out/compress.log")"

[ "$failed" = 0 ] && finish "VERIFIED" 0
finish "NOT VERIFIED" 1
