#!/bin/bash
set -euo pipefail

if [[ $# != 1 ]]; then
    echo "Usage: $0 <platform-tools output directory>" >&2
    exit 2
fi
source_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
output=$1
cache=${ADB_CACHE_DIR:-"$source_dir/.cache/platform-tools"}
mkdir -p "$cache" "$output"
base_url=https://dl.google.com/android/repository

sha256() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        sha256sum "$1" | awk '{print $1}'
    fi
}

download=""
trap 'if [[ -n "$download" ]]; then rm -f -- "$download"; fi' EXIT
while read -r expected archive; do
    cached="$cache/$archive"
    if [[ -f "$cached" ]] && [[ "$(sha256 "$cached")" == "$expected" ]]; then
        echo "Using verified cache: $archive"
    else
        echo "Downloading $archive"
        download=$(mktemp "$cache/.download.XXXXXXXX")
        if ! curl --fail --location --retry 2 --connect-timeout 15 --max-time 180 \
            "$base_url/$archive" --output "$download"; then
            echo "Download failed: $base_url/$archive" >&2
            exit 1
        fi
        if [[ "$(sha256 "$download")" != "$expected" ]]; then
            echo "SHA-256 mismatch for $archive" >&2
            exit 1
        fi
        mv -f "$download" "$cached"
        download=""
    fi

    case "$archive" in
        *-darwin.zip) platform=macos; files=(adb NOTICE.txt) ;;
        *-linux.zip) platform=linux; files=(adb NOTICE.txt) ;;
        *-win.zip) platform=windows; files=(adb.exe AdbWinApi.dll AdbWinUsbApi.dll NOTICE.txt) ;;
        *) echo "Unknown platform-tools archive: $archive" >&2; exit 1 ;;
    esac
    destination="$output/$platform"
    mkdir -p "$destination"
    for file in "${files[@]}"; do
        unzip -p "$cached" "platform-tools/$file" > "$destination/$file"
        chmod 644 "$destination/$file"
    done
    if [[ "$platform" != windows ]]; then
        chmod 755 "$destination/adb"
    fi
done < "$source_dir/build-inputs/platform-tools.sha256"
