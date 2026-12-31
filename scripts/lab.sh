#!/bin/bash
# Draws the designs and prints them as text between marks.
set -u
out=$(mktemp -d)
LILT_GALLERY=$out swift test --no-parallel --filter LineLabTests 2>&1 | grep -E "error|warning: unre|Test run|✘|failed" | head -60
cd "$out" && ls -la
tar czf /tmp/pictures.tgz . 
echo "PICTURES-BEGIN"; base64 -b 4000 -i /tmp/pictures.tgz; echo "PICTURES-END"
