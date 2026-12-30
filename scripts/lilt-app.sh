# Shared by build-app.sh and the drive scripts.
installed_id=dev.lilt.Lilt

check_bundle_id() {
    case $1 in
        ''|[-.]*|*.|*..*|*[!a-zA-Z0-9.-]*) echo "Invalid bundle ID: $1" >&2; exit 2 ;;
    esac
}

drive_app() {
    [ -x "$1/Contents/MacOS/Lilt" ] || { echo "not a Lilt app: $1" >&2; exit 2; }
    app=$(CDPATH='' cd -- "$1" && pwd -P) || exit 2
    domain=$(plutil -extract CFBundleIdentifier raw -expect string -o - "$app/Contents/Info.plist") || exit 2
    check_bundle_id "$domain"
    if [ "$(echo "$domain" | LC_ALL=C tr A-Z a-z)" = "$(echo "$installed_id" | LC_ALL=C tr A-Z a-z)" ]; then
        echo "Refusing to drive $installed_id. Build a test copy with LILT_BUNDLE_ID=dev.lilt.drive make app." >&2
        exit 2
    fi
    probe="$root/tools/probe/.build/release/lilt-probe"
    lilt="$app/Contents/Helpers/lilt"
    unset LILT_PID
}

# A different Lilt may be running even when the app on disk has a test ID.
target_lilt() {
    LILT_PID=$(pgrep -x Lilt)
    case $LILT_PID in ''|*[!0-9]*) echo "Expected one running Lilt" >&2; return 3 ;; esac
    identity=$("$probe" identity "$LILT_PID") || return 3
    [ "${identity#* }" = "$app/Contents/MacOS/Lilt" ] || { echo "Another Lilt is running" >&2; return 3; }
    export LILT_PID
}

relaunch() {
    if pgrep -x Lilt >/dev/null; then
        target_lilt || exit 3
        kill -TERM "$LILT_PID" || exit 3
        for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Lilt >/dev/null || break; sleep 0.3; done
        if pgrep -x Lilt >/dev/null; then echo "Lilt is still running" >&2; exit 3; fi
    fi
    open "$app" || exit 3
    sleep 3
    target_lilt || exit 3
}
