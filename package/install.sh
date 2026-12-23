#!/bin/sh
set -eu
cd "$(dirname "$0")"
case "$(uname -s)" in
    Darwin) bundled="./platform-tools/macos/adb" ;;
    Linux)
        case "$(uname -m)" in
            x86_64|amd64) bundled="./platform-tools/linux/adb" ;;
            *) bundled="" ;;
        esac
        ;;
    *) bundled="" ;;
esac
if [ -n "${ADB:-}" ]; then
    adb="$ADB"
elif [ -n "$bundled" ] && [ -x "$bundled" ]; then
    adb="$bundled"
else
    adb=$(command -v adb) || adb=adb
fi
if [ "$#" -gt 0 ]; then
    serial=$1
    shift
else
    printf 'Honda ADB address or serial [192.168.43.1:5555]: '
    IFS= read -r serial
    serial=${serial:-192.168.43.1:5555}
fi
args=""
mkdir -p reports
report=$(mktemp -d "$PWD/reports/$(date +%Y%m%d-%H%M%S).XXXXXX")
echo "Diagnostic report: $report"
phase=arguments
transfer=not_started
device_result=not_started
stage="/data/local/tmp/honda-clock-staging-$(date +%s)-$$"
stage_created=0
cleanup() {
    code=$?
    rm -f "$report/.console.fifo"
    if [ "$stage_created" = 1 ]; then
        if "$adb" -s "$serial" pull "$stage/report/." "$report/" >> "$report/host.log" 2>&1; then
            transfer=complete
            "$adb" -s "$serial" shell "rm -rf $stage/report" </dev/null >>"$report/host.log" 2>&1 || true
        else
            transfer=failed
            echo "Report transfer incomplete. Recover with adb pull $stage/report" >&2
            printf 'remote_report=%s/report\n' "$stage" >> "$report/host.log"
            if [ "$code" = 0 ]; then phase=report_transfer; code=1; fi
        fi
        "$adb" -s "$serial" shell "rm -f $stage/root.key $stage/root-call.sh $stage/probe $stage/patch $stage/run.sh $stage/watchdog.sh $stage/control.sh $stage/boot.sh $stage/device-install.sh $stage/CarPlay_Clock_Boot.apk $stage/install-device.sh; rmdir $stage 2>/dev/null || true" </dev/null >>"$report/host.log" 2>&1 || true
    fi
    if [ "$code" = 0 ]; then phase=completed; fi
    printf 'exit_code=%s\nphase=%s\ndevice_exit_code=%s\nreport_transfer=%s\n' "$code" "$phase" "$device_result" "$transfer" > "$report/host-result.txt"
    cat "$report/host-result.txt" >> "$report/host.log"
    echo "Report: $report"
    exit "$code"
}
trap cleanup EXIT
printf 'started=%s\ntarget=%s\n' "$(date)" "$serial" > "$report/host.log"
for argument in "$@"; do printf 'argument=%s\n' "$argument" >> "$report/host.log"; done
case "${1:-}" in
    '') [ "$#" = 0 ] || exit 2 ;;
    --status|--disable|--enable|--diagnose) [ "$#" = 1 ] || exit 2; args="$1" ;;
    --rate)
        [ "$#" = 2 ] || exit 2
        case "$2" in ''|*[!0-9]*) exit 2 ;; esac
        args="--rate $2"
        ;;
    *) echo "Usage: $0 <ADB serial> [--rate Hz|--status|--disable|--enable|--diagnose]" >&2; exit 2 ;;
esac
printf 'arguments=%s\n' "$args" >> "$report/host.log"
phase=adb_version
"$adb" version >> "$report/host.log" 2>&1
phase=adb_connection
case "$serial" in *:*) "$adb" connect "$serial" </dev/null >>"$report/host.log" 2>&1 || true ;; esac
"$adb" -s "$serial" get-state </dev/null >>"$report/host.log" 2>&1 ||
    { cat "$report/host.log"; echo "ADB unavailable."; exit 1; }
"$adb" -s "$serial" get-state </dev/null | grep -Fxq device || { echo "ADB unavailable."; exit 1; }
phase=create_staging
"$adb" -s "$serial" shell "mkdir -m 700 $stage" </dev/null >>"$report/host.log" 2>&1
stage_created=1
phase=create_remote_report
"$adb" -s "$serial" shell "mkdir -m 700 $stage/report" </dev/null >>"$report/host.log" 2>&1
phase=push_probe
"$adb" -s "$serial" push bin/arm64/honda-clock-probe "$stage/probe" </dev/null >>"$report/host.log" 2>&1
phase=push_patch
"$adb" -s "$serial" push bin/arm64/honda-clock-patch "$stage/patch" </dev/null >>"$report/host.log" 2>&1
for file in run.sh watchdog.sh control.sh boot.sh device-install.sh install-device.sh CarPlay_Clock_Boot.apk; do
    phase="push_$file"
    "$adb" -s "$serial" push "$file" "$stage/$file" </dev/null >>"$report/host.log" 2>&1
done
# Preserve the console and the ADB exit status without requiring bash pipefail.
mkfifo "$report/.console.fifo"
tee "$report/install.log" < "$report/.console.fifo" &
tee_pid=$!
result=0
phase=device_installation
"$adb" -s "$serial" shell -T "sh $stage/install-device.sh $stage $args" </dev/null >"$report/.console.fifo" 2>&1 || result=$?
device_result=$result
wait "$tee_pid" || result=1
exit "$result"
