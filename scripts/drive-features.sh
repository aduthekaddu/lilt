#!/bin/sh
# Drive every v1 feature of the running Lilt through its real entry points and record
# what happened. Needs a shell with the Accessibility (post event) and Screen Recording grants,
# a fresh `make app`, `make probe`, `make testplayer`, and the LiltDebugInterface default on.
# Writes status.txt ("ok" or what failed) and exits non-zero when any step failed.
# usage: scripts/drive-features.sh <out-dir>
set -u
[ $# -eq 1 ] || { echo "usage: scripts/drive-features.sh <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# Apps opened through Launch Services start in /, so the output folder must be absolute.
mkdir -p -- "$1" && out=$(CDPATH='' cd -- "$1" && pwd) || { echo "cannot create $1" >&2; exit 2; }
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$root/build/Lilt.app/Contents/Helpers/lilt"
# Scenario shell steps run the CLI through this variable, so they work in any checkout.
LILT_CLI=$lilt
export LILT_CLI
rm -f "$out/.done" "$out/status.txt" "$out/failures.txt"

state() { "$lilt" state > "$out/state-$1.json" 2>&1; }
note() { echo "$(date +%H:%M:%S) $*" >> "$out/log.txt"; }
fail() { note "$*"; echo "$*" >> "$out/failures.txt"; }
# Samples Lilt's energy into rusage-<name>.txt. The probe exits non-zero when it could not
# read the process for the whole window, and that fails the step.
rusage() {
    name=$1; shift
    "$probe" rusage --pid "$(pgrep -x Lilt)" "$@" > "$out/rusage-$name.txt" 2>&1 \
        || fail "rusage $name: no usable sample: $(cat "$out/rusage-$name.txt")"
}

volume_before=$(osascript -e 'output volume of (get volume settings)')
# The pid of a sampler running in the background, so `finish` can stop it on an early exit.
sampler=

# Leaves the machine as the drive found it, then records the outcome.
finish() {
    # A failed scenario exits through here before the sampler is awaited; never leave it running.
    if [ -n "$sampler" ]; then
        kill -TERM "$sampler" 2>/dev/null
        wait "$sampler" 2>/dev/null
        note "stopped the background sampler $sampler early"
        sampler=
    fi
    "$probe" notify dev.lilt.testplayer.command quit
    "$lilt" activity end fs > /dev/null 2>&1
    osascript -e "set volume output volume $volume_before"
    if [ -s "$out/failures.txt" ]; then cp "$out/failures.txt" "$out/status.txt"; else echo ok > "$out/status.txt"; fi
    touch "$out/.done"
    [ -s "$out/failures.txt" ] && exit 1
    exit 0
}

# Runs a scenario against Lilt. A press the probe refuses (Mission Control open, or another
# app's window under the pointer) stops the whole drive, since later steps would be unsafe too.
scenario() {
    "$probe" scenario "$root/research/scenarios/$1.json" --out "$out/$2" --owner-pid "$(pgrep -x Lilt)" > "$out/$2.log" 2>&1
    status=$?
    [ "$status" -eq 0 ] && return 0
    fail "scenario $1 stopped (status $status): $(cat "$out/$2.log")"
    finish
}

"$probe" guard > "$out/guard.txt" || { fail "not starting: $(cat "$out/guard.txt")"; finish; }

relaunch() {
    pid=$(pgrep -x Lilt)
    [ -n "$pid" ] && kill -TERM "$pid"
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Lilt >/dev/null || break; sleep 0.3; done
    open "$root/build/Lilt.app"
    sleep 3
}

"$probe" notify dev.lilt.testplayer.command quit
relaunch
state 00-start

# 1. Now Playing: start the test player, then change track, open the player, pause and resume.
open -g "$root/build/LiltTestPlayer.app" --args --silent
sleep 3
state 01-nowplaying
scenario track-change track-change
scenario media-hover-click-leave media-open
state 02-after-media

# 2. Energy while music plays (default visualizer) and at rest afterwards.
rusage playing --seconds 30 --label lilt-playing
"$probe" notify dev.lilt.testplayer.command quit
sleep 22
state 03-after-player-quit
rusage idle --seconds 60 --label lilt-idle

# 3. Pointer: hover, click, leave; quick in-and-out; and mouse movement elsewhere.
scenario hover-click-leave hover-click-leave
scenario hover-jitter hover-jitter
scenario click-interrupt click-interrupt
# The probe itself runs in the background (not a subshell around it), so $! is the pid to stop.
"$probe" rusage --pid "$(pgrep -x Lilt)" --seconds 30 --label lilt-mouse-elsewhere > "$out/rusage-mouse-elsewhere.txt" 2>&1 &
sampler=$!
scenario mouse-elsewhere mouse-elsewhere
wait "$sampler" || fail "rusage mouse-elsewhere: no usable sample: $(cat "$out/rusage-mouse-elsewhere.txt")"
sampler=
state 04-after-pointer

# 4. CLI activity, a real volume change, battery moments and a CLI timer.
scenario features features
osascript -e "set volume output volume $volume_before"
state 05-after-features

# 5. Fullscreen: a fixture app goes fullscreen and stays there until the drive has sampled
# the island (it gives up after ten seconds). Any other ending fails the step.
"$lilt" activity start fs --title "Fullscreen check" --symbol rectangle.inset.filled --quiet
report="$out/fullscreen-fixture.txt"
release="$out/fullscreen-release"
rm -f "$report" "$release"
open "$root/build/LiltFullscreenFixture.app" --args --seconds 10 --release "$release" --report "$report"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    grep -q -e entered -e "gave up" "$report" 2>/dev/null && break
    sleep 0.3
done
if grep -q entered "$report" 2>/dev/null; then
    sleep 1
    state 06-during-fullscreen
    grep -q -e exited -e deadline -e "timed out" "$report" && fail "fullscreen: the fixture left fullscreen before the sample"
    touch "$release"
else
    fail "fullscreen: the fixture never went fullscreen ($(cat "$report" 2>/dev/null))"
fi
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
    pgrep -f LiltFullscreenFixture.app/Contents/MacOS/fixture > /dev/null || break
    sleep 0.3
done
pgrep -f LiltFullscreenFixture.app/Contents/MacOS/fixture > /dev/null && fail "fullscreen: the fixture did not quit"
# The complete report has one passing ending: it entered and exited fullscreen, and never hit its
# deadline, gave up or timed out. Anything else, a missing report included, fails the step.
if ! grep -q entered "$report" 2>/dev/null || ! grep -q exited "$report" \
    || grep -q -e deadline -e "gave up" -e "timed out" "$report"; then
    fail "fullscreen: the fixture did not enter and leave fullscreen cleanly ($(tr '\n' ' ' < "$report" 2>/dev/null))"
fi
sleep 1
state 07-after-fullscreen
"$lilt" activity end fs

# 6. Shelf: drag a real file from a fixture window onto the notch.
"$root/scripts/drive-shelf.sh" "$out/shelf" || fail "shelf: $(cat "$out/shelf/status.txt" 2>/dev/null)"
state 08-after-shelf

# 7. Helper resilience: kill this Lilt's media helper (never another Lilt's), then prove the
# replacement works end to end: it reports Now Playing, and a play/pause sent through it changes
# the test player's state. A new pid alone would pass a replacement that hangs or crashes.
is_pid() { case $1 in ''|*[!0-9]*) return 1 ;; esac; }
# The helper is a direct child of Lilt; -x matches its executable name exactly.
helper_of() { pgrep -P "$1" -x LiltMediaBridge; }
# Prints one field of this Lilt's Now Playing from `lilt state`, or nothing when it has none.
now_playing() {
    "$lilt" --pid "$lilt_pid" state > "$out/bridge-state.json" 2>&1 \
        && plutil -extract "nowPlaying.$1" raw -o - "$out/bridge-state.json" 2>/dev/null
}
bridge_resilience() {
    lilt_pid=$(pgrep -x Lilt)
    is_pid "$lilt_pid" || { fail "bridge: expected one Lilt, found '$(echo $lilt_pid)'"; return; }
    old_bridge=$(helper_of "$lilt_pid")
    is_pid "$old_bridge" || { fail "bridge: expected one media helper under Lilt $lilt_pid, found '$(echo $old_bridge)'"; return; }
    kill -TERM "$old_bridge"
    # The old helper goes, and Lilt starts another after its backoff (about a second).
    new_bridge=
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
        sleep 0.3
        kill -0 "$old_bridge" 2>/dev/null && continue
        candidate=$(helper_of "$lilt_pid")
        if is_pid "$candidate" && [ "$candidate" != "$old_bridge" ]; then new_bridge=$candidate; break; fi
    done
    is_pid "$new_bridge" || { fail "bridge: no new media helper replaced $old_bridge under Lilt $lilt_pid within 9 s"; return; }
    # The Now Playing on screen must come from the new helper, not linger from the old one.
    reported=
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        reported=$(now_playing reportedByHelper)
        [ "$reported" = "$new_bridge" ] && break
        sleep 0.5
    done
    [ "$reported" = "$new_bridge" ] || { fail "bridge: helper $new_bridge never reported Now Playing (last report from '$reported')"; return; }
    before=$(now_playing isPlaying)
    case $before in true|false) ;; *) fail "bridge: Now Playing has no play state ('$before')"; return ;; esac
    # Only now that the replacement serves the player does the command go out.
    "$probe" notify dev.lilt.debug media:toggle --pid "$lilt_pid"
    after=$before
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        sleep 0.5
        after=$(now_playing isPlaying)
        case $after in true|false) [ "$after" != "$before" ] && break ;; esac
    done
    case $after in
        true|false) [ "$after" != "$before" ] || fail "bridge: play/pause through helper $new_bridge left isPlaying at $before" ;;
        *) fail "bridge: Now Playing went away after play/pause through helper $new_bridge ('$after')" ;;
    esac
    [ "$(now_playing reportedByHelper)" = "$new_bridge" ] || fail "bridge: helper $new_bridge stopped reporting after play/pause"
    kill -0 "$lilt_pid" 2>/dev/null || fail "bridge: Lilt $lilt_pid exited during the helper restart"
}
open -g "$root/build/LiltTestPlayer.app" --args --silent
sleep 3
lilt_pid= old_bridge= new_bridge= before= after=
bridge_resilience
echo "lilt=$lilt_pid old_bridge=$old_bridge new_bridge=$new_bridge isPlaying before=$before after=$after" > "$out/bridge-restart.txt"
"$probe" notify dev.lilt.testplayer.command quit

defaults delete dev.lilt.Lilt shelfPaths 2>/dev/null
relaunch
state 09-end
echo "volume before=$volume_before after=$(osascript -e 'output volume of (get volume settings)')" > "$out/volume.txt"
finish
