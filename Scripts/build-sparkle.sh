#!/usr/bin/env bash
set -euo pipefail
out="$1"
channel="$2"
mkdir -p "$out/source"
archive="$out/source.tgz"
curl -fsSL --retry 2 --proto '=https' --proto-redir '=https' \
    https://codeload.github.com/sparkle-project/Sparkle/tar.gz/refs/tags/2.10.1 -o "$archive"
printf '%s  %s\n' cd6f47568af791c2d2bb49da6a55519b1726ecaad7dad032c9f86590953ff3a9 "$archive" | shasum -a 256 --check --status
tar -xzf "$archive" -C "$out/source" --strip-components=1
python3 Scripts/limit-sparkle.py "$out/source" "$channel"
xcodebuild -project "$out/source/Sparkle.xcodeproj" -scheme Sparkle -configuration Release \
    -onlyUsePackageVersionsFromResolvedFile -derivedDataPath "$out/build" -destination 'generic/platform=macOS' \
    ONLY_ACTIVE_ARCH=NO ARCHS='arm64 x86_64' CODE_SIGNING_ALLOWED=NO build
ditto "$out/build/Build/Products/Release/Sparkle.framework" "$out/Sparkle.framework"
lipo "$out/Sparkle.framework/Sparkle" -verify_arch arm64 x86_64
cp "$out/source/LICENSE" "$out/LICENSE"
