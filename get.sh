#!/bin/bash
# get.sh <run id> <folder>: unpacks the results a run printed.
j=$(gh api "repos/aduthekaddu/lilt/actions/runs/$1/jobs" --jq '.jobs[0].id'); mkdir -p "$2"
gh api "repos/aduthekaddu/lilt/actions/jobs/$j/logs" > "$2/log.txt"
sed -n '/Z RESULTS-BEGIN/,/Z RESULTS-END/p' "$2/log.txt" | sed '1d;$d; s/^[^ ]* //' | tr -d '\r\n ' | base64 -d | tar -xz -C "$2" --strip-components 1; ls "$2" | wc -l
