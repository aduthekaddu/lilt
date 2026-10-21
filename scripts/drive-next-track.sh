#!/bin/sh
# Open the island on Now Playing next to another activity, click the next-track button, and
# record which page the island shows afterwards. The test player leaves a gap between tracks,
# the way real players do. Needs the Accessibility and Screen Recording grants and
# LiltDebugInterface on. Exits 0 when the island stayed on Now Playing.
# usage: scripts/drive-next-track.sh <Lilt.app> <out-dir>
set -u
[ $# -eq 2 ] || { echo "usage: scripts/drive-next-track.sh <Lilt.app> <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
app=$1
out=$2
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$app/Contents/Helpers/lilt"
mkdir -p "$out"
rm -f "$out/.done" "$out/status.txt"

finish() {
    "$probe" notify dev.lilt.testplayer.command quit
    "$lilt" activity end build > /dev/null 2>&1
    echo "$1" > "$out/status.txt"
    touch "$out/.done"
    exit "$2"
}

"$probe" guard > "$out/guard.txt" || finish "not started: $(cat "$out/guard.txt")" 3
pid=$(pgrep -x Lilt)
[ -n "$pid" ] && kill -TERM "$pid"
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Lilt > /dev/null || break; sleep 0.3; done
open "$app"
sleep 3
open -g "$root/build/LiltTestPlayer.app" --args --silent --gap 0.5
sleep 3
"$lilt" activity start build --title "Building Lilt" --progress 0.4 --priority ambient --quiet
sleep 1
lilt_pid=$(pgrep -x Lilt)
cat > "$out/open.json" <<EOF
{"name":"open-player","steps":[
  {"at":0.0,"action":"move","x":735,"y":600},
  {"at":0.2,"action":"click","x":735,"y":14},
  {"at":1.2,"action":"end"}]}
EOF
"$probe" scenario "$out/open.json" --out "$out/open" --owner-pid "$lilt_pid" > "$out/open.log" 2>&1 || finish "open refused: $(cat "$out/open.log")" 3
"$lilt" state > "$out/state-before.json"
screencapture -x -R 500,0,470,200 "$out/player-before.png"
cat > "$out/next.json" <<EOF
{"name":"click-next","steps":[
  {"at":0.0,"action":"click","x":793,"y":149},
  {"at":2.5,"action":"end"}]}
EOF
"$probe" scenario "$out/next.json" --out "$out/next" --owner-pid "$lilt_pid" > "$out/next.log" 2>&1 || finish "next refused: $(cat "$out/next.log")" 3
"$lilt" state > "$out/state-after.json"
screencapture -x -R 500,0,470,200 "$out/player-after.png"
page=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1])).get('page','closed'))" "$out/state-after.json")
title=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1])).get('nowPlaying',{}).get('title',''))" "$out/state-after.json" 2>/dev/null)
echo "page after next: $page" > "$out/result.txt"
case $page in
    *nowplaying*) finish "VERIFIED: stayed on Now Playing ($page)" 0 ;;
    *) finish "NOT VERIFIED: moved to $page" 1 ;;
esac
