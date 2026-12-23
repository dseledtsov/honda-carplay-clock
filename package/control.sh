#!/system/bin/sh

base=/data/local/tmp/honda-carplay-clock
case "${1:-status}" in
    status)
        if [ -f "$base/enabled" ]; then echo ENABLED; else echo DISABLED; fi
        if [ -f "$base/worker.pid" ]; then
            read -r worker started boot < "$base/worker.pid"
            if [ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ] &&
               [ "$(awk '{print $22}' "/proc/$worker/stat" 2>/dev/null)" = "$started" ]; then
                echo "worker=running pid=$worker"
            else
                echo "worker=not running"
            fi
        else
            echo "worker=not running"
        fi
        printf 'rate='
        cat "$base/rate" 2>/dev/null || true
        pid=$(pidof com.hsae.carplay)
        if [ -n "$pid" ]; then
            "$base/patch" "$pid" check "$(cat "$base/rate")"
            echo "patch_status=$?"
        fi
        tail -n 12 "$base/clock.log" 2>/dev/null || true
        ;;
    disable)
        rm -f "$base/enabled" /data/user_de/0/ru.hondaconnect.carplayclock/files/enabled
        # Wait until any in-progress patch or verification has completed.
        exec 9>"$base/lock"
        locked=0
        for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
            if flock -n 9 9>&9; then locked=1; break; fi
            sleep 1
        done
        [ "$locked" = 1 ] || exit 1
        pid=$(pidof com.hsae.carplay)
        if [ -n "$pid" ]; then
            "$base/patch" "$pid" undo "$(cat "$base/rate")" || exit 1
        fi
        echo "DISABLED: next CarPlay music stream uses its original rate."
        ;;
    enable)
        touch "$base/enabled" || exit 1
        nohup setsid -d sh "$base/run.sh" </dev/null >/dev/null 2>&1 &
        echo "ENABLED"
        ;;
    *)
        echo "Usage: $0 status|enable|disable" >&2
        exit 2
        ;;
esac
