#!/bin/bash
# The whole core suite, in a package of LiltCore alone.
set -u
mkdir -p .lab/Tests; cd .lab
ln -sfn ../Sources Sources
cp -R ../Tests/LiltCoreTests Tests/
cat > Package.swift <<'P'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "LineLab", platforms: [.macOS(.v14)], targets: [
    .target(name: "LiltCore", path: "Sources/LiltCore"),
    .testTarget(name: "LiltCoreTests", dependencies: ["LiltCore"], path: "Tests/LiltCoreTests"),
])
P
time swift test > /tmp/out.txt 2>&1; echo "exit $?"
grep -E "error:|✘|Expectation failed|Fatal|crash" /tmp/out.txt | cut -c1-500 | head -80
grep "Test run with" /tmp/out.txt
