#!/bin/sh
# Drag a real file from a fixture window onto the notch and record what Lilt does.
# Needs a shell with the Accessibility (post event) and Screen Recording grants.
# Exits non-zero when the drag was refused, or when the drop left Mission Control open.
# Exits 3 without launching the fixture when exactly one Lilt is not running and answering
# `lilt state`, so a file is never dragged into another app. The drop is owned by that Lilt
# (--owner-pid); the drag fixture is launched and stopped by its pid with `lilt-probe launch`.
# Cleanup runs once on every exit, INT, TERM and HUP included (status "interrupted", exit 130, 143
# or 129): it stops only the fixture this run launched, while its pid still has the start time
# `lilt-probe launch` announced. SIGTERM and up to 3 s, then SIGKILL and up to 2 s. A fixture that
# needed SIGKILL or survives it makes the status start with "CLEANUP FAILED" and the exit status 1,
# even when the drag passed.
# usage: scripts/drive-shelf.sh [Lilt.app] <out-dir>
set -u
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
. "$root/scripts/lilt-app.sh"
case ${1-} in
    *.app|*.app/) drive_app "$1"; shift ;;
    *) drive_app "$root/build/Lilt.app" ;;
esac
[ $# -eq 1 ] || { echo "usage: scripts/drive-shelf.sh [Lilt.app] <out-dir>" >&2; exit 2; }
# Apps opened through Launch Services start in /, so the output folder must be absolute.
mkdir -p -- "$1" && out=$(CDPATH='' cd -- "$1" && pwd) || { echo "cannot create $1" >&2; exit 2; }
launch_file="$out/launch-source.txt"
handle="$out/drag-handle.json"
rm -f "$out/cleanup.txt" "$out/.done" "$out/status.txt" "$launch_file" "$out/launch-source.err" "$handle"

# What this run launched; cleanup acts on this and nothing else.
source_pid=
source_start=
source_exe="$root/build/LiltDragSource.app/Contents/MacOS/"
cleanup_failed=0
cleaned=0
note_file="$out/cleanup.txt"

# read_launch: the pid and start time `lilt-probe launch` printed, if the variables are still
# empty (a signal may have arrived before they were recorded).
read_launch() {
    if [ -z "$source_pid" ]; then
        source_pid=$(head -n 1 "$launch_file" 2> /dev/null | cut -d ' ' -f 1)
        case "$source_pid" in '' | *[!0-9]*) source_pid= ;; esac
    fi
    if [ -z "$source_start" ]; then
        source_start=$(head -n 1 "$launch_file" 2> /dev/null | cut -s -d ' ' -f 2)
    fi
}

# owned: the recorded pid is still the process launched, by start time and executable.
owned() {
    [ -n "$source_pid" ] && [ -n "$source_start" ] || return 1
    now=$("$probe" identity "$source_pid" 2> /dev/null)
    [ "${now%% *}" = "$source_start" ] || return 1
    case "${now#* }" in "$source_exe"*) return 0 ;; esac
    return 1
}

# cleanup: runs once. SIGTERM and up to 3 s; then SIGKILL and up to 2 s. Each signal goes only to
# the process while it still matches; a pid that now belongs to something else counts as stopped.
cleanup() {
    [ "$cleaned" = 1 ] && return 0
    cleaned=1
    # Cleanup runs to the end once started; a second signal must not cut it short.
    trap '' INT TERM HUP
    read_launch
    owned || return 0
    kill -TERM "$source_pid" 2> /dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do owned || return 0; sleep 0.3; done
    cleanup_failed=1
    owned && kill -KILL "$source_pid" 2> /dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        owned || { echo "the drag fixture (pid $source_pid) ignored SIGTERM for 3 s and needed SIGKILL" >> "$note_file"; return 0; }
        sleep 0.2
    done
    echo "the drag fixture (pid $source_pid) still exists after SIGKILL" >> "$note_file"
}

finish() {
    cleanup
    if [ "$cleanup_failed" = 1 ]; then
        printf 'CLEANUP FAILED\n%s\n' "$1" > "$out/status.txt"
        cat "$note_file" >> "$out/status.txt" 2> /dev/null
        touch "$out/.done"
        [ "$2" = 0 ] && exit 1
        exit "$2"
    fi
    echo "$1" > "$out/status.txt"
    touch "$out/.done"
    exit "$2"
}

# interrupted <exit status>: a signal arrived; clean up as usual and say so.
interrupted() { finish "interrupted" "$1"; }
trap 'interrupted 130' INT
trap 'interrupted 143' TERM
trap 'interrupted 129' HUP

"$probe" guard > "$out/guard-before.txt" || finish "not started: $(cat "$out/guard-before.txt")" 3

# Exactly one Lilt must be running and answering, and the state's pid must be that process.
target_lilt || finish "not started: expected only the test copy of Lilt to be running" 3
lilt_pid=$LILT_PID
if ! "$lilt" state > "$out/state-before.json" 2> "$out/state-before.err" ||
    ! python3 -I -c "import json, sys; sys.exit(0 if json.load(open(sys.argv[1])).get('pid') == int(sys.argv[2]) else 1)" \
        "$out/state-before.json" "$lilt_pid" 2> /dev/null; then
    finish "not started: Lilt is not running or not answering" 3
fi

# Launch the fixture; `lilt-probe launch` prints "<pid> <start>" as soon as the instance exists.
"$probe" launch "$root/build/LiltDragSource.app" -- --report "$handle" --file /tmp/lilt-shelf-sample.txt \
    > "$launch_file" 2> "$out/launch-source.err"
launch_status=$?
read_launch
if [ "$launch_status" -ne 0 ] || [ -z "$source_pid" ]; then
    finish "not started: could not launch the drag fixture (status $launch_status): $(cat "$out/launch-source.err")" 3
fi
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$handle" ] && break; sleep 0.3; done
sleep 0.8
x=$(python3 -I -c "import json, sys; print(round(json.load(open(sys.argv[1]))['x']))" "$handle")
y=$(python3 -I -c "import json, sys; print(round(json.load(open(sys.argv[1]))['y']))" "$handle")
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
cleanup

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
