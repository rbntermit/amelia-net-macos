#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
root="$(pwd)"
work="$root/.build/macos"
dist="$root/dist"
app="$dist/Amelia.Net.app"
tunnel_id="com.ameliajustamelia.macos.tunnel"
extension="$app/Contents/Library/SystemExtensions/$tunnel_id.systemextension"
deployment="13.0"
identity="${AMELIA_SIGN_IDENTITY:--}"
public_key="${AMELIA_SPARKLE_PUBLIC_KEY:-}"
export MACOSX_DEPLOYMENT_TARGET="$deployment"
export GOTOOLCHAIN=local
export LC_ALL=C

if [[ "$(uname -s)" != Darwin ]]; then
    echo "Use a macOS host with Xcode command line tools." >&2
    exit 1
fi
sdk="$(xcrun --sdk macosx --show-sdk-path)"
if [[ "$(go env GOVERSION)" != go1.27.4 ]]; then
    echo "Go 1.27.4 is required." >&2
    exit 1
fi
if [[ "${AMELIA_ENABLE_VPN:-0}" == 1 ]]; then
    : "${AMELIA_TEAM_ID:?Developer ID team ID required}"
    : "${AMELIA_APP_PROFILE:?App provisioning profile required}"
    : "${AMELIA_TUNNEL_PROFILE:?System extension provisioning profile required}"
    [[ "$identity" != "-" && "$AMELIA_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]
fi
if [[ -n "$public_key" ]]; then
    if [[ "$identity" == "-" || ! "$public_key" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
        echo "Automatic updates require Developer ID signing and a Sparkle public key." >&2
        exit 1
    fi
fi

mkdir -p "$work" "$dist"
# Build into a fresh staging directory so a proxy-only build cannot inherit an old extension.
staging="$(mktemp -d "$work/stage.XXXXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
bundle="$staging/Amelia.Net.app"
mac="$bundle/Contents/MacOS"
resources="$bundle/Contents/Resources"
mkdir -p "$mac" "$resources"
cp Config/App-Info.plist "$bundle/Contents/Info.plist"
cp Resources/amelia_watermark.png Resources/ic_amelia_logo.png "$resources/"
cp -R Resources/geo "$resources/geo"
cp LICENSE "$resources/Amelia-LICENSE.txt"
sparkle="$staging/sparkle"
swift_args=(-swift-version 5 -O -parse-as-library)
if [[ -n "$public_key" || "${AMELIA_CHECK_UPDATER:-0}" == 1 ]]; then
    channel=proxy
    if [[ "${AMELIA_ENABLE_VPN:-0}" == 1 ]]; then channel=vpn; fi
    bash Scripts/build-sparkle.sh "$sparkle" "$channel"
    swift_args+=(-D AMELIA_SPARKLE -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
    mkdir -p "$bundle/Contents/Frameworks"
    ditto "$sparkle/Sparkle.framework" "$bundle/Contents/Frameworks/Sparkle.framework"
    cp "$sparkle/LICENSE" "$resources/Sparkle-LICENSE.txt"
fi
if [[ -n "$public_key" ]]; then
    feed=appcast.xml
    if [[ "${AMELIA_ENABLE_VPN:-0}" == 1 ]]; then feed=appcast-vpn.xml; fi
    plist="$bundle/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $public_key" \
        -c "Add :SUFeedURL string https://sub.ameliajustamelia.com:9443/app/macos/$feed" \
        -c 'Add :SUShowReleaseNotes bool false' -c 'Add :SUEnableAutomaticChecks bool true' -c 'Add :SUAutomaticallyUpdate bool false' \
        -c 'Add :SUVerifyUpdateBeforeExtraction bool true' -c 'Add :SURequireSignedFeed bool true' \
        -c 'Add :SUSignedFeedFailureExpirationInterval integer 0' "$plist"
fi
(
    cd Core
    xray="$(go list -mod=readonly -f '{{.Dir}}' -m github.com/xtls/xray-core)"
    if [[ -z "$xray" || ! -f "$xray/LICENSE" ]]; then
        go mod download github.com/xtls/xray-core
        xray="$(go list -mod=readonly -f '{{.Dir}}' -m github.com/xtls/xray-core)"
    fi
    cp "$xray/LICENSE" "$resources/Xray-LICENSE.txt"
)

icons="$staging/AmeliaNet.iconset"
mkdir -p "$icons"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Resources/ic_amelia_logo.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    retina="$((size * 2))"
    sips -z "$retina" "$retina" Resources/ic_amelia_logo.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$resources/AmeliaNet.icns"

shared=(Sources/Shared/*.swift)
for arch in arm64 x86_64; do
    goarch="$arch"
    [[ "$arch" != x86_64 ]] || goarch=amd64
    slice="$work/$arch"
    mkdir -p "$slice"
    (
        cd Core
        CGO_ENABLED=0 GOOS=darwin GOARCH="$goarch" go build -mod=readonly -trimpath \
            -ldflags '-s -w -buildid=' -o "$slice/amelia-core" .
    )
    xcrun swiftc "${swift_args[@]}" -target "$arch-apple-macos$deployment" \
        -module-name AmeliaNet "${shared[@]}" Sources/App/*.swift -o "$slice/AmeliaNet"
    xcrun swiftc -swift-version 5 -O -target "$arch-apple-macos$deployment" -module-name AmeliaWatchdog \
        Sources/Shared/Subscription.swift Sources/Shared/ProfileRole.swift Sources/Shared/ProfileConfig.swift Sources/Shared/Storage.swift Sources/Shared/SystemProxy.swift \
        Sources/Watchdog/main.swift -o "$slice/amelia-proxy-watchdog"
    if [[ "${AMELIA_ENABLE_VPN:-0}" == 1 || "${AMELIA_CHECK_VPN:-0}" == 1 ]]; then
        (
            cd Core
            CC="$(xcrun --find clang)" CGO_ENABLED=1 GOOS=darwin GOARCH="$goarch" \
                CGO_CFLAGS="-arch $arch -isysroot '$sdk' -mmacosx-version-min=$deployment" \
                CGO_LDFLAGS="-arch $arch -isysroot '$sdk' -mmacosx-version-min=$deployment" \
                go build -mod=readonly -trimpath -tags amelia_network_extension -buildmode=c-archive \
                -o "$slice/AmeliaCore.a" .
        )
        xcrun swiftc -swift-version 5 -O -target "$arch-apple-macos$deployment" -module-name AmeliaPacketTunnel \
            -import-objc-header Sources/Tunnel/CoreBridge.h Sources/Shared/ProfileRole.swift Sources/Tunnel/*.swift "$slice/AmeliaCore.a" \
            -framework Security -framework CoreFoundation -framework SystemConfiguration \
            -lresolv -o "$slice/$tunnel_id"
    fi
done

sign() {
    if [[ "$identity" == "-" ]]; then codesign --force --sign - "$@"
    else codesign --force --sign "$identity" --timestamp --options runtime "$@"; fi
}

for name in AmeliaNet amelia-core amelia-proxy-watchdog; do
    lipo -create "$work/arm64/$name" "$work/x86_64/$name" -output "$mac/$name"
    lipo "$mac/$name" -verify_arch arm64 x86_64
done
sign "$mac/amelia-core"
sign "$mac/amelia-proxy-watchdog"
framework="$bundle/Contents/Frameworks/Sparkle.framework"
if [[ -d "$framework" ]]; then
    framework_version="$framework/Versions/Current"
    for service in "$framework_version"/XPCServices/*.xpc; do
        if [[ -d "$service" ]]; then sign "$service"; fi
    done
    sign "$framework_version/Autoupdate"
    sign "$framework_version/Updater.app"
    sign "$framework"
fi

if [[ "${AMELIA_ENABLE_VPN:-0}" == 1 ]]; then
    tunnel="$bundle/Contents/Library/SystemExtensions/$tunnel_id.systemextension/Contents"
    mkdir -p "$tunnel/MacOS" "$tunnel/Resources"
    sed "s/TEAMID/$AMELIA_TEAM_ID/g" Config/Tunnel-Info.plist > "$tunnel/Info.plist"
    cp -R Resources/geo "$tunnel/Resources/geo"
    cp "$AMELIA_APP_PROFILE" "$bundle/Contents/embedded.provisionprofile"
    cp "$AMELIA_TUNNEL_PROFILE" "$tunnel/embedded.provisionprofile"
    sed "s/TEAMID/$AMELIA_TEAM_ID/g" Config/Tunnel.entitlements > "$staging/tunnel.entitlements"
    sed "s/TEAMID/$AMELIA_TEAM_ID/g" Config/App-VPN.entitlements > "$staging/app.entitlements"
    lipo -create "$work/arm64/$tunnel_id" "$work/x86_64/$tunnel_id" -output "$tunnel/MacOS/$tunnel_id"
    lipo "$tunnel/MacOS/$tunnel_id" -verify_arch arm64 x86_64
    sign --entitlements "$staging/tunnel.entitlements" "${tunnel%/Contents}"
    sign --entitlements "$staging/app.entitlements" "$bundle"
else
    sign "$bundle"
fi
codesign --verify --deep --strict "$bundle"
/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$bundle/Contents/Info.plist"
ditto "$bundle" "$staging/verified.app"
if [[ -d "$app" ]]; then
    # The destination is the fixed app bundle in the project-owned dist folder.
    rm -rf -- "$app"
fi
mv "$staging/verified.app" "$app"
if [[ "${AMELIA_ENABLE_VPN:-0}" == 1 ]]; then codesign --verify --strict "$extension"; fi
printf 'Built %s\n' "$app"
