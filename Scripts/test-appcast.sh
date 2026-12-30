#!/usr/bin/env bash
# Offline fixture after obtaining the pinned tooling. No release key or Keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
bash Scripts/prepare-sparkle.sh "$work/tool"
sign="$work/tool/bin/sign_update"
openssl rand -base64 32 > "$work/fixture.key"
for suffix in "" "-vpn"; do
    name="Amelia.Net-1.2.3-macOS-universal$suffix.dmg"
    payload="$work/$name"
    feed="$work/appcast$suffix.xml"
    printf 'test bytes only\n' > "$payload"
    signature="$("$sign" --ed-key-file "$work/fixture.key" -p "$payload")"
    "$sign" --ed-key-file "$work/fixture.key" --verify "$payload" "$signature"
    cat > "$feed" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
<channel><title>Local test</title><item><title>1.2.3</title>
<sparkle:version>123</sparkle:version><sparkle:shortVersionString>1.2.3</sparkle:shortVersionString>
<enclosure url="https://sub.ameliajustamelia.com:9443/app/macos/$name" length="$(stat -f %z "$payload")" sparkle:edSignature="$signature" type="application/octet-stream"/>
</item></channel></rss>
XML
    "$sign" --ed-key-file "$work/fixture.key" "$feed" >/dev/null
    "$sign" --ed-key-file "$work/fixture.key" --verify "$feed"
    sed 's/Local test/Edited test/' "$feed" > "$work/edited.xml"
    if "$sign" --ed-key-file "$work/fixture.key" --verify "$work/edited.xml" >/dev/null 2>&1; then exit 1; fi
    printf 'changed' >> "$payload"
    if "$sign" --ed-key-file "$work/fixture.key" --verify "$payload" "$signature" >/dev/null 2>&1; then exit 1; fi
done
printf 'PASS local signature fixtures and tamper rejection\n'
