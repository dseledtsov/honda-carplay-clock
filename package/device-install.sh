#!/system/bin/sh
set -eu
stage="$1"
rate="$2"
base=/data/local/tmp/honda-carplay-clock
app=ru.hondaconnect.carplayclock
expected=5fb363411735cbf35d2cae3573d39d4ae1b104dc3a00342c8d4e2b7f9ece05da

[ "$(getprop ro.build.product)" = honda_3ya ]
[ "$(getprop hsae.a2b.enable)" = true ]
[ "$(sha256sum /system/lib64/libcarplay.so | cut -d ' ' -f1)" = "$expected" ]
case "$rate" in ''|*[!0-9]*) exit 2 ;; esac
[ "$rate" -ge 43439 ] && [ "$rate" -le 44761 ]
pm path "$app" | grep -q '^package:'

# An identical patch can be upgraded while active. For a different native
# program or calibration the previous correction must first be disabled.
fresh=0
if [ -e "$base" ]; then
    if [ "$(cat "$base/rate")" != "$rate" ] || ! cmp -s "$base/patch" "$stage/patch"; then
        [ ! -f "$base/enabled" ] || {
            echo 'Existing correction differs. Run --disable before installing the updated correction.' >&2
            exit 1
        }
    fi
else
    mkdir -m 700 "$base"
    fresh=1
fi

trap 'status=$?; if [ "$status" -ne 0 ] && [ "$fresh" = 1 ]; then rm -f "$base/enabled"; fi' EXIT
# Validate the new patch against the actual process before replacing files.
pid=$(pidof com.hsae.carplay || true)
if [ -n "$pid" ]; then
    code=0
    chmod 700 "$stage/patch"
    "$stage/patch" "$pid" check "$rate" || code=$?
    case "$code" in 0|3|5) ;; *) echo "Current CarPlay failed validation ($code)" >&2; exit 1 ;; esac
fi

# Upgrade only the clock worker. Keep the existing private-memory audio patch
# active and wait until the worker has finished any armed modification.
if [ -f "$base/run.sh" ] && ! cmp -s "$stage/run.sh" "$base/run.sh" && [ -s "$base/worker.pid" ]; then
    read -r worker started boot < "$base/worker.pid"
    worker_alive() {
        [ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ] &&
            [ "$(awk '{print $22}' "/proc/$worker/stat" 2>/dev/null)" = "$started" ]
    }
    pending_patch() {
        for marker in "$base"/armed.*; do
            case "$marker" in *.ready) continue ;; esac
            [ ! -f "$marker" ] || return 0
        done
        return 1
    }
    if worker_alive; then
        for attempt in 1 2 3 4 5 6 7 8 9 10 11 12; do
            pending_patch || break
            sleep 1
        done
        if pending_patch; then
            echo 'Clock worker has an unfinished patch operation.' >&2
            exit 1
        fi
        if worker_alive; then
            kill -TERM "$worker"
        fi
        for attempt in 1 2 3 4 5; do
            worker_alive || break
            sleep 1
        done
        if worker_alive || pending_patch; then
            echo 'Clock worker did not finish safely.' >&2
            exit 1
        fi
    fi
fi

for file in patch run.sh watchdog.sh control.sh boot.sh; do
    if [ ! -f "$base/$file" ] || ! cmp -s "$stage/$file" "$base/$file"; then
        cp "$stage/$file" "$base/$file.new"
        chown root:root "$base/$file.new"
        chmod 700 "$base/$file.new"
        mv -f "$base/$file.new" "$base/$file"
    fi
done
printf '%s\n' "$rate" > "$base/rate"
chmod 600 "$base/rate"

# The boot credential belongs only to the independently installed application.
# The APK contains no root password. Do not copy it into stdout or a shell argument.
appdata="/data/user_de/0/$app"
[ -d "$appdata" ]
app_owner=$(stat -c '%u:%g' "$appdata")
app_context=$(ls -Zd "$appdata" | awk '{print $1}')
mkdir -p "$appdata/files"
chown "$app_owner" "$appdata/files"
chmod 700 "$appdata/files"
chcon "$app_context" "$appdata/files"
cp "$stage/root.key" "$appdata/files/root.key.new"
chown "$app_owner" "$appdata/files/root.key.new"
chmod 600 "$appdata/files/root.key.new"
chcon "$app_context" "$appdata/files/root.key.new"
mv -f "$appdata/files/root.key.new" "$appdata/files/root.key"
touch "$appdata/files/enabled"
chown "$app_owner" "$appdata/files/enabled"
chmod 600 "$appdata/files/enabled"
chcon "$app_context" "$appdata/files/enabled"
rm -f "$appdata/shared_prefs/boot.xml" "$appdata/shared_prefs/boot.xml.bak"

touch "$base/enabled"
sh "$base/boot.sh"
echo "CarPlay Clock installed, rate=$rate"
