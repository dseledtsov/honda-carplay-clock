#!/bin/bash
set -euo pipefail
if [[ $# != 2 ]]; then
    echo "Usage: $0 <build inputs or report directory> <output directory>" >&2
    exit 2
fi
inputs=$(cd "$1" && pwd)
mkdir -p "$2"
output=$(cd "$2" && pwd)
cd "$(dirname "${BASH_SOURCE[0]}")"

llvm=${LLVM_BIN:?Set LLVM_BIN or run build.sh}
build=$(mktemp -d "${TMPDIR:-/tmp}/honda-clock-build.XXXXXXXX")
trap 'rm -rf -- "$build"' EXIT
for lib in libc.so libaaudio.so; do
    expected=$(awk -v file="libraries/$lib" '$2 == file { print $1; exit }' "$inputs/SHA256SUMS")
    if command -v shasum >/dev/null 2>&1; then
        actual=$(shasum -a 256 "$inputs/libraries/$lib" | awk '{print $1}')
    else
        actual=$(sha256sum "$inputs/libraries/$lib" | awk '{print $1}')
    fi
    [[ -n "$expected" && "$actual" = "$expected" ]] || {
        echo "Missing or invalid $lib in $inputs." >&2
        exit 1
    }
    cp "$inputs/libraries/$lib" "$build/$lib"
done

flags=(--target=aarch64-linux-android31 -ffreestanding -O2 -Wall -Wextra -Werror
       -fPIE -mno-outline-atomics -fno-stack-protector -ffunction-sections -fdata-sections)
"$llvm/clang" --target=aarch64-linux-android31 -c src/start.S -o "$build/entry.o"
"$llvm/clang" "${flags[@]}" -c src/start.c -o "$build/start.o"
"$llvm/clang" --target=aarch64-linux-android31 -c src/media-rate.S -o "$build/media.o"
"$llvm/llvm-objcopy" -O binary --only-section=.text "$build/media.o" "$build/media.bin"

[[ "$(wc -c < "$build/media.bin" | tr -d ' ')" = 76 ]]
[[ "$(od -An -tx1 -j 68 -N 4 "$build/media.bin" | tr -d ' \n')" = a16e9552 ]]
[[ "$(od -An -tx1 -j 72 -N 4 "$build/media.bin" | tr -d ' \n')" = 7effff17 ]]
{
    printf 'static const unsigned char media_rate_code[80] = {\n'
    od -An -v -tx1 "$build/media.bin" | awk '{ for (i=1; i<=NF; i++) printf "0x%s, ", $i; print "" }'
    printf '0x00, 0x00, 0x00, 0x00\n};\n'
} > "$build/media_rate_code.h"
for name in patch probe; do
    "$llvm/clang" "${flags[@]}" -I "$build" -c "src/$name.c" -o "$build/$name.o"
    libraries=("$build/libc.so")
    [[ "$name" != probe ]] || libraries+=("$build/libaaudio.so")
    "$llvm/ld.lld" -pie --dynamic-linker=/system/bin/linker64 --entry=_start --gc-sections \
        -o "$build/honda-clock-$name" "$build/entry.o" "$build/start.o" "$build/$name.o" "${libraries[@]}"
    install -m 755 "$build/honda-clock-$name" "$output/honda-clock-$name"
done
