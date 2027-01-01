cd "$RUNNER_TEMP"; W=$PWD; S=$GITHUB_WORKSPACE
T=$S/taplab
$T tone tone.wav 75 440 0.5
app() { # app <name> <id>
  mkdir -p $1.app/Contents/MacOS; cp $T $1.app/Contents/MacOS/$1
  cat > $1.app/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>$2</string><key>CFBundleName</key><string>$1</string><key>CFBundleExecutable</key><string>$1</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/>$([ $1 = Rec ] && echo "<key>NSMicrophoneUsageDescription</key><string>probe</string>")<key>NSAudioCaptureUsageDescription</key><string>Lilt probe listens</string></dict></plist>
P
  codesign -f -s - $1.app 2>/dev/null
}
app Ear dev.lilt.probe.ear; app Rec dev.lilt.probe.rec; app Play dev.lilt.probe.play; app Deaf dev.lilt.probe.deaf; app Asks dev.lilt.probe.asks
allow() { for db in "/Library/Application Support/com.apple.TCC/TCC.db" "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
  sudo sqlite3 "$db" "insert or replace into access(service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier_type,indirect_object_identifier,flags) values('$1','$2',0,$3,3,1,0,'UNUSED',0)"; done; }
allow kTCCServiceAudioCapture dev.lilt.probe.ear 2; allow kTCCServiceMicrophone dev.lilt.probe.rec 2; allow kTCCServiceAudioCapture dev.lilt.probe.deaf 0
sudo killall tccd
brew install --cask blackhole-2ch >brew.log 2>&1; tail -1 brew.log; sudo killall coreaudiod; sleep 4
$T default BlackHole; $T devices
N=0; go() { a=$1; shift; N=$((N+1)); : > o.$N; open -n -g $W/$a.app --stdout $W/o.$N --stderr $W/o.$N --args "$@"; }
run() { echo "######## $1"; rm -f o.*; }
show() { cat o.* | sort -s -n | awk '{ if ($0 != p) print; p = $0 }' | cut -c1-200; }
pid() { pgrep -n -f "$1" ; }
afplay $W/tone.wav & P=$!; sleep 1
now() { python3 -c 'import time;print("%8.3f" % ((time.time()-978307200)%10000))'; }
end() { pkill -9 -x Ear; pkill -9 -x Deaf; echo "$(now) -- killed" >> o.x; sleep 1; }
run "silenced without being read: a tap alone, then in a device nobody starts, with and without the permission"
go Rec record BlackHole 20; sleep 1.5
go Ear hold $P 1 muted; sleep 2; go Ear hold $P 1 muted device; sleep 3; go Deaf hold $P 1 muted device; sleep 3; go Ear hold $P 9 muted device; sleep 1.5; end
show
run "turned down on a device that has an input"
go Rec record BlackHole 22; sleep 1.5
go Ear gain $P 0.3 3 muted 512; sleep 2.5; end
go Ear gain $P 0.3 9 muted 512 noinput; sleep 2.5; end
go Ear gain $P 0.3 2 muted 512 noinput; sleep 4
go Ear gain $P 0.3 2 whenTapped 512 noinput; sleep 4
show
kill $P
run "what plays there without asking"
go Rec record BlackHole 9; sleep 1.5; go Ear out BlackHole 1.5; sleep 3; screencapture -x $S/dot.png; end; go Ear unit BlackHole 1.5; sleep 3
show
run "a player that pauses: muted tap"
go Rec record BlackHole 9; sleep 1
go Play play $W/tone.wav 1.5,1.5,1.5; sleep 1; K=$(pid "Play.app"); go Ear gain $K 0.3 5 muted 512 noinput; sleep 6
show
run "a player that pauses: muted when tapped"
go Rec record BlackHole 9; sleep 1
go Play play $W/tone.wav 1.5,1.5,1.5; sleep 1; K=$(pid "Play.app"); go Ear gain $K 0.3 5 whenTapped 512 noinput; sleep 6
show
for f in dot; do sips -Z 1400 -s format jpeg $S/$f.png --out $S/$f.jpg >/dev/null; done
cd $S; tar -czf r.tgz dot.jpg; echo RESULTS-BEGIN; base64 -i r.tgz | fold -w 2000; echo; echo RESULTS-END
