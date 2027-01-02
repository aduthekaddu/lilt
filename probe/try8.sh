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
go Play play $W/tone.wav 108; sleep 1; P=$(pid "Play.app")
for k in $(seq 1 23); do for v in "512 dev out 0 0 1.5 two usage" "512 dev out 0 0 1.5 one usage"; do rm -f o.*; go Ear holes $P $v; sleep 0.5$((RANDOM % 10)); go Rec hear BlackHole 1; sleep 1.5; awk -v n="$v" '/gap of/ {split($0,a,"gap of "); if (a[2]+0<9) s++} /HOLES/ {split($0,b,"HOLES "); split(b[2],c," "); h=c[1]; l=c[3]} /usage/ {u=1} END {print (u ? "" : "NO ") n ": in the tap " h " holes, longest " l "; at the speakers " s+0}' o.*; done; done
