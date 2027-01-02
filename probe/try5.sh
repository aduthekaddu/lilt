cd "$RUNNER_TEMP"; W=$PWD; S=$GITHUB_WORKSPACE
T=$S/taplab
$T tone tone.wav 110 440 0.5
app() { # app <name> <id>
  mkdir -p $1.app/Contents/MacOS; cp ${T} $1.app/Contents/MacOS/$1
  cat > $1.app/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>$2</string><key>CFBundleName</key><string>$1</string><key>CFBundleExecutable</key><string>$1</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/>$([ $1 = Rec ] && echo "<key>NSMicrophoneUsageDescription</key><string>probe</string>")<key>NSAudioCaptureUsageDescription</key><string>Lilt probe listens</string></dict></plist>
P
  codesign -f -s - $1.app 2>/dev/null
}
app Ear dev.lilt.probe.ear; app Rec dev.lilt.probe.rec; app Play dev.lilt.probe.play; app Deaf dev.lilt.probe.deaf; app Asks dev.lilt.probe.asks
allow() { for db in "/Library/Application Support/com.apple.TCC/TCC.db" "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
  sudo sqlite3 "$db" "insert or replace into access(service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier_type,indirect_object_identifier,flags) values('$1','$2',0,$3,3,1,0,'UNUSED',0)"; done; }
allow kTCCServiceAudioCapture dev.lilt.probe.ear 2; allow kTCCServiceAudioCapture dev.lilt.probe.lilt 2; allow kTCCServiceMicrophone dev.lilt.probe.rec 2; allow kTCCServiceAudioCapture dev.lilt.probe.deaf 0
sudo killall tccd
sudo killall coreaudiod; sleep 4
$T default BlackHole
N=0; go() { a=$1; shift; N=$((N+1)); : > o.$N; open -n -g $W/$a.app --stdout $W/o.$N --stderr $W/o.$N --args "$@"; }
run() { echo "######## $1"; rm -f o.*; }
show() { cat o.* | sort -s -n | awk '{ if ($0 != p) print; p = $0 }' | cut -c1-200; }
pid() { pgrep -n -f "$1" ; }
now() { python3 -c 'import time;print("%8.3f" % ((time.time()-978307200)%10000))'; }
run "delay"
$T clickfile click.wav 60; go Play play $W/click.wav 55; sleep 1; go Rec hear BlackHole 50; sleep 2; P=$(pid "Play.app")
for v in "512 1 mono" "512 0 mono" "256 1 mono" "256 0 mono" "128 1 mono" "1024 1 mono" "512 1 dev" "512 0 dev" "256 0 dev"; do echo "$(now) -- $v" >> o.v; go Ear delay $P $v 3; sleep 4; done
sleep 2; show | awk '/click/ { if ($5 == last) next; last = $5 } { print }' | grep -v ' Hz,'
