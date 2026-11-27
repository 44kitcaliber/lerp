#!/bin/sh
# Run the hyprlerp build as a window inside the current session, with the
# minimal test config. Apps started with the printed WAYLAND_DISPLAY open inside it.
#
#   compositor/run-nested.sh                 start it
#   WAYLAND_DISPLAY=<printed> gtk4-demo      open an app inside it
set -eu

here=$(cd "$(dirname "$0")" && pwd)
prefix=${HYPRLERP_PREFIX:-${XDG_DATA_HOME:-$HOME/.local/share}/lerp/hyprlerp}
bin=$prefix/bin/Hyprland
[ -x "$bin" ] || { echo "not built: run compositor/build.sh" >&2; exit 1; }

before=$(ls "$XDG_RUNTIME_DIR" | grep '^wayland-[0-9]*$' | sort)
# A nested instance must not inherit the host's instance signature.
env -u HYPRLAND_INSTANCE_SIGNATURE "$bin" --config "$here/test/nested.lua" &
pid=$!
sleep 2
after=$(ls "$XDG_RUNTIME_DIR" | grep '^wayland-[0-9]*$' | sort)
display=$(printf '%s\n%s\n' "$before" "$after" | sort | uniq -u | head -1)
echo "hyprlerp nested: pid $pid, WAYLAND_DISPLAY=${display:-unknown}"
wait "$pid"
