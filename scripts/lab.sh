#!/bin/bash
# Builds the app with its tests, then draws the gallery and runs the tests of what changed, side by side and with a time limit.
set -u
out=$(mktemp -d)
swift build --build-tests 2>&1 | grep -E "error:|warning: .*(QuickLine|Line/)|Compiling|Build" | grep -vE "^\[" | sort -u | cut -c1-600 | head -60
part() { # name, limit in seconds, filter
  LILT_GALLERY=$out perl -e 'alarm shift; exec @ARGV' "$2" swift test --skip-build --no-parallel --filter "$3" > "/tmp/$1.txt" 2>&1
  { echo "== $1 (exit $?)"; grep -E "error:|Test run with|✘|Fatal" "/tmp/$1.txt" | sort -u | cut -c1-700 | head -70
    grep -E "^LAB " "/tmp/$1.txt" | head -80
    grep -A4 "recorded an issue" "/tmp/$1.txt" | grep -v "^[✔◇]" | cut -c1-900 | head -60
    grep -q "Test run with" "/tmp/$1.txt" || tail -4 "/tmp/$1.txt"; } > "/tmp/$1.sum"
}
part gallery 700 'GalleryTests' &
part line 700 'QuickLine|LineApps|LineModel' &
part sizes 700 'OpenSizePage' &
part pages 700 'GlobalHotKey|OpenPageAccess|OpenPageVoiceOver|SettingsWindow|HomeTimerField' &
wait
cat /tmp/gallery.sum /tmp/line.sum /tmp/sizes.sum /tmp/pages.sum
cd "$out"; mkdir small
for f in line-*.png home*.png settings*.png; do [ -f "$f" ] && sips -s format jpeg -s formatOptions 75 "$f" --out "small/${f%.png}.jpg" >/dev/null; done
ls small | wc -l
tar czf /tmp/pictures.tgz -C small .
echo "PICTURES-BEGIN"; base64 -b 4000 -i /tmp/pictures.tgz; echo "PICTURES-END"
