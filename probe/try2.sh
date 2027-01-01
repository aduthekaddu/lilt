cd "$RUNNER_TEMP"; W=$PWD; S=$GITHUB_WORKSPACE
T=$S/taplab
$T tone tone.wav 40 440 0.5
app() { # app <name> <id>
  mkdir -p $1.app/Contents/MacOS; cp $T $1.app/Contents/MacOS/$1
  cat > $1.app/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>$2</string><key>CFBundleName</key><string>$1</string><key>CFBundleExecutable</key><string>$1</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/><key>NSMicrophoneUsageDescription</key><string>probe</string><key>NSAudioCaptureUsageDescription</key><string>Lilt probe listens</string></dict></plist>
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
go() { a=$1; shift; open -n -g $W/$a.app --stdout $W/out.txt --stderr $W/out.txt --args "$@"; }
run() { echo "######## $1"; : > out.txt; }
show() { sort -s -n out.txt | awk '{ if ($0 != p) print; p = $0 }' | cut -c1-200; }
pid() { pgrep -n -f "$1" ; }
afplay $W/tone.wav & P=$!; sleep 1
run "what reaches the output, with one tap after another"
go Rec record BlackHole 23; sleep 1.5
go Ear listen $P 1.5 unmuted tapOnly; sleep 2.5
go Ear hold $P 1 muted; sleep 2
go Deaf hold $P 1 muted; sleep 2
go Ear gain $P 0.3 1.5 whenTapped; sleep 2.5
go Ear gain $P 0.3 1.5 muted; sleep 2.5
go Ear gain $P 0.3 20 muted; sleep 1.5; K=$(pid "Ear.app.*gain"); date +%s; kill -9 $K; echo "$(python3 -c 'import time;print("%8.3f" % ((time.time()-978307200)%10000))') killed -9" >> out.txt; sleep 2
go Ear hold $P 20 muted; sleep 1; K=$(pid "Ear.app.*hold"); kill -9 $K; echo "$(python3 -c 'import time;print("%8.3f" % ((time.time()-978307200)%10000))') killed -9 the holder" >> out.txt; sleep 2
show
run "denied, and never answered"
go Deaf listen $P 2 unmuted tapOnly; sleep 4
go Asks listen $P 2 unmuted tapOnly; sleep 4; screencapture -x $S/asks.png
show; pkill -f Asks.app
run "buffers, both kinds, the whole Mac"
go Ear buffer $P 512 1024 2048 4096; sleep 5
go Ear listen $P 1 unmuted withOutput; sleep 2
go Ear listen global 1 unmuted tapOnly; sleep 1; screencapture -x $S/dot.png; sleep 1
show
kill $P
run "a player that pauses: muted tap"
go Rec record BlackHole 9; sleep 1
go Play play $W/tone.wav 1.5,1.5,1.5; sleep 1; K=$(pid "Play.app"); go Ear gain $K 0.3 5 muted; $T watch $K 5 >> out.txt
show
run "a player that pauses: muted when tapped"
go Rec record BlackHole 9; sleep 1
go Play play $W/tone.wav 1.5,1.5,1.5; sleep 1; K=$(pid "Play.app"); go Ear gain $K 0.3 5 whenTapped; $T watch $K 5 >> out.txt
show
$T devices
for f in asks dot; do sips -Z 1600 -s format jpeg $S/$f.png --out $S/$f.jpg >/dev/null; done
cd $S; tar -czf r.tgz asks.jpg dot.jpg; echo RESULTS-BEGIN; base64 -i r.tgz | fold -w 2000; echo; echo RESULTS-END
