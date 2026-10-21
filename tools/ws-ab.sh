#!/bin/sh
# A/B WindowServer CPU with the test player paused vs playing.
# usage: tools/ws-ab.sh <label> <rounds> <seconds>
set -u
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
probe="$root/tools/probe/.build/release/lilt-probe"
label=$1; rounds=$2; secs=$3
ws=$(pgrep -x WindowServer)
for i in $(seq 1 "$rounds"); do
  for state in pause play; do
    "$probe" notify dev.lilt.testplayer.command "$state"
    sleep 3
    avg=$(top -l $((secs + 1)) -s 1 -stats pid,cpu -pid "$ws" | awk -v pid="$ws" '$1==pid {n++; if (n>1) {s+=$2; c++}} END {printf "%.2f", s/c}')
    echo "$label round=$i state=$state windowserver_cpu_mean=$avg"
  done
done
