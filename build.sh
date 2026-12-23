#!/bin/bash
set -euo pipefail

source_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
inputs="$source_dir/build-inputs"
check_only=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) check_only=1; shift ;;
        --report)
            if [[ $# -lt 2 ]] || [[ ! -d "$2" ]]; then
                echo 'Specify an existing diagnostic report directory after --report.' >&2
                exit 2
            fi
            inputs=$(cd "$2" && pwd)
            shift 2
            ;;
        -h|--help)
            echo 'Usage: ./build.sh [--check] [--report <directory>]'
            echo 'The full build creates dist/CarPlay_Clock.zip.'
            exit 0
            ;;
        *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

case "$(uname -s)" in
    Darwin) default_sdk="$HOME/Library/Android/sdk" ;;
    Linux) default_sdk="$HOME/Android/Sdk" ;;
    *) echo 'Build on macOS or Linux.' >&2; exit 1 ;;
esac

if [[ -z "${LLVM_BIN:-}" ]]; then
    if command -v llvm-config-18 >/dev/null 2>&1; then
        LLVM_BIN=$(llvm-config-18 --bindir)
    elif [[ -x /usr/lib/llvm-18/bin/clang ]]; then
        LLVM_BIN=/usr/lib/llvm-18/bin
    elif command -v brew >/dev/null 2>&1; then
        llvm_prefix=$(brew --prefix llvm@18 2>/dev/null || true)
        LLVM_BIN="${llvm_prefix}/bin"
    else
        clang_path=$(command -v clang || true)
        LLVM_BIN=$(dirname "${clang_path:-/missing/clang}")
    fi
fi
export LLVM_BIN
export ANDROID_HOME=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$default_sdk}}
java_bin=${JAVA_HOME:+$JAVA_HOME/bin/}
sdk_tools="$ANDROID_HOME/build-tools/35.0.1"

# Check every required tool up front, before creating any build artifacts.
missing=0
for tool in curl zip unzip awk od wc tr install mktemp cmp cp mv chmod grep; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Missing host tool: $tool" >&2
        missing=1
    fi
done
if ! command -v shasum >/dev/null 2>&1 && ! command -v sha256sum >/dev/null 2>&1; then
    echo 'Missing SHA-256 tool: install shasum or sha256sum.' >&2
    missing=1
fi
for tool in clang ld.lld llvm-objcopy; do
    if [[ ! -x "$LLVM_BIN/$tool" ]]; then
        echo "Missing LLVM 18 tool: $LLVM_BIN/$tool (set LLVM_BIN)" >&2
        missing=1
    fi
done
for tool in java javac jar keytool; do
    if ! command -v "${java_bin}$tool" >/dev/null 2>&1; then
        echo "Missing JDK tool: ${java_bin}$tool (set JAVA_HOME or PATH)" >&2
        missing=1
    fi
done
for tool in aapt2 d8 zipalign apksigner; do
    if [[ ! -x "$sdk_tools/$tool" ]]; then
        echo "Missing Android SDK Build Tools 35.0.1: $sdk_tools/$tool" >&2
        missing=1
    fi
done
for file in "$ANDROID_HOME/platforms/android-35/android.jar" \
    "$sdk_tools/lib/d8.jar" "$sdk_tools/lib/apksigner.jar" \
    "$inputs/SHA256SUMS" "$inputs/libraries/libc.so" "$inputs/libraries/libaaudio.so" \
    "$source_dir/build-inputs/platform-tools.sha256"; do
    if [[ ! -r "$file" ]]; then
        echo "Missing build input: $file" >&2
        missing=1
    fi
done
[[ "$missing" == 0 ]] || exit 1

clang_version=$("$LLVM_BIN/clang" --version)
if ! printf '%s\n' "$clang_version" | grep -Eq 'clang version 18([.]|$)'; then
    echo "LLVM 18 is required. Detected: ${clang_version%%$'\n'*}" >&2
    exit 1
fi
javac_version=$("${java_bin}javac" -version 2>&1)
if [[ "$javac_version" =~ ^javac[[:space:]]+([0-9]+) ]]; then
    if [[ "${BASH_REMATCH[1]}" -lt 17 ]]; then
        echo "JDK 17 or newer is required. Detected: $javac_version" >&2
        exit 1
    fi
else
    echo "Could not identify the JDK version: $javac_version" >&2
    exit 1
fi

# Check the selected linker inputs in both check-only and build modes.
if command -v shasum >/dev/null 2>&1; then
    (cd "$inputs" && awk '$2 == "libraries/libc.so" || $2 == "libraries/libaaudio.so"' SHA256SUMS | shasum -a 256 -c)
else
    (cd "$inputs" && awk '$2 == "libraries/libc.so" || $2 == "libraries/libaaudio.so"' SHA256SUMS | sha256sum -c)
fi
for lib in libc.so libaaudio.so; do
    if ! awk -v file="libraries/$lib" '$2 == file {found=1} END {exit !found}' "$inputs/SHA256SUMS"; then
        echo "Missing checksum for $lib in $inputs/SHA256SUMS" >&2
        exit 1
    fi
done
printf 'LLVM: %s\nJDK: %s\nAndroid SDK: %s\nBuild inputs: %s\n' \
    "${clang_version%%$'\n'*}" "$javac_version" "$ANDROID_HOME" "$inputs"
echo 'All build requirements are available.'
[[ "$check_only" == 0 ]] || exit 0

mkdir -p "$source_dir/dist"
work=$(mktemp -d "$source_dir/dist/.build.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
package="$work/CarPlay_Clock"
mkdir -p "$package/bin/arm64"
cp -p "$source_dir/package/"* "$package/"

echo 'Building native ARM64 tools...'
"$source_dir/build-native.sh" "$inputs" "$package/bin/arm64"
echo 'Building and signing boot APK...'
"$source_dir/boot/build.sh" "$package/CarPlay_Clock_Boot.apk"
echo 'Preparing Android Platform-Tools for Windows, macOS and Linux...'
"$source_dir/fetch-platform-tools.sh" "$package/platform-tools"
echo 'Creating installation archive...'
(cd "$work" && zip -qr CarPlay_Clock.zip CarPlay_Clock)
unzip -tq "$work/CarPlay_Clock.zip"
mv -f "$work/CarPlay_Clock.zip" "$source_dir/dist/CarPlay_Clock.zip"
echo "Archive: $source_dir/dist/CarPlay_Clock.zip"
