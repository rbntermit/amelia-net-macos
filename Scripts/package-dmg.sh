#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
app="$PWD/dist/Amelia.Net.app"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
suffix=
if [[ -d "$app/Contents/Library/SystemExtensions/com.ameliajustamelia.macos.tunnel.systemextension" ]]; then suffix=-vpn; fi
dmg="$PWD/dist/Amelia.Net-${version}-macOS-universal${suffix}.dmg"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT

codesign --verify --deep --strict "$app"
if [[ -n "${AMELIA_NOTARY_PROFILE:-}" ]]; then
    notary_args=(--keychain-profile "$AMELIA_NOTARY_PROFILE")
    if [[ -n "${AMELIA_NOTARY_KEYCHAIN:-}" ]]; then notary_args+=(--keychain "$AMELIA_NOTARY_KEYCHAIN"); fi
    ditto -c -k --keepParent "$app" "$temp/Amelia.zip"
    xcrun notarytool submit "$temp/Amelia.zip" "${notary_args[@]}" --wait
    xcrun stapler staple "$app"
fi
mkdir "$temp/image"
ditto "$app" "$temp/image/Amelia.Net.app"
ln -s /Applications "$temp/image/Applications"
hdiutil create -quiet -ov -format UDZO -fs HFS+ -volname 'Amelia.Net' -srcfolder "$temp/image" "$dmg"
if [[ -n "${AMELIA_SIGN_IDENTITY:-}" && "$AMELIA_SIGN_IDENTITY" != "-" ]]; then
    codesign --force --sign "$AMELIA_SIGN_IDENTITY" --timestamp "$dmg"
fi
if [[ -n "${AMELIA_NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$dmg" "${notary_args[@]}" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type execute --verbose=2 "$app"
fi
hdiutil verify "$dmg"
(cd dist && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")
