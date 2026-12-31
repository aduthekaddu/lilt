#!/bin/bash
# How long one key press takes to be read, in a release build, on a Mac with many apps, clips and snippets.
set -u
mkdir -p .lab/Perf; cd .lab
ln -sfn ../Sources Sources
cat > Perf/main.swift <<'S'
import Foundation
import LiltCore
var calendar = Calendar(identifier: .gregorian); calendar.locale = Locale(identifier: "en_US"); calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
var context = LineContext(now: Date(), calendar: calendar)
context.apps = (0..<400).map { .init(name: "Application Number \($0) Studio", path: "/Applications/a\($0).app") }
context.snippets = (0..<200).map { LineSnippet(name: "snippet\($0)", text: String(repeating: "text ", count: 200)) }
context.commands = (0..<50).map { LineCommand(name: "command\($0)", script: "echo \($0)") }
context.clips = (0..<50).map { ClipboardItem(kind: .text, text: String(repeating: "words and more words \($0) ", count: 400), copiedAt: Date()) }
context.files = (0..<50).map { .init(name: "file \($0).pdf", path: "/tmp/\($0)") }
let lines = ["18% of 240", "(1299 - 15%) / 3", "5 km in miles", "3pm in Tokyo", "15m tea", "remind me to ship v2 at 9pm", "saf", "words and", "remember that the plumber comes back on Thursday between ten and noon, and wants the key", String(repeating: "1+", count: 100) + "1", String(repeating: "lorem ipsum ", count: 400)]
for line in lines {
    var times: [Double] = []
    for _ in 0..<60 {
        let start = ContinuousClock.now
        let found = LineReader.read(line, in: context)
        times.append((ContinuousClock.now - start) / .milliseconds(1)); precondition(found.count < 7)
    }
    times.sort()
    print(String(format: "PERF %-28@ median %.2f ms, slowest of 60 %.2f ms", String(line.prefix(26)) as NSString, times[30], times[59]))
}
S
cat > Package.swift <<'P'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "LinePerf", platforms: [.macOS(.v14)], targets: [
    .target(name: "LiltCore", path: "Sources/LiltCore"),
    .executableTarget(name: "Perf", dependencies: ["LiltCore"], path: "Perf", swiftSettings: [.swiftLanguageMode(.v5)]),
])
P
time swift build -c release --product Perf 2>&1 
.build/release/Perf
