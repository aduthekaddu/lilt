#!/bin/bash
set -u
swift build --build-tests 2>&1 | grep -E "error:" | sort -u | cut -c1-600 | head -40
swift test --skip-build --no-parallel --filter "CaretLab|theCaretStays" > /tmp/caret.txt 2>&1
grep -E "^LAB|Test run with|✘|^↳" /tmp/caret.txt | cut -c1-1200
