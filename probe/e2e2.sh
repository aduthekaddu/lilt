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
app Ear dev.lilt.probe.ear; T=$S/E2E app Lilt dev.lilt.probe.lilt; app Rec dev.lilt.probe.rec; app Play dev.lilt.probe.play; app Deaf dev.lilt.probe.deaf; app Asks dev.lilt.probe.asks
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
run "the app's own mixer: one app of two, by steps"
go Play play $W/tone.wav 60; sleep 1
go Rec hear BlackHole 24; sleep 1
go Lilt mixer Play outputs,0.5,0.25,mute,mute,close,open,1,mute,off,wait:1
sleep 16; show
run "killed while an app is turned down, and while one is muted"
go Rec hear BlackHole 13; sleep 1
go Lilt mixer Play 0.5,wait:30; sleep 4; kill -9 $(pid "Lilt.app"); echo "$(now) -- killed" >> o.x; sleep 1.5
go Lilt mixer Play mute,wait:30; sleep 3; kill -9 $(pid "Lilt.app"); echo "$(now) -- killed" >> o.x; sleep 2
show
run "another output while it is turned down, a drag, and the app quits"
go Rec hear BlackHole 14; sleep 0.5; go Lilt mixer Play 0.5,output:Virtual,wait:1,outputs,output:BlackHole,wait:1,drag:,wait:8
sleep 9; kill $(pid "Play.app"); sleep 6; show
run "one app of two: a tone of 440 Hz and one of 1000 Hz"
$T tone high.wav 20 1000 0.25; go Play play $W/tone.wav 15; go Deaf play $W/high.wav 15; sleep 0.5; go Rec tones BlackHole 13 440 1000; sleep 1.5; go Lilt mixer Play 0.5,0.25,mute,mute,1; sleep 8; go Lilt mixer Deaf 0.5; sleep 5; show | grep -v 'mixer: unknown\|granted'
run "an app quits while it is turned down, and is opened again"
go Play play $W/tone.wav 20; go Rec hear BlackHole 12; sleep 1; go Lilt mixer Play 0.5,wait:9; sleep 3; kill $(pid "Play.app"); echo "$(now) -- quits" >> o.x; sleep 1; go Play play $W/tone.wav 5; sleep 7; show
run "a song that goes on while bars come and go"
go Play play $W/tone.wav 9; sleep 1; go Rec hear BlackHole 7; sleep 1; go Lilt blink dev.lilt.probe.play 3; sleep 7; show
run "the bars follow a song"
cp $S/probe/song.wav .; go Lilt bars dev.lilt.probe.play 21; sleep 0.7; go Play play $W/song.wav 18; sleep 2; ps -o cputime,rss,command -p $(pid "Lilt.app") >> o.y; sleep 10; ps -o cputime,rss,command -p $(pid "Lilt.app") >> o.y; sleep 11
show > bars.txt; grep -v BARS bars.txt; cat o.y; grep -c BARS bars.txt; cp bars.txt $S/
run "how much later a turned-down app is heard, and its pitch on a device with another rate"
$T clickfile click.wav 30
go Rec hear BlackHole 10; sleep 0.7; go Play play $W/click.wav 12; sleep 3; go Lilt mixer Play 0.5,wait:3; sleep 10; show
run "44.1 kHz"
$T rate BlackHole 44100; go Play play $W/tone.wav 9; sleep 0.5; go Rec hear BlackHole 8; sleep 2; go Lilt mixer Play 0.5,wait:2,0.25,mute,1; sleep 8; show; $T rate BlackHole 48000
cd $S; tar -czf r.tgz bars.txt; echo RESULTS-BEGIN; base64 -i r.tgz | fold -w 2000; echo; echo RESULTS-END
