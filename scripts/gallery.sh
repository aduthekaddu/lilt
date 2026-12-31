#!/bin/sh
# gallery.sh <folder>: draws the island in many states to PNG files in <folder>, off screen.
# No app is started and the pointer is not moved. See Tests/LiltTests/GalleryScene.swift.
set -eu
out=${1:?usage: scripts/gallery.sh <folder>}
mkdir -p "$out"
cd "$(dirname "$0")/.."
LILT_GALLERY=$(cd "$out" && pwd) swift test --filter GalleryTests
