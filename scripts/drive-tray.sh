#!/bin/sh
# Drive the shake-summoned tray and the early drop zone with real drag sessions from the drag
# fixture, and report each check. Needs the Accessibility and Screen Recording grants and
# LiltDebugInterface on.
# Exits 0 when every check passed, 1 when one failed (listed in status.txt), 3 when it could not
# run, and 130, 143 or 129 when interrupted by INT, TERM or HUP (after cleaning up).
#
# Refuses to run, sending and signalling nothing, while any Lilt or any Lilt fixture
# (LiltTestPlayer, LiltDragSource, LiltFullscreenFixture, wherever it was built) is running.
# It starts Lilt and each drag fixture with `lilt-probe launch`, which prints the pid as soon as
# the instance exists into launch-*.txt in the out-dir; cleanup reads it from there if a signal
# arrived before the drive recorded it. Each launched process is identified by pid, start time
# and executable (which must lie inside the app launched) and is signalled only while all three
# still match; a pid that now belongs to something else counts as already stopped.
# Every `lilt` command goes through this checkout's CLI with --pid. A base build hears every
# command whatever its pid, so before each one the drive checks that the only Lilt running is
# its own, and stops the run otherwise; a Lilt started in the instant between that check and
# the command could still hear it.
# Cleanup, on every exit including INT, TERM and HUP, stops only what the run launched (SIGTERM
# and 3 s, then SIGKILL and 2 s), puts the shelfPaths default back as it was, and deletes the
# run's private mktemp -d folder, where every file it drags lives. Needing SIGKILL, a process
# that survives it, or a shelf that cannot be restored makes the status CLEANUP FAILED and a
# passing run exit 1.
# usage: scripts/drive-tray.sh <Lilt.app> <out-dir>
set -u
[ $# -eq 2 ] || { echo "usage: scripts/drive-tray.sh <Lilt.app> <out-dir>" >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
[ -x "$1/Contents/MacOS/Lilt" ] || { echo "not a Lilt app: $1" >&2; exit 2; }
app=$(CDPATH='' cd -- "$1" && pwd -P)
mkdir -p "$2"
out=$(CDPATH='' cd -- "$2" && pwd)
probe="$root/tools/probe/.build/release/lilt-probe"
# The drive's own CLI, which knows --pid, so a base build without it can still be driven.
cli="$root/build/Lilt.app/Contents/Helpers/lilt"
fixture_app="$root/build/LiltDragSource.app"
domain=dev.lilt.Lilt
rm -f "$out/.done" "$out/status.txt" "$out/checks.txt" "$out/cleanup.txt" \
    "$out"/launch-lilt.txt "$out"/launch-lilt.err "$out"/launch-source-*.txt "$out"/launch-source-*.err

# What this run started; cleanup acts on these and nothing else.
lilt_pid=
source_pid=
# "<start time>|<executable>" of each, recorded as soon as its pid is known.
lilt_id=
source_id=
# The launch file of the drag fixture being started or running, for recovery.
source_launch=
work=
shelf_saved=0
cleanup_failed=0
cleaned=0
cleaning=0

lilt_exe="$app/Contents/MacOS/"
source_exe="$fixture_app/Contents/MacOS/"

# Only to detect other instances; the run's own pids come from `lilt-probe launch`.
lilt_pids() { pgrep -x Lilt; }
# Any Lilt fixture, recognised by its bundle name wherever it was built.
fixture_pids() {
    ps -axo pid=,comm= | awk '/\/(LiltTestPlayer|LiltDragSource|LiltFullscreenFixture)\.app\// { print $1 }'
}
source_pids() {
    ps -axo pid=,comm= | awk '/\/LiltDragSource\.app\// { print $1 }'
}
note() { echo "cleanup: $1" >> "$out/cleanup.txt"; }

# identity <pid>: "<start time>|<executable>" of the process with this pid, or nothing.
identity() {
    started=$(ps -o lstart= -p "$1" 2> /dev/null)
    exe=$(ps -o comm= -p "$1" 2> /dev/null)
    [ -n "$started" ] && [ -n "$exe" ] && printf '%s|%s\n' "$started" "$exe"
}

# adopt <pid> <executable prefix>: the identity of a process this run launched, or nothing when
# the pid is gone or runs another executable (it exited, and the pid may have been reused).
adopt() {
    id=$(identity "$1")
    case "$id" in *"|$2"*) printf '%s\n' "$id" ;; esac
}

# owned <pid> <identity>: the pid is still the process recorded with that identity.
owned() { [ -n "$1" ] && [ -n "$2" ] && [ "$(identity "$1")" = "$2" ]; }

# launched_pid <file>: the pid `lilt-probe launch` printed as its first line, if any.
launched_pid() {
    value=$(head -n 1 "$1" 2> /dev/null)
    case "$value" in '' | *[!0-9]*) return 1 ;; esac
    printf '%s\n' "$value"
}

# lilt <command...>: the drive's CLI, addressed to the Lilt this run launched. A base build
# ignores the pid, so the command goes out only while the one running Lilt is the run's own;
# otherwise nothing is sent and the run stops (during cleanup, the command is just skipped).
lilt() {
    running=$(lilt_pids | tr '\n' ' ' | sed 's/ $//')
    if [ -z "$lilt_pid" ] || [ "$running" != "$lilt_pid" ] || ! owned "$lilt_pid" "$lilt_id"; then
        [ "$cleaning" = 1 ] && return 1
        if [ -z "$running" ]; then
            finish "stopped: the run's Lilt (pid $lilt_pid) is no longer running" 3
        fi
        finish "stopped: another Lilt is running alongside the run's (running: $running; the run's: $lilt_pid)" 3
    fi
    "$cli" --pid "$lilt_pid" "$@"
}

# stop <pid> <identity> <what>: SIGTERM and up to 3 s; then SIGKILL and up to 2 s. Each signal
# goes only to the recorded process: once the pid stops matching its identity, the run's
# process has exited. Needing SIGKILL, or a process that survives it, fails the run.
stop() {
    owned "$1" "$2" || return 0
    kill -TERM "$1" 2> /dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do owned "$1" "$2" || return 0; sleep 0.3; done
    owned "$1" "$2" || return 0
    cleanup_failed=1
    kill -KILL "$1" 2> /dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        owned "$1" "$2" || { note "$3 (pid $1) ignored SIGTERM for 3 s and needed SIGKILL"; return 0; }
        sleep 0.2
    done
    note "$3 (pid $1) still exists after SIGKILL"
}

quit_source() {
    [ -n "$source_pid" ] && stop "$source_pid" "$source_id" "the drag fixture"
    source_pid=
    source_id=
    source_launch=
}

# recover: pids a launch printed before a signal stopped the drive from recording them.
recover() {
    if [ -z "$source_pid" ] && [ -n "$source_launch" ] && source_pid=$(launched_pid "$source_launch"); then
        source_id=$(adopt "$source_pid" "$source_exe")
    fi
    if [ -z "$lilt_pid" ] && lilt_pid=$(launched_pid "$out/launch-lilt.txt"); then
        lilt_id=$(adopt "$lilt_pid" "$lilt_exe")
    fi
}

# Puts shelfPaths back as it was before the run and leaves every other key alone. `defaults
# import` only merges keys into the domain, so a key that was absent is deleted instead; a key
# that was present is imported from a plist holding only that key. The key is then read back, and
# a mismatch fails the run like a process that would not stop.
restore_shelf() {
    [ "$shelf_saved" = 1 ] || return 0
    shelf_saved=0
    cp "$work/prefs-before.plist" "$out/prefs-before.plist" 2> /dev/null
    restored=1
    if saved=$(python3 -I -c '
import plistlib, sys
with open(sys.argv[1], "rb") as f: before = plistlib.load(f)
if "shelfPaths" not in before:
    print("absent")
else:
    with open(sys.argv[2], "wb") as f: plistlib.dump({"shelfPaths": before["shelfPaths"]}, f)
    print("present")
' "$work/prefs-before.plist" "$work/shelf-only.plist" 2> /dev/null); then
        case "$saved" in
            absent) defaults delete "$domain" shelfPaths > /dev/null 2>&1; restored=0 ;;
            present) defaults import "$domain" "$work/shelf-only.plist" > /dev/null 2>&1 && restored=0 ;;
        esac
    fi
    # Read it back: the key must now be exactly what it was (or still absent).
    if [ "$restored" = 0 ]; then
        restored=1
        if defaults export "$domain" "$work/prefs-check.plist" > /dev/null 2>&1 &&
            python3 -I -c '
import plistlib, sys
with open(sys.argv[1], "rb") as f: before = plistlib.load(f)
with open(sys.argv[2], "rb") as f: now = plistlib.load(f)
sys.exit(0 if before.get("shelfPaths", None) == now.get("shelfPaths", None) and ("shelfPaths" in before) == ("shelfPaths" in now) else 1)
' "$work/prefs-before.plist" "$work/prefs-check.plist" 2> /dev/null; then
            restored=0
        fi
    fi
    if [ "$restored" != 0 ]; then
        cleanup_failed=1
        note "could not restore shelfPaths; the saved copy is in $out/prefs-before.plist"
    fi
}

cleanup() {
    [ "$cleaned" = 1 ] && return 0
    cleaned=1
    cleaning=1
    # Cleanup runs to the end once started; a second signal must not cut it short.
    trap '' INT TERM HUP
    recover
    quit_source
    if [ -n "$lilt_pid" ]; then
        if owned "$lilt_pid" "$lilt_id" && [ "$(lilt_pids)" = "$lilt_pid" ]; then
            lilt close > /dev/null 2>&1
        elif [ -n "$(lilt_pids)" ]; then
            note "skipped closing the island: another Lilt is running ($(lilt_pids | tr '\n' ' '))"
        fi
        # Lilt saves its shelf as it changes, so it goes before the default is put back.
        stop "$lilt_pid" "$lilt_id" "Lilt"
    fi
    restore_shelf
    [ -n "$work" ] && rm -rf "$work"
}

write_status() {
    printf '%s\n' "$1" > "$out/status.txt"
    cat "$out/checks.txt" >> "$out/status.txt" 2> /dev/null
    cat "$out/cleanup.txt" >> "$out/status.txt" 2> /dev/null
    touch "$out/.done"
}

finish() {
    cleanup
    if [ "$cleanup_failed" = 1 ]; then
        write_status "CLEANUP FAILED
$1"
        [ "$2" = 0 ] && exit 1
        exit "$2"
    fi
    write_status "$1"
    exit "$2"
}

# interrupted <exit status>: a signal arrived; clean up as usual and say so.
interrupted() {
    finish "NOT VERIFIED: interrupted" "$1"
}
trap 'interrupted 130' INT
trap 'interrupted 143' TERM
trap 'interrupted 129' HUP

# refuse <reason>: nothing was started, so nothing is sent, signalled or cleaned up.
refuse() {
    write_status "refused: $1"
    exit 3
}

failed=0
check() {
    if [ "$2" = 0 ]; then echo "PASS $1: $3" >> "$out/checks.txt"; else echo "FAIL $1: $3" >> "$out/checks.txt"; failed=1; fi
}

# start_source <file in $work> <name>: launches a new drag fixture holding <file>, reporting its
# handle to $work/handle-<name>.json, and sets $sx $sy (handle centre), $source_pid and
# $source_id. The fixture activates itself so the drag starts in a frontmost window.
start_source() {
    quit_source
    report="$work/handle-$2.json"
    source_launch="$out/launch-source-$2.txt"
    "$probe" launch "$fixture_app" -- --report "$report" --file "$1" > "$source_launch" 2> "$out/launch-source-$2.err"
    status=$?
    source_pid=$(launched_pid "$source_launch") && source_id=$(adopt "$source_pid" "$source_exe")
    [ "$status" = 0 ] && [ -n "$source_id" ] ||
        finish "setup failed: could not launch the drag fixture (status $status): $(cat "$out/launch-source-$2.err")" 3
    [ "$(source_pids)" = "$source_pid" ] || finish "setup failed: another drag fixture started alongside this run's" 3
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do [ -s "$report" ] && break; sleep 0.3; done
    sleep 0.8
    [ -s "$report" ] || finish "setup failed: the drag fixture (pid $source_pid) did not report its handle" 3
    sx=$(python3 -I -c "import json, sys; print(round(json.load(open(sys.argv[1]))['x']))" "$report")
    sy=$(python3 -I -c "import json, sys; print(round(json.load(open(sys.argv[1]))['y']))" "$report")
}

shelf_has() {
    lilt state > "$out/state-$2.json" || return 1
    grep -q "$1" "$out/state-$2.json"
}

# --- Preconditions: nothing of ours may be running ----------------------------------------
running=$(lilt_pids | tr '\n' ' ')
[ -z "$running" ] || refuse "Lilt is already running (pid $running). Quit it first; this drive only quits what it starts."
running=$(fixture_pids | tr '\n' ' ')
[ -z "$running" ] || refuse "a Lilt fixture is already running (pid $running). Quit it first; this drive only quits what it starts."
[ -x "$fixture_app/Contents/MacOS/fixture" ] || refuse "no drag fixture at $fixture_app (make fixtures)"
[ -x "$cli" ] || refuse "no lilt command at $cli (build the app in this checkout first)"
# `help` posts nothing; a CLI without --pid rejects the option.
"$cli" --pid 1 help > /dev/null 2>&1 || refuse "$cli does not support --pid (rebuild the app in this checkout)"
[ -x "$probe" ] || refuse "no probe at $probe (build it with swift build -c release in tools/probe)"
"$probe" guard > "$out/guard.txt" || refuse "$(cat "$out/guard.txt")"

# --- Setup ---------------------------------------------------------------------------------
work=$(mktemp -d "${TMPDIR:-/tmp}/lilt-drive-tray.XXXXXX") || { work=; finish "setup failed: cannot create a private folder" 3; }
defaults export "$domain" "$work/prefs-before.plist" || finish "setup failed: cannot save $domain" 3
shelf_saved=1
defaults delete "$domain" shelfPaths 2> /dev/null

printf '%s\n' '{"name":"away","steps":[{"at":0.0,"action":"move","x":735,"y":600},{"at":0.2,"action":"end"}]}' > "$out/away.json"
"$probe" scenario "$out/away.json" --out "$out/away" > /dev/null 2>&1
# The launch prints its pid into launch-lilt.txt as soon as the instance exists; the drive
# records it with the process's identity. A failed launch has already terminated its instance.
"$probe" launch "$app" > "$out/launch-lilt.txt" 2> "$out/launch-lilt.err"
status=$?
lilt_pid=$(launched_pid "$out/launch-lilt.txt") && lilt_id=$(adopt "$lilt_pid" "$lilt_exe")
[ "$status" = 0 ] && [ -n "$lilt_id" ] || finish "setup failed: could not launch $app (status $status): $(cat "$out/launch-lilt.err")" 3
[ "$(lilt_pids)" = "$lilt_pid" ] || finish "setup failed: another Lilt started alongside this run's" 3
sleep 3
lilt state > "$out/state-launch.json" 2> "$out/state-launch.err" || finish "setup failed: could not read the debug state: $(cat "$out/state-launch.err")" 3
python3 -I -c "import json, sys; sys.exit(0 if json.load(open(sys.argv[1])).get('pid') == int(sys.argv[2]) else 1)" \
    "$out/state-launch.json" "$lilt_pid" || finish "setup failed: the debug state belongs to another process" 3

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
