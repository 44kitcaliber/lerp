#!/bin/sh
# lerp-wallpause.sh <output|all> <pause|resume>

set -u

runtime=${XDG_RUNTIME_DIR:-/tmp}
output=${1-}
state=false
[ "${2-}" = pause ] && state=true
payload="{\"command\":[\"set_property\",\"pause\",$state]}"

for sock in "$runtime"/lerp-mpv-*.sock; do
    [ -S "$sock" ] || continue
    [ "$output" = all ] || [ "$sock" = "$runtime/lerp-mpv-$output.sock" ] || continue
    printf '%s\n' "$payload" | timeout 1 nc -U -N "$sock" >/dev/null 2>&1
done
