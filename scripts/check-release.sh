#!/bin/sh
# Stop a release that macOS would take for a new app, which loses the permissions people gave the last one.
# usage: scripts/check-release.sh <Lilt.app>
set -eu
app=${1:?usage: scripts/check-release.sh <Lilt.app>}
# The SHA-1 of "Lilt Release Signing". It is public: every signed Lilt shows it. With another one, macOS asks everyone again.
certificate=389b7472cd4864d8ba1c8983d843fd6d321c90a1
codesign --verify --deep --strict "$app"
for part in "$app" "$app/Contents/Helpers/lilt" "$app/Contents/Helpers/LiltMediaBridge.app" \
    "$app/Contents/Resources/Liltlets/world-clock/world-clock" "$app/Contents/Resources/Liltlets/connection/connection"; do
    requirement=$(codesign -d -r- "$part" 2>/dev/null)
    case $requirement in
        *" and certificate leaf = H\"$certificate\"") ;;
        *) echo "Not ready for a release: $part is not signed with the release certificate $certificate. Set LILT_SIGN_IDENTITY to that one and build again. For a build with a certificate of your own, use make app." >&2; exit 1 ;;
    esac
done
