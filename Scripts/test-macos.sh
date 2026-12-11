#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
app="${AMELIA_APP:-$PWD/dist/Amelia.Net.app}"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

codesign --verify --deep --strict "$app"
for binary in AmeliaNet amelia-core amelia-proxy-watchdog; do
    lipo -verify_arch arm64 x86_64 "$app/Contents/MacOS/$binary"
done
xcrun swiftc -swift-version 5 -parse-as-library Sources/Shared/*.swift Tests/MacChecks.swift -o "$work/checks"
"$work/checks" "$app"
