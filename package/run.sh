#!/system/bin/sh

base=/data/local/tmp/honda-carplay-clock
log="$base/clock.log"
expected=5fb363411735cbf35d2cae3573d39d4ae1b104dc3a00342c8d4e2b7f9ece05da
app=ru.hondaconnect.carplayclock
component="$app/$app.ClockAccessibility"
app_enabled="/data/user_de/0/$app/files/enabled"

# Only one worker may operate on CarPlay. Closing FD 9 releases the lock,
# including on battery power loss. The detached watchdog does not inherit it.
exec 9>"$base/lock"
flock -n 9 9>&9 || exit 0
[ -f "$base/enabled" ] || exit 0

record() {
    echo "$(date) $*" >> "$log"
}

disable() {
    record "disabled: $*"
    rm -f "$base/enabled" "$app_enabled"
    exit 1
}

# Android may remove the originating root shell's process cgroup when its session ends.
# Move only this long-lived worker into the root cgroup.
# Future watchdog children inherit the worker's cgroup.
echo "$$" > /sys/fs/cgroup/cgroup.procs ||
    disable "could not detach worker from boot shell cgroup"
grep -Fxq '0::/' "/proc/$$/cgroup" ||
    disable "worker still belongs to boot shell cgroup"

compatible() {
    [ "$(getprop ro.build.product)" = honda_3ya ] &&
    [ "$(getprop hsae.a2b.enable)" = true ] &&
    [ "$(sha256sum /system/lib64/libcarplay.so | cut -d ' ' -f1)" = "$expected" ] &&
    [ -r "$base/rate" ]
}

ensure_accessibility() {
    [ -f "$app_enabled" ] || return 0
    before=$(timeout -k 1s 3s settings get secure enabled_accessibility_services) || return
    case ":$before:" in
        *":$component:"*|*":$app/.ClockAccessibility:"*) return 0 ;;
    esac
    current=$(timeout -k 1s 3s settings get secure enabled_accessibility_services) || return
    [ "$before" = "$current" ] || return 0
    [ "$current" != null ] || current=""
    [ -f "$base/enabled" ] && [ -f "$app_enabled" ] || return 0
    if timeout -k 1s 3s settings put secure enabled_accessibility_services "${current:+$current:}$component"; then
        timeout -k 1s 3s settings put secure accessibility_enabled 1 || true
        record "own accessibility registration restored"
    fi
}

rate=$(cat "$base/rate")
case "$rate" in
    ''|*[!0-9]*) disable "invalid calibration" ;;
esac
[ "$rate" -ge 43439 ] && [ "$rate" -le 44761 ] || disable "rate outside supported range"

boot=$(cat /proc/sys/kernel/random/boot_id)
printf '%s %s %s\n' "$$" "$(awk '{print $22}' "/proc/$$/stat")" "$boot" > "$base/worker.pid"
trap 'rm -f "$base/worker.pid"' EXIT
record "worker started boot=$boot rate=$rate"
# A leftover armed marker means an earlier application was never confirmed,
# including a reboot in the middle of the initial health check.
for pending in "$base"/armed.*; do
    [ -f "$pending" ] || continue
    case "$pending" in *.ready) continue ;; esac
    disable "previous patch was not confirmed"
done
while [ "$(getprop sys.boot_completed)" != 1 ] && [ -f "$base/enabled" ]; do
    sleep 1
done
[ -f "$base/enabled" ] || exit 0
compatible || disable "unsupported firmware or audio configuration"
handled=""
last_changed=0
next_accessibility_check=0
while [ -f "$base/enabled" ]; do
    now=$(cut -d . -f1 /proc/uptime)
    if [ "$now" -ge "$next_accessibility_check" ]; then
        ensure_accessibility
        next_accessibility_check=$((now + 10))
    fi
    pid=$(pidof com.hsae.carplay)
    case "$pid" in
        ''|*[!0-9]*) sleep 1; continue ;;
    esac
    start=$(awk '{print $22}' "/proc/$pid/stat" 2>/dev/null)
    [ -n "$start" ] || { sleep 1; continue; }
    generation="$pid.$start"
    [ "$generation" != "$handled" ] || { sleep 2; continue; }

    "$base/patch" "$pid" check "$rate"
    state=$?
    case "$state" in
        0)
            handled="$generation"
            record "already applied pid=$pid rate=$rate"
            continue
            ;;
        5)
            sleep 0.25
            continue
            ;;
        3) ;;
        *) disable "incompatible process pid=$pid check=$state" ;;
    esac

    now=$(cut -d . -f1 /proc/uptime)
    if [ "$last_changed" -gt 0 ] && [ "$((now - last_changed))" -lt 20 ]; then
        disable "CarPlay restarted shortly after patch"
    fi
    compatible || disable "firmware changed"
    marker="$base/armed.$boot.$generation"
    touch "$marker" || disable "could not arm rollback"
    nohup setsid -d sh "$base/watchdog.sh" "$base" "$marker" "$pid" "$start" \
        9>&- </dev/null >>"$log" 2>&1 &
    sleep 1
    if [ ! -s "$marker.ready" ] || ! kill -0 "$(cat "$marker.ready")" 2>/dev/null; then
        rm -f "$marker" "$marker.ready"
        disable "rollback timer not running"
    fi

    if ! timeout -k 2s 8s "$base/patch" "$pid" apply "$rate" >>"$log" 2>&1; then
        disable "patch failed (watchdog remains armed)"
    fi
    sleep 3
    if [ "$(pidof com.hsae.carplay)" != "$pid" ] ||
       ! "$base/patch" "$pid" check "$rate" ||
       [ "$(getprop init.svc.audioserver)" != running ] ||
       [ "$(getprop init.svc.vendor.audio-hal)" != running ]; then
        disable "health verification failed (watchdog remains armed)"
    fi

    # Verify a completed private-memory edit before confirming the attempt.
    rm -f "$marker"
    handled="$generation"
    last_changed=$(cut -d . -f1 /proc/uptime)
    record "applied pid=$pid rate=$rate; rollback timer disarmed"

    # Existing AudioTracks are unchanged by editing the stream-open function.
    # Record this startup race rather than repeatedly restarting projection.
    if dumpsys media.audio_flinger | awk -v pid="$pid" '
        /^Output thread / { bus = ($0 ~ /name AudioOut_D,/) }
        bus && $2 == "yes" && $3 == pid && $10 == 44100 { found = 1 }
        END { exit !found }
    '; then
        record "an existing stock-rate track will change at the next media stream open"
    fi
done
record "worker stopped"
