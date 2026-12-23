#!/system/bin/sh
# Shared installer. Executed as Android shell by ADB on every host OS.
set -eu
stage="$1"
shift
base=/data/local/tmp/honda-carplay-clock
app=ru.hondaconnect.carplayclock
component="$app/$app.ClockAccessibility"
appfiles="/data/user_de/0/$app/files"
expected=5fb363411735cbf35d2cae3573d39d4ae1b104dc3a00342c8d4e2b7f9ece05da
case "$stage" in /data/local/tmp/honda-clock-staging-*) ;; *) exit 2 ;; esac
[ -d "$stage" ]
report="$stage/report"
mkdir -p "$report/libraries"
previous_services=""
previous_accessibility=""
services_changed=0
success=0
phase=arguments

normalized_services() {
    printf '%s\n' "$1" | tr ':' '\n' | awk '
        NF && $0 != "null" {
            split($0, p, "/")
            if (substr(p[2], 1, 1) == ".") p[2] = p[1] p[2]
            component = p[1] "/" p[2]
            if (!seen[component]++) print component
        }'
}

cleanup() {
    code=$?
    if [ "$success" = 1 ] && [ "$code" = 0 ]; then phase=completed; fi
    if [ "$success" -ne 1 ] && [ "$services_changed" = 1 ]; then
        # Roll back only our own registration. Retain the current entries from
        # all other applications, including changes made during installation.
        current=$(settings get secure enabled_accessibility_services)
        own_before=0
        normalized_services "$previous_services" | grep -Fxq "$component" && own_before=1
        restored="$current"
        if [ "$own_before" = 1 ]; then
            if ! normalized_services "$current" | grep -Fxq "$component"; then
                [ "$current" != null ] || current=""
                restored="${current:+$current:}$component"
            fi
        elif normalized_services "$current" | grep -Fxq "$component"; then
            restored=$(printf '%s\n' "$current" | tr ':' '\n' |
                awk -v full="$component" -v short="$app/.ClockAccessibility" '
                NF && $0 != full && $0 != short { printf "%s%s", sep, $0; sep=":" }')
        fi
        if [ "$restored" != "$current" ]; then
            if [ -z "$restored" ] && [ "$previous_services" = null ]; then
                settings delete secure enabled_accessibility_services || true
            else
                settings put secure enabled_accessibility_services "$restored" || true
            fi
            if [ -z "$restored" ]; then
                case "$previous_accessibility" in
                    null) settings delete secure accessibility_enabled || true ;;
                    *) settings put secure accessibility_enabled "$previous_accessibility" || true ;;
                esac
            fi
        fi
    fi
    printf 'exit_code=%s\ncompleted=%s\nphase=%s\nfinished_at=%s\n' "$code" "$success" "$phase" "$(date)" > "$report/result.txt"
    rm -f "$stage"/root.key "$stage"/root-call.sh \
        "$stage"/probe "$stage"/patch "$stage"/run.sh "$stage"/watchdog.sh \
        "$stage"/control.sh "$stage"/boot.sh "$stage"/device-install.sh \
        "$stage"/CarPlay_Clock_Boot.apk "$stage"/install-device.sh
    unset password
    exit "$code"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
umask 077

mode=install
rate=""
case "${1:-}" in
    --rate) [ "$#" = 2 ] || exit 2; rate="$2" ;;
    --status|--disable|--enable|--diagnose) [ "$#" = 1 ] || exit 2; mode=${1#--} ;;
    '') [ "$#" = 0 ] || exit 2 ;;
    *) echo "Usage: <serial> [--rate Hz|--status|--disable|--enable|--diagnose]" >&2; exit 2 ;;
esac
# Root credential for the supported Honda firmware, supplied by the owner.
password='HSAE2hmct!!'

# Each root operation executes a small shell script. The password stays in stdin.
root() {
    printf '%s\n' "$1" > "$stage/root-call.sh"
    result=$(printf '%s\n' "$password" | su root /system/bin/sh -c \
        "/system/bin/sh $stage/root-call.sh; rc=\$?; echo __CLOCK_RC__:\$rc; exit \$rc") || true
    if ! printf '%s\n' "$result" | grep -Fxq '__CLOCK_RC__:0'; then
        printf '%s\n' "$result" >&2
        echo "Root operation failed." >&2
        return 1
    fi
    printf '%s\n' "$result" | sed '/^__CLOCK_RC__:0$/d'
}

collect_binary() {
    source="$1"
    name="$2"
    if [ ! -r "$source" ]; then
        printf 'UNAVAILABLE\t%s\t%s\n' "$name" "$source" >> "$report/libraries.tsv"
        return 0
    fi
    if ! cp "$source" "$report/libraries/$name"; then
        printf 'COPY_FAILED\t%s\t%s\n' "$name" "$source" >> "$report/libraries.tsv"
        return 0
    fi
    source_hash=$(sha256sum "$source" | awk '{print $1}')
    copied_hash=$(sha256sum "$report/libraries/$name" | awk '{print $1}')
    if [ "$source_hash" != "$copied_hash" ]; then
        echo "Hash mismatch during analysis file capture: $source" >&2
        rm -f "$report/libraries/$name"
        return 1
    fi
    printf '%s\t%s\t%s\n' "$source_hash" "$name" "$source" >> "$report/libraries.tsv"
    printf '%s  libraries/%s\n' "$source_hash" "$name" >> "$report/SHA256SUMS"
}

collect_report() {
    {
        echo "report_version=2"
        echo "mode=$mode"
        echo "date=$(date)"
        uname -a
        for key in ro.build.fingerprint ro.vendor.build.fingerprint ro.build.id \
            ro.build.product ro.product.board ro.build.version.release \
            ro.build.version.sdk ro.build.version.incremental ro.product.cpu.abilist \
            ro.hardware ro.hardware.audio hsae.a2b.enable; do
            printf '%s=%s\n' "$key" "$(getprop "$key")"
        done
        printf 'boot_id=%s\n' "$(cat /proc/sys/kernel/random/boot_id)"
        printf 'boot_completed=%s\n' "$(getprop sys.boot_completed)"
        printf 'carplay_package_path=%s\n' "$(pm path com.hsae.carplay)"
        dumpsys package com.hsae.carplay | grep -E 'versionCode=|versionName=' || true
        echo "expected_library_sha256=$expected"
        sha256sum "$stage/probe" "$stage/patch" "$stage/CarPlay_Clock_Boot.apk"
        echo "active_audio_threads:"
        dumpsys media.audio_flinger | awk '/^Output thread / || /Sample rate:/ {print}'
    } > "$report/device.txt"
    cat /proc/asound/cards /proc/asound/pcm > "$report/alsa.txt" 2>&1 || true
    printf 'sha256\tfile\tsource\n' > "$report/libraries.tsv"
    : > "$report/SHA256SUMS"
    collect_binary /system/lib64/libcarplay.so libcarplay.so
    collect_binary /system/lib64/libAirPlay.so libAirPlay.so
    collect_binary /system/lib64/libaaudio.so libaaudio.so
    collect_binary /apex/com.android.runtime/lib64/bionic/libc.so libc.so
    for path in /vendor/lib64/hw/audio.primary.*.so /vendor/lib/hw/audio.primary.*.so; do
        [ -f "$path" ] || continue
        case "$path" in */lib64/*) prefix=arm64- ;; *) prefix=arm32- ;; esac
        collect_binary "$path" "$prefix${path##*/}"
    done
    for path in /vendor/etc/audio_policy_configuration*.xml /vendor/etc/audio_platform_info*.xml; do
        [ -f "$path" ] || continue
        collect_binary "$path" "${path##*/}"
    done
    echo "Captured diagnostic files and library checksums."
}

if [ "$mode" = install ] || [ "$mode" = diagnose ]; then
    phase=collect_report
    collect_report
fi
phase=root_access
root 'id -u' | grep -Fxq 0 || { echo "Root access is required." >&2; exit 1; }

save_accessibility() {
    previous_services=$(settings get secure enabled_accessibility_services)
    previous_accessibility=$(settings get secure accessibility_enabled)
    printf '%s\n' "$previous_services" > "$report/accessibility.before.txt"
    services_changed=1
}

verify_accessibility() {
    current=$(settings get secure enabled_accessibility_services)
    printf '%s\n' "$current" > "$report/accessibility.after.txt"
    enabled=$(normalized_services "$current")
    for service in $(normalized_services "$previous_services"); do
        printf '%s\n' "$enabled" | grep -Fxq "$service" || {
            echo "Previously enabled accessibility service disappeared: $service" >&2
            return 1
        }
    done
    printf '%s\n' "$enabled" | grep -Fxq "$component"
    echo "Previously enabled accessibility services preserved."
}

enable_accessibility() {
    services=$(settings get secure enabled_accessibility_services)
    case ":$services:" in
        *":$component:"*|*":$app/.ClockAccessibility:"*) ;;
        *)
            [ "$services" = null ] && services=""
            settings put secure enabled_accessibility_services "${services:+$services:}$component"
            ;;
    esac
    settings put secure accessibility_enabled 1
    cmd deviceidle whitelist +"$app" >/dev/null
    appops set "$app" RUN_IN_BACKGROUND allow
    appops set "$app" RUN_ANY_IN_BACKGROUND allow
}

case "$mode" in
    status) phase=status; root "sh $base/control.sh status"; success=1; exit 0 ;;
    disable)
        phase=disable
        root "rm -f $appfiles/enabled; sh $base/control.sh disable"
        success=1; exit 0 ;;
    enable)
        phase=enable
        save_accessibility
        root "touch $appfiles/enabled; chown \$(stat -c '%u:%g' $appfiles) $appfiles/enabled; chmod 600 $appfiles/enabled; chcon \$(ls -Zd $appfiles | cut -d ' ' -f1) $appfiles/enabled; touch $base/enabled; sh $base/boot.sh"
        enable_accessibility
        verify_accessibility
        success=1; exit 0 ;;
esac

phase=compatibility
[ "$(getprop ro.build.product)" = honda_3ya ] || { echo "Unsupported head unit."; exit 1; }
[ "$(getprop hsae.a2b.enable)" = true ] || { echo "Unsupported audio configuration."; exit 1; }
case "$(getprop ro.product.cpu.abilist)" in *arm64-v8a*) ;; *) echo "Unsupported processor ABI."; exit 1 ;; esac
actual=$(sha256sum /system/lib64/libcarplay.so | awk '{print $1}')
printf 'library_sha256=%s\nexpected_sha256=%s\n' "$actual" "$expected" > "$report/calibration.txt"
if [ "$actual" != "$expected" ]; then
    echo "Unsupported libcarplay.so SHA-256: $actual. Collecting calibration for offline analysis."
fi
chmod 755 "$stage/probe"

measure() {
    label="$1"
    requested="$2"
    log="$report/$label.log"
    echo "Measuring silent AAudio at $requested Hz (25 seconds)..." >&2
    timeout -k 2s 32s "$stage/probe" "$requested" 25 >"$log" 2>&1 &
    pid=$!
    started=0
    for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
        if grep -q '^STARTED ' "$log"; then started=1; break; fi
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
    done
    if [ "$started" = 0 ]; then
        wait "$pid" || true
        cat "$log" >&2
        return 1
    fi
    pcm=$(root 'cat /proc/asound/card0/pcm0p/sub0/hw_params') || { wait "$pid" || true; return 1; }
    printf '%s\n' "$pcm" > "$report/$label-pcm.txt"
    if ! printf '%s\n' "$pcm" | grep -Eq '^rate: 44100 '; then
        wait "$pid" || true
        echo "Unexpected physical PCM rate." >&2
        return 1
    fi
    sleep 10
    pcm_mid=$(root 'cat /proc/asound/card0/pcm0p/sub0/hw_params') || { wait "$pid" || true; return 1; }
    printf '%s\n' "$pcm_mid" > "$report/$label-pcm-mid.txt"
    if ! printf '%s\n' "$pcm_mid" | grep -Eq '^rate: 44100 '; then
        wait "$pid" || true
        echo "Physical PCM rate changed during measurement." >&2
        return 1
    fi
    wait "$pid" || { cat "$log" >&2; return 1; }
    cat "$log" >&2
    awk '/^MEASURED_HZ=/ && /XRUNS=0$/ {
        sub("MEASURED_HZ=", "", $1)
        if ($1 > 40000 && $1 < 50000) { print $1; found=1 }
    } END { if (!found) exit 1 }' "$log"
}
phase=baseline_measurement
measured=$(measure baseline 44100)
phase=correction_selection
calculated=$(awk -v measured="$measured" 'BEGIN { printf "%d", int(44100*44100/measured+0.5) }')
rate_source=calculated
if [ -z "$rate" ]; then
    rate=$calculated
    # Repeated measurements may round to adjacent integer rates. Preserve an
    # active correction with the same patch binary if it still passes the
    # independent corrected-stream measurement below.
    if [ "$mode" = install ]; then
        existing_rate=$(root "if [ -f $base/enabled ] && cmp -s $base/patch $stage/patch; then cat $base/rate; fi")
        case "$existing_rate" in
            ''|*[!0-9]*) ;;
            *)
                if [ "$existing_rate" -ge 43439 ] && [ "$existing_rate" -le 44761 ]; then
                    rate=$existing_rate
                    rate_source=existing
                fi
                ;;
        esac
    fi
else
    rate_source=explicit
fi
{
    echo 'nominal_hz=44100'
    echo 'formula=round(44100*44100/measured_baseline_hz)'
    echo "measured_baseline_hz=$measured"
    echo "calculated_correction_hz=$calculated"
    echo "selected_correction_hz=$rate"
    echo "rate_source=$rate_source"
} >> "$report/calibration.txt"
echo "Measured source consumption: $measured frames/s; calculated correction $calculated Hz; selected $rate Hz"
case "$rate" in ''|*[!0-9]*) exit 2 ;; esac
[ "$rate" -ge 43439 ] && [ "$rate" -le 44761 ] || { echo "Correction outside the supported +/-1.5% interval."; exit 1; }
phase=corrected_measurement
verified=$(measure corrected "$rate")
phase=corrected_validation
printf 'verified_corrected_hz=%s\nacceptance_min_hz=44095\nacceptance_max_hz=44105\n' "$verified" >> "$report/calibration.txt"
awk -v measured="$verified" 'BEGIN { exit !(measured >= 44095 && measured <= 44105) }' ||
    {
        echo "Corrected playback rate $verified is too far from 44100." >&2
        if [ "$rate_source" = existing ]; then
            echo 'The existing correction failed validation. Run --disable before installing a recalculated correction.' >&2
        fi
        exit 1
    }
echo "Verified corrected consumption: $verified frames/s"
if [ "$mode" = diagnose ]; then
    echo "Diagnostics complete."
    success=1
    exit 0
fi
if [ "$actual" != "$expected" ]; then
    phase=library_compatibility
    echo "Unsupported library; diagnostic report saved. Patch installation stopped."
    exit 1
fi
if [ "$rate_source" = calculated ] && [ "$rate" -ge 44098 ] && [ "$rate" -le 44102 ]; then
    echo "Output clock is sufficiently accurate. No patch installed."
    success=1
    exit 0
fi
pm path com.hsae.diagnosis | grep -q '^package:' || exit 1

phase=existing_correction
# Detect an existing incompatible correction before replacing the boot APK.
root "if [ -f $base/enabled ]; then
    if [ \"\$(cat $base/rate)\" != \"$rate\" ] || ! cmp -s $base/patch $stage/patch; then
        echo 'Existing correction differs. Run --disable before installing the updated correction.'
        exit 1
    fi
fi"
echo "Installing independent boot application..."
phase=boot_apk_install
save_accessibility
existing=0
if pm path "$app" | grep -q '^package:'; then
    existing=1
    am force-stop --user 0 "$app"
fi
pm install -r "$stage/CarPlay_Clock_Boot.apk" | grep -Fx Success
pm grant "$app" android.permission.WRITE_SECURE_SETTINGS
echo "Permission to restore the application's own accessibility registration granted."
printf '%s' "$password" > "$stage/root.key"
phase=device_setup
root "sh $stage/device-install.sh $stage $rate"
rm -f "$stage/root.key"
enable_accessibility
phase=accessibility_verification
verify_accessibility
if [ "$existing" = 1 ]; then
    root "am broadcast --user 0 --include-stopped-packages -a android.intent.action.BOOT_COMPLETED -n $app/.BootReceiver" >/dev/null
fi
confirmed=0
phase=boot_confirmation
boot_count=$(settings get global boot_count)
case "$boot_count" in ''|*[!0-9]*) echo 'Android boot count unavailable.' >&2; exit 1 ;; esac
for attempt in 1 2 3 4 5 6 7 8 9 10 11 12; do
    # Read the application's own persistent confirmation. The shared Android
    # log buffer may be cleared by unrelated services.
    confirmation=$(root "if grep -q '<int name=\"completed\" value=\"$boot_count\"' $appfiles/../shared_prefs/boot.xml 2>/dev/null; then echo confirmed; fi")
    if [ "$confirmation" = confirmed ]; then
        confirmed=1; break
    fi
    sleep 2
done
[ "$confirmed" = 1 ] || { echo "Independent boot app did not confirm root launch."; exit 1; }
echo "Independent boot application confirmed the local root launch."
phase=patch_verification
for attempt in 1 2 3 4 5 6 7 8; do
    status=$(root "sh $base/control.sh status")
    printf '%s\n' "$status" | grep -Fxq ENABLED
    printf '%s\n' "$status" | grep -q '^worker=running pid='
    printf '%s\n' "$status" | grep -Fxq 'patch_status=3' || break
    sleep 2
done
printf '%s\n' "$status"
printf '%s\n' "$status" > "$report/clock-status.txt"
code=$(printf '%s\n' "$status" | sed -n 's/^patch_status=//p')
case "$code" in ''|0|5) ;; *) echo "CarPlay process did not confirm patch."; exit 1 ;; esac
success=1
phase=completed
echo "INSTALL_OK"
