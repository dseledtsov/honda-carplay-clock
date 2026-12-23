#!/bin/sh
set -eu
[ "$#" = 1 ] || { echo "Usage: $0 <diagnostic report directory>" >&2; exit 2; }
report="$1"
for measurement in baseline corrected; do
    if [ ! -f "$report/$measurement.log" ]; then
        if [ "$measurement" = corrected ]; then
            echo 'Corrected measurement unavailable; calculated correction is unverified.'
            break
        fi
        echo 'Baseline measurement unavailable.' >&2
        exit 1
    fi
    awk -v measurement="$measurement" '
        /^SAMPLE / {
            dx = dy = ""
            for (i=1; i<=NF; i++) {
                if ($i ~ /^delta_ns=/) { dx=$i; sub(/^delta_ns=/,"",dx) }
                if ($i ~ /^delta_frames=/) { dy=$i; sub(/^delta_frames=/,"",dy) }
            }
            if (dx == "" || dy == "") next
            x=dx*1e-9; y=dy+0; n++; sx+=x; sy+=y; sxx+=x*x; sxy+=x*y
        }
        /^MEASURED_HZ=/ && /XRUNS=0$/ { complete=1 }
        END {
            denominator=n*sxx-sx*sx
            if (n<12 || denominator<=0 || !complete) {
                print measurement ": incomplete or invalid measurement" > "/dev/stderr"
                exit 1
            }
            measured=(n*sxy-sx*sy)/denominator
            printf "%s: %.4f frames/s (%d samples)\n", measurement, measured, n
            if (measurement == "baseline")
                printf "Recalculated correction: %d Hz\n", int(44100*44100/measured+0.5)
            if (measurement == "corrected")
                printf "Within acceptance range: %s\n", (measured>=44095 && measured<=44105 ? "yes" : "no")
        }
    ' "$report/$measurement.log"
done
