#!/bin/sh
# A missing Wayland socket must not start a crash loop.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-start-test.XXXXXX")
socket_pid=""
cleanup() { [ -z "$socket_pid" ] || kill "$socket_pid" 2>/dev/null || true; rm -rf "$tmp"; }
trap cleanup EXIT INT TERM
mkdir -p "$tmp/bin" "$tmp/state" "$tmp/runtime" "$tmp/data" "$tmp/config" "$tmp/cache"
cat > "$tmp/bin/qs" <<'EOF'
#!/bin/sh
printf '%s\n' invoked > "$START_MARKER"
EOF
cat > "$tmp/bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$tmp/bin/pgrep" <<'EOF'
#!/bin/sh
exit 1
EOF
cat > "$tmp/bin/dbus-update-activation-environment" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$tmp/bin/hyprctl" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$tmp/bin/"*
export XDG_BIN_HOME="$tmp/bin" XDG_STATE_HOME="$tmp/state" XDG_RUNTIME_DIR="$tmp/runtime"
export XDG_CONFIG_HOME="$tmp/config" XDG_DATA_HOME="$tmp/data" XDG_CACHE_HOME="$tmp/cache"
unset HYPRLAND_INSTANCE_SIGNATURE
export WAYLAND_DISPLAY=missing START_MARKER="$tmp/started"
if ./bin/lerp-start >"$tmp/out" 2>&1; then
    echo "startup succeeded without a Wayland socket" >&2; exit 1
fi
grep -q 'Wayland socket did not become available' "$tmp/out"
[ ! -e "$START_MARKER" ] || { echo "startup launched Quickshell without Wayland" >&2; exit 1; }

# Wayland also permits an absolute socket path outside XDG_RUNTIME_DIR.
mkdir -p "$tmp/data/lerp/qml/SettingsCore"
touch "$tmp/data/lerp/qml/SettingsCore/qmldir"
dev=${LERP_DEV:-./build/tools/lerp-dev}
[ -x "$dev" ] || { echo "lerp-dev is not built (run sh tools/build-dev.sh)" >&2; exit 1; }
"$dev" socket-hold "$tmp/display" 30 >/dev/null &
socket_pid=$!
i=0
while [ ! -S "$tmp/display" ] && [ "$i" -lt 100 ]; do
    i=$((i + 1)); /bin/sleep 0.01
done
[ -S "$tmp/display" ] || { echo "could not create test Wayland socket" >&2; exit 1; }
export WAYLAND_DISPLAY="$tmp/display"
./bin/lerp-start >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
[ -f "$START_MARKER" ] || { echo "startup did not accept an absolute Wayland socket" >&2; exit 1; }
echo "start-wayland: ok"
