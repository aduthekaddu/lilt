#!/bin/sh
# Open the island on Now Playing next to another activity, click the next-track button, and
# check that the track changed through a gap while the island stayed on Now Playing. The test
# player leaves a gap between tracks, the way real players do, and logs what it publishes.
# Needs the Accessibility and Screen Recording grants and LiltDebugInterface on. Exits 0 when
# every check passed, 1 when one failed (each is listed in status.txt), 3 when it could not run.
# usage: scripts/drive-next-track.sh <Lilt.app> <out-dir>
set -u
[ $# -eq 2 ] || { echo "usage: scripts/drive-next-track.sh <Lilt.app> <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
app=$1
mkdir -p "$2"
# The player is started by `open`, from another directory, so its log path must be absolute.
out=$(CDPATH='' cd -- "$2" && pwd)
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$app/Contents/Helpers/lilt"
player_log="$out/player.log"
player_process="LiltTestPlayer.app/Contents/MacOS"
rm -f "$out/.done" "$out/status.txt" "$player_log"

finish() {
    "$probe" notify dev.lilt.testplayer.command quit
    "$lilt" activity end build > /dev/null 2>&1
    printf '%s\n' "$1" > "$out/status.txt"
    touch "$out/.done"
    exit "$2"
}

# Prints one field of a `lilt state` dump: page, title, playing, or activities (ids, comma-separated).
state_field() {
    python3 -I - "$1" "$2" 2>/dev/null <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
playing = state.get("nowPlaying") or {}
field = sys.argv[2]
if field == "page": print(state.get("page", "closed"))
elif field == "title": print(playing.get("title", ""))
elif field == "playing": print(json.dumps(playing.get("isPlaying")))
elif field == "activities": print(",".join(a["id"] for a in state.get("activities", [])))
PY
}

has_activity() {
    case ",$1," in *",$2,"*) return 0 ;; *) return 1 ;; esac
}

"$probe" guard > "$out/guard.txt" || finish "not started: $(cat "$out/guard.txt")" 3
pid=$(pgrep -x Lilt)
[ -n "$pid" ] && kill -TERM "$pid"
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Lilt > /dev/null || break; sleep 0.3; done
open "$app"
sleep 3

# `open` hands arguments only to a new process, so make sure no earlier player is still running.
"$probe" notify dev.lilt.testplayer.command quit
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    pgrep -f "$player_process" > /dev/null || break
    sleep 0.25
done
pgrep -f "$player_process" > /dev/null && finish "not started: an earlier test player did not quit" 3
open -g "$root/build/LiltTestPlayer.app" --args --silent --gap 0.5 --log "$player_log"
sleep 3
"$lilt" activity start build --title "Building Lilt" --progress 0.4 --priority ambient --quiet
sleep 1
lilt_pid=$(pgrep -x Lilt)
# The click below toggles the island, so start from closed: an earlier run can leave the
# pointer resting on the notch, and the freshly launched island may have opened under it.
"$lilt" close > /dev/null 2>&1
sleep 0.6
cat > "$out/open.json" <<EOF
{"name":"open-player","steps":[
  {"at":0.0,"action":"move","x":735,"y":600},
  {"at":0.2,"action":"click","x":735,"y":14},
  {"at":1.2,"action":"end"}]}
EOF
"$probe" scenario "$out/open.json" --out "$out/open" --owner-pid "$lilt_pid" > "$out/open.log" 2>&1 || finish "open refused: $(cat "$out/open.log")" 3
"$lilt" state > "$out/state-before.json"
screencapture -x -R 500,0,470,200 "$out/player-before.png"

page_before=$(state_field "$out/state-before.json" page)
activities_before=$(state_field "$out/state-before.json" activities)
title_before=$(state_field "$out/state-before.json" title)
failures=""
fail() { failures="${failures}FAILED: $1
"; }
[ "$page_before" = "activity(nowplaying)" ] || fail "before next, the page was '$page_before', not activity(nowplaying)"
has_activity "$activities_before" nowplaying || fail "before next, no nowplaying activity (activities: '$activities_before')"
has_activity "$activities_before" ext:cli/build || fail "before next, no ext:cli/build activity (activities: '$activities_before')"
[ -n "$title_before" ] || fail "before next, the debug state had no Now Playing title"
# Clicking next on the wrong page would prove nothing.
[ -z "$failures" ] || finish "NOT VERIFIED: the setup was wrong
$failures" 1

cat > "$out/next.json" <<EOF
{"name":"click-next","steps":[
  {"at":0.0,"action":"click","x":793,"y":149},
  {"at":2.5,"action":"end"}]}
EOF
"$probe" scenario "$out/next.json" --out "$out/next" --owner-pid "$lilt_pid" > "$out/next.log" 2>&1 || finish "next refused: $(cat "$out/next.log")" 3
"$lilt" state > "$out/state-after.json"
screencapture -x -R 500,0,470,200 "$out/player-after.png"

page_after=$(state_field "$out/state-after.json" page)
title_after=$(state_field "$out/state-after.json" title)
playing_after=$(state_field "$out/state-after.json" playing)
{
    echo "before: page=$page_before title=$title_before activities=$activities_before"
    echo "after:  page=$page_after title=$title_after playing=$playing_after"
} > "$out/result.txt"

if [ -z "$title_after" ]; then
    fail "after next, the debug state had no Now Playing title"
elif [ "$title_after" = "$title_before" ]; then
    fail "after next, the title was still '$title_before'"
fi
# The player must have published nothing for a while, then the new track.
if [ ! -s "$player_log" ]; then
    fail "the test player wrote no log at $player_log"
elif ! TITLE="now playing: $title_after playing=" awk '
        /^now playing: nothing for / { gap = 1; next }
        gap && index($0, ENVIRON["TITLE"]) == 1 { found = 1 }
        END { exit !found }' "$player_log"; then
    fail "the player log does not show the gap followed by '$title_after'"
fi
[ "$page_after" = "activity(nowplaying)" ] || fail "after next, the page was '$page_after', not activity(nowplaying)"

[ -z "$failures" ] || finish "NOT VERIFIED
$failures" 1
finish "VERIFIED: '$title_before' -> '$title_after' through the gap, still on Now Playing" 0
