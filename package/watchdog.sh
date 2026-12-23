#!/system/bin/sh

base="$1"
marker="$2"
target="$3"
started="$4"
ready="$marker.ready"
log="$base/clock.log"

same_process() {
    [ "$(pidof com.hsae.carplay)" = "$target" ] &&
    [ "$(awk '{print $22}' "/proc/$target/stat" 2>/dev/null)" = "$started" ]
}

echo "$$" > "$ready"
sleep 120
if [ ! -f "$marker" ]; then
    rm -f "$ready"
    exit 0
fi

# Persistently disable before restarting, so a failed boot cannot cause a loop.
rm -f "$base/enabled" /data/user_de/0/ru.hondaconnect.carplayclock/files/enabled
echo "$(date) watchdog: disabled after unconfirmed patch of PID $target" >> "$log"
if same_process; then
    kill -TERM "$target" 2>/dev/null || true
    for attempt in 1 2 3 4 5; do
        same_process || break
        sleep 1
    done
    if same_process; then
        kill -KILL "$target" 2>/dev/null || true
        sleep 1
    fi
fi
if ! pidof com.hsae.carplay >/dev/null 2>&1; then
    am startservice --user 0 -n com.hsae.carplay/.service.CarPlayService
fi
rm -f "$marker" "$ready"
