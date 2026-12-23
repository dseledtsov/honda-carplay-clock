#!/bin/bash
set -euo pipefail

source_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "Usage: $0 <reference ZIP> [built ZIP]" >&2
    exit 2
fi
reference=$1
built=${2:-"$source_dir/dist/CarPlay_Clock.zip"}
for archive in "$reference" "$built"; do
    [[ -f "$archive" ]] || { echo "Missing archive: $archive" >&2; exit 1; }
done
case "$(uname -s)" in
    Darwin) default_sdk="$HOME/Library/Android/sdk" ;;
    Linux) default_sdk="$HOME/Android/Sdk" ;;
    *) echo 'Compare on macOS or Linux.' >&2; exit 1 ;;
esac
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$default_sdk}}
apksigner="$sdk/build-tools/35.0.1/apksigner"
[[ -x "$apksigner" ]] || { echo "Missing APK signature verifier: $apksigner" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/honda-clock-compare.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/reference" "$work/built"
unzip -q "$reference" -d "$work/reference"
unzip -q "$built" -d "$work/built"
for tree in reference built; do
    (cd "$work/$tree" && find . -type f | LC_ALL=C sort) > "$work/$tree.files"
done
diff -u "$work/reference.files" "$work/built.files"

differences=0
while IFS= read -r file; do
    if [[ "$file" == './CarPlay_Clock/CarPlay_Clock_Boot.apk' ]]; then
        continue
    fi
    if ! cmp -s "$work/reference/$file" "$work/built/$file"; then
        echo "File differs: $file" >&2
        differences=1
    fi
    if { [[ -x "$work/reference/$file" ]] && [[ ! -x "$work/built/$file" ]]; } ||
        { [[ ! -x "$work/reference/$file" ]] && [[ -x "$work/built/$file" ]]; }; then
        echo "Executable permission differs: $file" >&2
        differences=1
    fi
done < "$work/reference.files"
[[ "$differences" == 0 ]] || exit 1
echo 'All installer scripts, native binaries, ADB files and README match the reference.'

for tree in reference built; do
    apk="$work/$tree/CarPlay_Clock/CarPlay_Clock_Boot.apk"
    "$apksigner" verify --print-certs "$apk" > "$work/$tree.certificates"
    awk '/Signer #[0-9]+ certificate SHA-256 digest:/ {print $NF}' "$work/$tree.certificates" > "$work/$tree.cert-sha256"
    [[ -s "$work/$tree.cert-sha256" ]] || { echo "No signer digest: $apk" >&2; exit 1; }
    mkdir -p "$work/$tree.apk"
    unzip -q "$apk" -d "$work/$tree.apk"
done
diff -u "$work/reference.cert-sha256" "$work/built.cert-sha256"
diff -r -x META-INF "$work/reference.apk" "$work/built.apk"
echo "APK payload and signer match: $(cat "$work/built.cert-sha256")"
if cmp -s "$work/reference/CarPlay_Clock/CarPlay_Clock_Boot.apk" "$work/built/CarPlay_Clock/CarPlay_Clock_Boot.apk"; then
    echo 'APK files are byte-identical.'
else
    echo 'APK container differs; executable content, resources and signing certificate are identical.'
fi
echo 'Reference comparison passed.'
