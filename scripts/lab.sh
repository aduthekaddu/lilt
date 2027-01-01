#!/bin/bash
# The release build with its speed, and the core tests, side by side. The line's own tests run by themselves too.
set -u
sed -i '' 's/mkdir -p .lab\/Perf; cd .lab/mkdir -p .labperf\/Perf; cd .labperf/' scripts/perf.sh
bash scripts/perf.sh > /tmp/perf.txt 2>&1 &
mkdir -p .lab/Tests; cd .lab
ln -sfn ../Sources Sources; cp -R ../Tests/LiltCoreTests Tests/
cat > Package.swift <<'P'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "LineLab", platforms: [.macOS(.v14)], targets: [
    .target(name: "LiltCore", path: "Sources/LiltCore"),
    .testTarget(name: "LiltCoreTests", dependencies: ["LiltCore"], path: "Tests/LiltCoreTests"),
])
P
swift build --build-tests > /tmp/build.txt 2>&1; echo "build exit $?"; grep -E "error:" /tmp/build.txt | sort -u | cut -c1-500 | head -40
swift test --skip-build --filter 'LineSum|LineReader|LineModel|LineBook|LineTyping' > /tmp/line.txt 2>&1 & a=$!
swift test --skip-build --skip 'LineReaderTests|CommandBoundary|AppVersion' > /tmp/rest.txt 2>&1 & b=$!
wait $a; echo "line exit $?"; wait $b; echo "rest exit $?"; wait
for f in line rest; do echo "== $f"; grep -q "Test run with" /tmp/$f.txt || comm -23 <(grep -oE "Test [^ ].* started" /tmp/$f.txt | sed 's/ started//' | sort -u) <(grep -E "(passed|failed) after" /tmp/$f.txt | grep -oE "Test .* (passed|failed) after" | sed -E 's/ (with .* )?(passed|failed) after//' | sort -u) | sed 's/^/UNFINISHED /' | head -40; grep "Test run with" /tmp/$f.txt; grep -E "Fatal" /tmp/$f.txt; grep -A3 "recorded an issue" /tmp/$f.txt | grep -v "^[✔◇]" | grep -v "LiltCLI\|build-app\|LICENSE" | cut -c1-600 | head -150; done
echo "== perf"; grep -E "^PERF|error:|warning: .*Line/" /tmp/perf.txt | cut -c1-300
