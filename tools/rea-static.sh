#!/bin/sh
# Run REA's static macOS probes against one app bundle and keep the raw evidence.
# usage: tools/rea-static.sh <App.app> <out-dir>
set -u
app="$1"; out="$2"
rea="/Users/aditya/code/kaddu-kit/scripts/rea"
name=$(basename "$app" .app)
bin="$app/Contents/MacOS/$name"
mkdir -p "$out"
run() { label="$1"; shift; start=$(date +%s); "$rea" "$@" --format json > "$out/$label.json" 2> "$out/$label.err"; rc=$?; echo "$label rc=$rc $(( $(date +%s) - start ))s $(wc -c < "$out/$label.json") bytes"; }
run inspect-artifact inspect-artifact "$app" --integrity-policy record-and-continue
run inspect-plist inspect-plist "$app"
run inspect-signature inspect-signature "$app"
run inspect-macho inspect-macho "$bin"
run trace-dylib-resolution trace-dylib-resolution "$app"
run dispatch-metadata inspect-native-dispatch-metadata "$bin" --max-records 20000
run asset-catalog inspect-asset-catalog "$app" --limit 5000
