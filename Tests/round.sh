#!/bin/bash
# One round on the runner: build, test, pictures, and send back.
rm -rf results; mkdir -p results/gallery results/screen
swift build --build-tests 2>&1 | grep -E "error:|Build complete" | grep -v "^ " | sort -u | head -60 > results/build.txt
if grep -q "Build complete" results/build.txt; then
  LILT_SCREEN=$PWD/results/screen swift test --skip-build --no-parallel --filter "PieceScreenProbe" 2>&1 | tail -60 > results/screen.txt
  swift test --skip-build --no-parallel --filter "PieceControllerTests|PiecePresses" 2>&1 | grep -v "started\|passed after" | tail -120 > results/tests.txt
  LILT_GALLERY=$PWD/results/gallery swift test --skip-build --filter GalleryTests 2>&1 | tail -20 > results/gallery.txt
  find results/gallery -name '*.png' ! -name 'piece-*' -delete
fi
git rev-parse HEAD > results/commit.txt
(cd results && git init -q -b out . && git add -A && git -c user.name=probe -c user.email=probe@localhost commit -qm "Results" &&
 git push -q -f "https://x-access-token:$GH_TOKEN@github.com/$GITHUB_REPOSITORY" "HEAD:refs/heads/${GITHUB_REF_NAME}-out")
