#!/bin/sh
# Drive the shake-summoned tray and the early drop zone with real drag sessions from the drag
# fixture, and report each check. Needs the Accessibility and Screen Recording grants and
# LiltDebugInterface on.
#
# It leaves the user's state alone: it only stops a Lilt running from a build folder
# (*/build/Lilt.app/*) and refuses to start while any other Lilt runs; it saves the shelfPaths
# default and puts it back; every file it creates lives in one private mktemp -d folder, which
# is the only thing it deletes; and it stops only the processes it started, by their pids.
# Exits 0 when every check passed, 1 when one failed (listed in status.txt), 3 when it could not run.
# usage: scripts/drive-tray.sh <Lilt.app> <out-dir>
set -u
[ $# -eq 2 ] || { echo "usage: scripts/drive-tray.sh <Lilt.app> <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
app=$(CDPATH='' cd -- "$1" && pwd) || { echo "no app at $1" >&2; exit 2; }
mkdir -p "$2"
out=$(CDPATH='' cd -- "$2" && pwd)
probe="$root/tools/probe/.build/release/lilt-probe"
lilt="$app/Contents/Helpers/lilt"
fixture_app="$root/build/LiltDragSource.app"
fixture="$fixture_app/Contents/MacOS/fixture"
domain=dev.lilt.Lilt
rm -f "$out/.done" "$out/status.txt" "$out/checks.txt"

work=$(mktemp -d "${TMPDIR:-/tmp}/lilt-drive-tray.XXXXXX") || { echo "cannot create a private folder" >&2; exit 3; }
source_pid=""
lilt_pid=""
shelf_saved=0
finished=0
notes=""

# The executable path of a running process, or nothing.
exe_of() { ps -p "$1" -o comm= 2> /dev/null; }

# Pids of running drag fixtures built in this repository.
fixture_pids() {
    ps -axo pid=,comm= | awk -v exe="$fixture" '{ pid = $1; sub(/^ *[0-9]+ +/, ""); if ($0 == exe) print pid }'
}

# Sends TERM to <pid> if it still runs <exe>, and waits up to 3 s for it to go.
stop_pid() {
    [ -n "$1" ] || return 0
    [ "$(exe_of "$1")" = "$2" ] || return 0
    kill -TERM "$1" 2> /dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do kill -0 "$1" 2> /dev/null || return 0; sleep 0.2; done
}

quit_source() {
    stop_pid "$source_pid" "$fixture"
    source_pid=""
}

# Puts shelfPaths back as it was before the run (or removes it if it was not set), leaving
# every other key as it is now.
restore_shelf() {
    [ "$shelf_saved" = 1 ] || return 0
    defaults export "$domain" "$work/prefs-after.plist" &&
        python3 -I -c '
import plistlib, sys
with open(sys.argv[1], "rb") as f: before = plistlib.load(f)
with open(sys.argv[2], "rb") as f: now = plistlib.load(f)
if "shelfPaths" in before: now["shelfPaths"] = before["shelfPaths"]
else: now.pop("shelfPaths", None)
with open(sys.argv[3], "wb") as f: plistlib.dump(now, f)
' "$work/prefs-before.plist" "$work/prefs-after.plist" "$work/prefs-restore.plist" &&
        defaults import "$domain" "$work/prefs-restore.plist" ||
        notes="$notes
NOTE: could not restore shelfPaths; the saved copy is in $out/prefs-before.plist"
    cp "$work/prefs-before.plist" "$out/prefs-before.plist" 2> /dev/null
    shelf_saved=0
}

finish() {
    [ "$finished" = 1 ] && exit "$2"
    finished=1
    trap - INT TERM HUP
    quit_source
    if [ -n "$lilt_pid" ]; then
        "$lilt" close > /dev/null 2>&1
        # Lilt saves its shelf as it changes, so it goes before the default is put back.
        stop_pid "$lilt_pid" "$(exe_of "$lilt_pid")"
    fi
    restore_shelf
    printf '%s\n' "$1" > "$out/status.txt"
    cat "$out/checks.txt" >> "$out/status.txt" 2> /dev/null
    [ -n "$notes" ] && printf '%s\n' "$notes" >> "$out/status.txt"
    rm -rf "$work"
    touch "$out/.done"
    exit "$2"
}
trap 'finish "NOT VERIFIED: interrupted" 3' INT TERM HUP

failed=0
check() {
    if [ "$2" = 0 ]; then echo "PASS $1: $3" >> "$out/checks.txt"; else echo "FAIL $1: $3" >> "$out/checks.txt"; failed=1; fi
}

# Launches a new drag fixture holding <file> (a path in $work), reporting its handle to
# $work/handle-<name>.json, and sets $sx $sy (handle centre) and $source_pid.
start_source() {
    quit_source
    report="$work/handle-$2.json"
    before=" $(fixture_pids | tr '\n' ' ') "
    open -n "$fixture_app" --args --report "$report" --file "$1"
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do [ -s "$report" ] && break; sleep 0.3; done
    sleep 0.8
    for p in $(fixture_pids); do
        case "$before" in *" $p "*) ;; *) source_pid=$p ;; esac
    done
    [ -n "$source_pid" ] && [ -s "$report" ] || finish "NOT VERIFIED: the drag fixture did not start" 3
    sx=$(python3 -I -c "import json, sys; print(round(json.load(open(sys.argv[1]))['x']))" "$report")
    sy=$(python3 -I -c "import json, sys; print(round(json.load(open(sys.argv[1]))['y']))" "$report")
}

shelf_has() {
    "$lilt" state > "$out/state-$2.json"
    grep -q "$1" "$out/state-$2.json"
}

[ -x "$fixture" ] || finish "not started: no drag fixture at $fixture_app (make fixtures)" 3
"$probe" guard > "$out/guard.txt" || finish "not started: $(cat "$out/guard.txt")" 3

# Only a Lilt built in a repository or worktree may be stopped; any other one means the
# user is running Lilt, and the run does not start.
build_lilts=""
for p in $(pgrep -x Lilt); do
    exe=$(exe_of "$p")
    case "$exe" in
        */build/Lilt.app/*) build_lilts="$build_lilts $p" ;;
        *) finish "not started: another Lilt is running (pid $p, $exe)" 3 ;;
    esac
done
for p in $build_lilts; do
    exe=$(exe_of "$p")
    stop_pid "$p" "$exe"
    kill -0 "$p" 2> /dev/null && finish "not started: build Lilt pid $p did not quit" 3
    notes="$notes
NOTE: stopped build Lilt pid $p ($exe)"
done

defaults export "$domain" "$work/prefs-before.plist" || finish "not started: cannot save $domain" 3
shelf_saved=1
defaults delete "$domain" shelfPaths 2> /dev/null

printf '%s\n' '{"name":"away","steps":[{"at":0.0,"action":"move","x":735,"y":600},{"at":0.2,"action":"end"}]}' > "$out/away.json"
"$probe" scenario "$out/away.json" --out "$out/away" > /dev/null 2>&1
open "$app"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    for p in $(pgrep -x Lilt); do
        case "$(exe_of "$p")" in "$app"/*) lilt_pid=$p ;; esac
    done
    [ -n "$lilt_pid" ] && break
    sleep 0.2
done
[ -n "$lilt_pid" ] || finish "not started: $app did not launch" 3
sleep 3

# 1. Shake a drag mid-screen: the tray appears at the pointer; drop on Keep puts the file on the shelf.
start_source "$work/lilt-tray-keep.txt" keep
cat > "$out/keep.json" <<EOF
{"name":"shake-keep","capture":{"rect":[300,250,800,500],"fps":30,"scale":0.5,"saveEvery":3,"threshold":10},
 "steps":[
  {"at":0.0,"action":"move","x":$sx,"y":$sy},
  {"at":0.3,"action":"drag","ownerPid":$source_pid,"path":[[$sx,$sy],[$((sx+40)),$((sy-20))],[700,520],[780,520],[680,524],[790,518],[670,522],[785,520],[700,520]],"duration":1.3},
  {"at":2.3,"action":"mark","note":"after the shake"},
  {"at":2.4,"action":"dragto","label":"Keep","labelPid":$lilt_pid,"duration":0.5},
  {"at":3.3,"action":"up","ownerPid":$lilt_pid},
  {"at":5.0,"action":"end"}]}
EOF
"$probe" scenario "$out/keep.json" --out "$out/keep" > "$out/keep.log" 2>&1
"$probe" windows --owner Lilt > "$out/windows-after-keep.txt" 2>&1
shelf_has lilt-tray-keep.txt keep; check "shake-then-keep" $? "$(tail -1 "$out/keep.log")"

# 2. Drag slowly toward the notch and stop below the menu bar: the drop zone opens there and
#    the drop lands, without Mission Control.
start_source "$work/lilt-tray-near.txt" near
cat > "$out/near.json" <<EOF
{"name":"near-notch","capture":{"rect":[435,0,600,300],"fps":30,"scale":1,"saveEvery":3,"threshold":10},
 "steps":[
  {"at":0.0,"action":"move","x":$sx,"y":$sy},
  {"at":0.3,"action":"drag","ownerPid":$source_pid,"path":[[$sx,$sy],[$((sx+30)),$((sy-30))],[620,320],[735,170],[735,110]],"duration":1.4},
  {"at":2.6,"action":"mark","note":"resting below the menu bar"},
  {"at":2.8,"action":"up","ownerPid":$lilt_pid},
  {"at":4.5,"action":"end"}]}
EOF
"$probe" scenario "$out/near.json" --out "$out/near" > "$out/near.log" 2>&1
shelf_has lilt-tray-near.txt near; check "drop-zone-opens-before-the-top" $? "$(tail -1 "$out/near.log")"
"$probe" guard > "$out/guard-after.txt"
g=$?
if [ "$g" -eq 3 ]; then open -a "Mission Control"; sleep 1.2; fi
[ "$g" -eq 0 ]; check "mission-control-stays-closed" $? "$(cat "$out/guard-after.txt")"

# 3. Shake and drop on Compress: a valid zip holding the file appears next to it.
start_source "$work/lilt-tray-compress.txt" compress
cat > "$out/compress.json" <<EOF
{"name":"shake-compress","steps":[
  {"at":0.0,"action":"move","x":$sx,"y":$sy},
  {"at":0.3,"action":"drag","ownerPid":$source_pid,"path":[[$sx,$sy],[$((sx+40)),$((sy-20))],[700,520],[780,520],[680,524],[790,518],[670,522],[785,520],[700,520]],"duration":1.3},
  {"at":2.4,"action":"dragto","label":"Compress","labelPid":$lilt_pid,"duration":0.5},
  {"at":3.3,"action":"up","ownerPid":$lilt_pid},
  {"at":6.0,"action":"end"}]}
EOF
"$probe" scenario "$out/compress.json" --out "$out/compress" > "$out/compress.log" 2>&1
zip="$work/lilt-tray-compress.zip"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$zip" ] && break; sleep 0.3; done
zip_ok=1
if [ -f "$zip" ] && unzip -t "$zip" > "$out/zip-test.txt" 2>&1 && unzip -l "$zip" > "$out/zip-listing.txt" 2>&1 &&
    awk 'NR > 3 { sub(/^ *[0-9]+ +[^ ]+ +[^ ]+ +/, ""); print }' "$out/zip-listing.txt" | grep -qx 'lilt-tray-compress.txt'; then
    zip_ok=0
fi
check "shake-then-compress" "$zip_ok" "zip=$( [ -f "$zip" ] && basename "$zip" || echo none); test: $(tail -1 "$out/zip-test.txt" 2> /dev/null); $(tail -1 "$out/compress.log")"

[ "$failed" = 0 ] && finish "VERIFIED" 0
finish "NOT VERIFIED" 1
