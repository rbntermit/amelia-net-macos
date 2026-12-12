#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
tag="${1:?Release tag required}"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
version="${tag#v}"
private_key="${AMELIA_SPARKLE_PRIVATE_KEY:?Sparkle signing key required}"
unset AMELIA_SPARKLE_PRIVATE_KEY

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
bash Scripts/prepare-sparkle.sh "$work/sparkle"
generate="$work/sparkle/bin/generate_appcast"
sign="$work/sparkle/bin/sign_update"
prefix="https://github.com/rbntermit/amelia-net-macos/releases/download/$tag/"

for suffix in "" "-vpn"; do
    name="Amelia.Net-$version-macOS-universal$suffix.dmg"
    if [[ -n "$suffix" && ! -f "dist/$name" ]]; then continue; fi
    feed="appcast$suffix.xml"
    input="$work/archive$suffix"
    mkdir "$input"
    cp "dist/$name" "$input/$name"

    # Keep the exported signing key out of command arguments and tool output.
    if ! printf '%s\n' "$private_key" |
        "$generate" --ed-key-file - --maximum-deltas 0 --download-url-prefix "$prefix" "$input" \
            >"$work/generate.log" 2>&1; then
        echo "Sparkle could not generate the signed $feed." >&2
        exit 1
    fi
    if ! printf '%s\n' "$private_key" |
        "$sign" --ed-key-file - --verify "$input/$feed" >"$work/verify.log" 2>&1; then
        echo "The $feed signature could not be verified." >&2
        exit 1
    fi
    enclosure="$(/usr/bin/xmllint --nonet --xpath 'string(/rss/channel/item/enclosure/@url)' "$input/$feed")"
    signature="$(/usr/bin/xmllint --nonet --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$input/$feed")"
    if [[ "$enclosure" != "$prefix$name" || ! "$signature" =~ ^[A-Za-z0-9+/]{86}==$ ]]; then
        echo "The $feed does not contain a signed DMG. Check the Sparkle key in the application." >&2
        exit 1
    fi
    cp "$input/$feed" "dist/$feed"
done
