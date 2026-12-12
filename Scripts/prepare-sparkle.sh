#!/usr/bin/env bash
set -euo pipefail

destination="${1:?Sparkle extraction directory required}"
cd "$(dirname "$0")/.."
version=2.10.1
digest=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
name="Sparkle-$version.tar.xz"
archive="$PWD/.build/$name"

mkdir -p .build "$destination"
verify() { printf '%s  %s\n' "$digest" "$1" | shasum -a 256 --check --status; }
if [[ ! -f "$archive" ]] || ! verify "$archive"; then
    temp="$(mktemp "$PWD/.build/sparkle.XXXXXXXX")"
    trap 'rm -f -- "$temp"' EXIT
    curl --fail --silent --show-error --location --retry 3 --proto '=https' --proto-redir '=https' \
        --output "$temp" "https://github.com/sparkle-project/Sparkle/releases/download/$version/$name"
    verify "$temp" || { echo "Sparkle archive checksum mismatch." >&2; exit 1; }
    mv -f "$temp" "$archive"
fi

tar -xf "$archive" -C "$destination"
test -f "$destination/Sparkle.framework/Sparkle"
test -x "$destination/bin/generate_appcast"
