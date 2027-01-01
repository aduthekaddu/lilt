#!/bin/sh
# Stop a release that macOS would take for a new app, which loses the permissions people gave the last one.
# usage: scripts/check-release.sh <Lilt.app>
set -eu
app=${1:?usage: scripts/check-release.sh <Lilt.app>}
codesign --verify --deep --strict "$app"
for part in "$app" "$app/Contents/Helpers/lilt" "$app/Contents/Helpers/LiltMediaBridge.app"; do
    requirement=$(codesign -d -r- "$part" 2>/dev/null)
    case $requirement in
        *"certificate leaf"*) ;;
        *) echo "Not ready for a release: $part is not signed with a certificate. Set LILT_SIGN_IDENTITY and build again." >&2; exit 1 ;;
    esac
done
