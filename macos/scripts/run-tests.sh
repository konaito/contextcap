#!/usr/bin/env bash
# 検証したいソースを直接コンパイルして叩く。過去の不具合の property test は
# `swift test`（Tests/ContextCapTests）にあり、こちらとは別に流す。
#
#   ./scripts/run-tests.sh
set -euo pipefail
cd "$(dirname "$0")/.."
SRC=Sources/ContextCap
BIN=$(mktemp -d)/retention-test
swiftc -O -parse-as-library "$SRC/Retention.swift" "$SRC/CaptureFile.swift" \
  scripts/retention-test.swift -o "$BIN"
"$BIN"

BIN2=$(mktemp -d)/ocr-streak-test
swiftc -O -parse-as-library "$SRC/OCRFailureStreak.swift" scripts/ocr-streak-test.swift -o "$BIN2"
"$BIN2"

BIN3=$(mktemp -d)/ocr-store-test
swiftc -O -parse-as-library "$SRC/OCRStore.swift" scripts/ocr-store-test.swift -o "$BIN3"
"$BIN3"

BIN4=$(mktemp -d)/ocr-layout-test
swiftc -O -parse-as-library "$SRC/OCRLayout.swift" scripts/ocr-layout-test.swift -o "$BIN4"
"$BIN4"
