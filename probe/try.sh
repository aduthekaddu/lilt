set -x
./taplab tone tone.wav 60 440 0.5
if ! ./taplab devices | grep -q "out [1-9]"; then brew install --cask blackhole-2ch 2>&1 | tail -3; sleep 3; sudo killall coreaudiod; sleep 3; fi
./taplab devices
afplay tone.wav & P=$!
sleep 1
./taplab procs
echo "== without the permission"
perl -e 'alarm 8; exec @ARGV' ./taplab listen $P 2 unmuted tapOnly
for db in "/Library/Application Support/com.apple.TCC/TCC.db" "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
  sudo sqlite3 "$db" "pragma table_info(access)" | head -30
  cols=$(sudo sqlite3 "$db" "pragma table_info(access)" | cut -d'|' -f2 | paste -sd, -)
  rest=${cols#service,}
  sudo sqlite3 "$db" "insert or replace into access($cols) select 'kTCCServiceAudioCapture',$rest from access where service='kTCCServiceMicrophone'"
  sudo sqlite3 "$db" "select service,client,auth_value from access where service='kTCCServiceAudioCapture'"
done
sudo killall tccd; sleep 1
echo "== with it"
perl -e 'alarm 8; exec @ARGV' ./taplab listen $P 2 unmuted tapOnly
perl -e 'alarm 8; exec @ARGV' ./taplab listen $P 2 unmuted withOutput
perl -e 'alarm 8; exec @ARGV' ./taplab listen global 2 unmuted tapOnly
log show --last 2m --predicate 'process == "tccd" and eventMessage contains "AudioCapture"' --style compact 2>/dev/null | head -20
kill $P
