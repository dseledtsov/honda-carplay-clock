#!/bin/bash
set -euo pipefail
if [[ $# != 1 ]]; then
    echo "Usage: $0 <output APK path>" >&2
    exit 2
fi
mkdir -p "$(dirname "$1")"
output="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "${BASH_SOURCE[0]}")"
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}
tools="$sdk/build-tools/35.0.1"
android_jar="$sdk/platforms/android-35/android.jar"
java_bin=${JAVA_HOME:+$JAVA_HOME/bin/}
[ -x "$tools/aapt2" ] && [ -f "$android_jar" ] || {
    echo 'Android SDK Platform 35 and Build Tools 35.0.1 required.' >&2
    exit 1
}
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/honda-clock-boot.XXXXXXXX")
trap 'rm -rf "$build_dir"' EXIT
mkdir -p "$build_dir/classes" "$build_dir/dex"
"$tools/aapt2" compile --dir res -o "$build_dir/resources.zip"
"$tools/aapt2" link -I "$android_jar" --manifest AndroidManifest.xml \
    -o "$build_dir/unsigned.apk" "$build_dir/resources.zip"
"${java_bin}javac" -encoding UTF-8 --release 8 -classpath "$android_jar" \
    -d "$build_dir/classes" src/ru/hondaconnect/carplayclock/*.java
"${java_bin}jar" cf "$build_dir/classes.jar" -C "$build_dir/classes" .
"$tools/d8" --lib "$android_jar" --min-api 26 --output "$build_dir/dex" "$build_dir/classes.jar"
(cd "$build_dir/dex" && zip -q "$build_dir/unsigned.apk" classes.dex)
"$tools/zipalign" -f -p 4 "$build_dir/unsigned.apk" "$build_dir/aligned.apk"
key=.signing/clock.p12
if [ ! -f "$key" ]; then
    (umask 077; mkdir -p .signing
     "${java_bin}keytool" -genkeypair -keystore "$key" -storetype PKCS12 \
       -storepass android -alias carplay-clock -keyalg RSA -keysize 2048 \
       -validity 10000 -dname 'CN=Honda CarPlay Clock')
fi
"$tools/apksigner" sign --ks "$key" --ks-pass pass:android --ks-key-alias carplay-clock \
    --out "$build_dir/CarPlay_Clock_Boot.apk" "$build_dir/aligned.apk"
"$tools/apksigner" verify "$build_dir/CarPlay_Clock_Boot.apk"
install -m 644 "$build_dir/CarPlay_Clock_Boot.apk" "$output"
