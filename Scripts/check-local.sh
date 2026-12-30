#!/usr/bin/env bash
# Run only from a local checkout. Never reuse dist, sign for distribution, submit, or publish.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo 'Требуется Mac с Xcode.' >&2; exit 1; }
unset AMELIA_APP AMELIA_NOTARY_PROFILE AMELIA_NOTARY_KEYCHAIN AMELIA_SIGN_IDENTITY \
    AMELIA_TEAM_ID AMELIA_APP_PROFILE AMELIA_TUNNEL_PROFILE AMELIA_SPARKLE_PUBLIC_KEY AMELIA_SPARKLE_PRIVATE_KEY
export AMELIA_ENABLE_VPN=0 AMELIA_CHECK_VPN=1 AMELIA_CHECK_UPDATER=1 GOTOOLCHAIN=local
mkdir -p .build
target="$(mktemp -d "$PWD/.build/local-1.11.9.XXXXXXXX")"
printf 'Local workspace %s\n' "$target"
cp -R Config Core LICENSE Resources Scripts Sources Tests "$target/"
cd "$target"
(
    cd Core
    go mod download
    go mod verify
    go vet -mod=readonly .
    go test -mod=readonly -count=1 -timeout 60s -v .
)
bash Scripts/test-appcast.sh
bash Scripts/build-macos.sh
bash Scripts/test-macos.sh
for arch in arm64 x86_64; do
    slice=".build/macos/$arch"
    lipo "$slice/com.ameliajustamelia.macos.tunnel" -verify_arch "$arch"
    lipo "$slice/AmeliaCore.a" -verify_arch "$arch"
    go version -m "$slice/amelia-core" | grep -F 'cb0b20ee851d'
done
mkdir -p dist/screenshots
dist/Amelia.Net.app/Contents/MacOS/AmeliaNet --capture-fixtures "$PWD/dist/screenshots"
bash Scripts/package-dmg.sh
(cd dist && shasum -a 256 -c ./*.dmg.sha256)
mountpoint="$(mktemp -d)"
hdiutil attach -nobrowse -readonly -mountpoint "$mountpoint" dist/*.dmg
trap 'hdiutil detach "$mountpoint"; rmdir "$mountpoint"' EXIT
AMELIA_APP="$mountpoint/Amelia.Net.app" bash Scripts/test-macos.sh
printf 'Checked locally %s/dist\n' "$target"
