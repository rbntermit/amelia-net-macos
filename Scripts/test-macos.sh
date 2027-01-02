#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
app="${AMELIA_APP:-$PWD/dist/Amelia.Net.app}"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

echo "Testing on $(uname -m), macOS $(sw_vers -productVersion)"
if [[ -z "${AMELIA_APP:-}" ]]; then
    for arch in arm64 x86_64; do
        go version -m ".build/macos/$arch/amelia-core" | grep -F 'b1ed35bdafa1'
    done
    (cd Core && go test -mod=readonly -count=1 -timeout 60s .)
fi

codesign --verify --deep --strict "$app"
for binary in AmeliaNet amelia-core amelia-proxy-watchdog; do
    lipo "$app/Contents/MacOS/$binary" -verify_arch arm64 x86_64
done
framework="$app/Contents/Frameworks/Sparkle.framework"
if [[ -d "$framework" ]]; then
    lipo "$framework/Sparkle" -verify_arch arm64 x86_64
    if /usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$app/Contents/Info.plist" >/dev/null 2>&1; then
        suffix=""
        if [[ -d "$app/Contents/Library/SystemExtensions" ]]; then suffix=-vpn; fi
        value() { /usr/libexec/PlistBuddy -c "Print $1" "$app/Contents/Info.plist"; }
        [[ "$(value SUFeedURL)" == "https://sub.ameliajustamelia.com:9443/app/macos/appcast${suffix}.xml" ]]
        [[ "$(value SUVerifyUpdateBeforeExtraction)" == true && "$(value SURequireSignedFeed)" == true ]]
        [[ "$(value SUAutomaticallyUpdate)" == false ]]
    fi
    otool -l "$app/Contents/MacOS/AmeliaNet" | grep -F '@executable_path/../Frameworks' >/dev/null
fi
xcrun swiftc -swift-version 5 -parse-as-library Sources/Shared/*.swift Tests/MacChecks.swift -o "$work/checks"
"$work/checks" "$app"
xcrun swiftc -swift-version 5 -parse-as-library -D AMELIA_MODEL_CHECKS \
    Sources/Shared/*.swift Sources/App/*.swift Tests/ModelChecks.swift Tests/ManualProfileChecks.swift -o "$work/model-checks"
"$work/model-checks"

if [[ -n "${AMELIA_APP:-}" ]]; then
    mkdir -p "$work/ui"
    "$app/Contents/MacOS/AmeliaNet" --capture-fixtures "$work/ui"
    [[ -n "$(find "$work/ui" -name '*.png' -size +0c -print -quit)" ]]
fi
