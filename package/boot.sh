#!/system/bin/sh
set -eu
base=/data/local/tmp/honda-carplay-clock
[ -f "$base/enabled" ] || exit 1
# Detach our root shell from adbd before the engineering menu returns to Host.
echo "$$" > /sys/fs/cgroup/cgroup.procs
grep -Fxq '0::/' "/proc/$$/cgroup"

worker_alive() {
    [ -s "$base/worker.pid" ] || return 1
    read -r worker started boot < "$base/worker.pid"
    [ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ] &&
        [ "$(awk '{print $22}' "/proc/$worker/stat" 2>/dev/null)" = "$started" ]
}
if ! worker_alive; then
    nohup setsid -d sh "$base/run.sh" </dev/null >>"$base/clock.log" 2>&1 &
fi
for attempt in 1 2 3 4 5; do
    if worker_alive; then
        echo "$(date) standalone boot confirmed" >> "$base/clock.log"
        echo CLOCK_BOOT_OK
        exit 0
    fi
    sleep 1
done
exit 1
