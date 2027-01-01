#!/bin/sh
# Sign a built Lilt.app: the helpers first, then the app around them.
# usage: scripts/sign-app.sh <Lilt.app>
#   LILT_SIGN_IDENTITY  name or SHA-1 of the certificate to sign with. Without it the signature is ad hoc.
#   LILT_SIGN_KEYCHAIN  the keychain that holds it, when that is not in the search list.
#
# macOS remembers a permission for an app's designated requirement. An ad hoc one is the fingerprint of a single
# build, so every update has to ask again. One made with a certificate stays the same from build to build.
set -eu
app=${1:?usage: scripts/sign-app.sh <Lilt.app>}
identity=${LILT_SIGN_IDENTITY:--}
bundle_id=$(plutil -extract CFBundleIdentifier raw -expect string -o - "$app/Contents/Info.plist")

sign() {
    codesign --force --sign "$identity" ${LILT_SIGN_KEYCHAIN:+--keychain "$LILT_SIGN_KEYCHAIN"} --identifier "$1" "$2"
}

sign com.apple.lilt.media-bridge "$app/Contents/Helpers/LiltMediaBridge.app"
sign dev.lilt.cli "$app/Contents/Helpers/lilt"
for folder in "$app"/Contents/Resources/Liltlets/*/; do
    [ -d "$folder" ] || continue
    name=$(basename "$folder")
    sign "dev.lilt.liltlet.$name" "$folder$name"
done
sign "$bundle_id" "$app"
