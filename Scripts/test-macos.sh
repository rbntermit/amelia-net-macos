#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
app="${AMELIA_APP:-$PWD/dist/Amelia.Net.app}"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

codesign --verify --deep --strict "$app"
for binary in AmeliaNet amelia-core amelia-proxy-watchdog; do
    lipo "$app/Contents/MacOS/$binary" -verify_arch arm64 x86_64
done
framework="$app/Contents/Frameworks/Sparkle.framework"
if [[ -d "$framework" ]]; then
    lipo "$framework/Sparkle" -verify_arch arm64 x86_64
    otool -l "$app/Contents/MacOS/AmeliaNet" | grep -F '@executable_path/../Frameworks' >/dev/null
fi
xcrun swiftc -swift-version 5 -parse-as-library Sources/Shared/*.swift Tests/MacChecks.swift -o "$work/checks"
"$work/checks" "$app"
