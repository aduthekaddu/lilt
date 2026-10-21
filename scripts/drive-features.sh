#!/bin/sh
# Drive every v1 feature of the running Lilt through its real entry points and record
# what happened. Needs a shell with the Accessibility (post event) and Screen Recording grants,
# a fresh `make app`, `make probe`, `make testplayer`, and the LiltDebugInterface default on.
# usage: scripts/drive-features.sh <out-dir>
set -u
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
out=$1
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$root/build/Lilt.app/Contents/Helpers/lilt"
mkdir -p "$out"
rm -f "$out/.done"

state() { "$lilt" state > "$out/state-$1.json" 2>&1; }
note() { echo "$(date +%H:%M:%S) $*" >> "$out/log.txt"; }

relaunch() {
    pid=$(pgrep -x Lilt)
    [ -n "$pid" ] && kill -TERM "$pid"
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Lilt >/dev/null || break; sleep 0.3; done
    open "$root/build/Lilt.app"
    sleep 3
}

volume_before=$(osascript -e 'output volume of (get volume settings)')
"$probe" notify dev.lilt.testplayer.command quit
relaunch
state 00-start

# 1. Now Playing: start the test player, then change track, open the player, pause and resume.
open -g "$root/build/LiltTestPlayer.app" --args --silent
sleep 3
state 01-nowplaying
"$probe" scenario "$root/research/scenarios/track-change.json" --out "$out/track-change" > /dev/null 2>&1
"$probe" scenario "$root/research/scenarios/media-hover-click-leave.json" --out "$out/media-open" > /dev/null 2>&1
state 02-after-media

# 2. Energy while music plays (default visualizer) and at rest afterwards.
"$probe" rusage --pid "$(pgrep -x Lilt)" --seconds 30 --label lilt-playing > "$out/rusage-playing.txt" 2>&1
"$probe" notify dev.lilt.testplayer.command quit
sleep 22
state 03-after-player-quit
"$probe" rusage --pid "$(pgrep -x Lilt)" --seconds 60 --label lilt-idle > "$out/rusage-idle.txt" 2>&1

# 3. Pointer: hover, click, leave; quick in-and-out; and mouse movement elsewhere.
"$probe" scenario "$root/research/scenarios/hover-click-leave.json" --out "$out/hover-click-leave" > /dev/null 2>&1
"$probe" scenario "$root/research/scenarios/hover-jitter.json" --out "$out/hover-jitter" > /dev/null 2>&1
"$probe" scenario "$root/research/scenarios/click-interrupt.json" --out "$out/click-interrupt" > /dev/null 2>&1
"$probe" rusage --pid "$(pgrep -x Lilt)" --seconds 30 --label lilt-mouse-elsewhere > "$out/rusage-mouse-elsewhere.txt" 2>&1 &
"$probe" scenario "$root/research/scenarios/mouse-elsewhere.json" --out "$out/mouse-elsewhere" > /dev/null 2>&1
wait
state 04-after-pointer

# 4. CLI activity, a real volume change, battery moments and a CLI timer.
"$probe" scenario "$root/research/scenarios/features.json" --out "$out/features" > /dev/null 2>&1
osascript -e "set volume output volume $volume_before"
state 05-after-features

# 5. Fullscreen: a fixture app goes fullscreen for four seconds.
"$lilt" activity start fs --title "Fullscreen check" --symbol rectangle.inset.filled --quiet
open "$root/build/LiltFullscreenFixture.app" --args --seconds 4
sleep 3.4
state 06-during-fullscreen
sleep 5
state 07-after-fullscreen
"$lilt" activity end fs

# 6. Shelf: drag a real file from a fixture window onto the notch, then clear the shelf.
"$root/scripts/drive-shelf.sh" "$out/shelf"
state 08-after-shelf
"$probe" notify dev.lilt.debug state

# 7. Helper resilience: kill the media bridge and send it commands.
open -g "$root/build/LiltTestPlayer.app" --args --silent
sleep 3
old_bridge=$(pgrep -f LiltMediaBridge)
kill -TERM "$old_bridge"
"$probe" notify dev.lilt.debug media:toggle
sleep 2
echo "old_bridge=$old_bridge new_bridge=$(pgrep -f LiltMediaBridge) lilt=$(pgrep -x Lilt)" > "$out/bridge-restart.txt"
"$probe" notify dev.lilt.testplayer.command quit

defaults delete dev.lilt.Lilt shelfPaths 2>/dev/null
relaunch
state 09-end
echo "volume before=$volume_before after=$(osascript -e 'output volume of (get volume settings)')" > "$out/volume.txt"
touch "$out/.done"
