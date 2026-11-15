#!/bin/sh
# Exercise failure reporting without contacting a compositor or session.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-reload-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/bin" "$tmp/xdg-bin" "$tmp/state" "$tmp/runtime"
cat >"$tmp/bin/hyprctl" <<'EOF'
#!/bin/sh
case "$# $*" in
    '1 version') exit 0 ;;
    '2 reload config-only')
        printf '%s\n' called > "$HYPR_MARKER"
        exit "${FAKE_RELOAD_STATUS:-0}" ;;
    *) exit 2 ;;
esac
EOF
cat >"$tmp/bin/pgrep" <<'EOF'
#!/bin/sh
[ "${FAKE_STUCK_SHELL:-0}" = 1 ] && { printf '%s\n' 99999999; exit 0; }
exit 1
EOF
cat >"$tmp/bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$tmp/bin/setsid" <<'EOF'
#!/bin/sh
exec "$@"
EOF
cat >"$tmp/xdg-bin/lerp-start" <<'EOF'
#!/bin/sh
printf '%s\n' started > "$RELOAD_MARKER"
EOF
chmod +x "$tmp/bin/"* "$tmp/xdg-bin/lerp-start"
export PATH="$tmp/bin:$PATH" XDG_BIN_HOME="$tmp/xdg-bin" XDG_STATE_HOME="$tmp/state"
export XDG_RUNTIME_DIR="$tmp/runtime" LERP_NAME=Lerp
export RELOAD_MARKER="$tmp/started" HYPR_MARKER="$tmp/hypr-called" FAKE_RELOAD_STATUS=1
if ./bin/lerp-reload >"$tmp/out" 2>&1; then
    echo "reload reported success after hyprctl failed" >&2; exit 1
fi
grep -q 'Hyprland reload failed' "$tmp/out"
[ -f "$HYPR_MARKER" ] || { echo "config-only reload was not attempted" >&2; exit 1; }
# The background launcher can run after the wrapper returns.
i=0
while [ ! -f "$RELOAD_MARKER" ] && [ "$i" -lt 100 ]; do
    i=$((i + 1))
    /bin/sleep 0.01
done
[ -f "$RELOAD_MARKER" ] || { echo "shell restart was not attempted" >&2; exit 1; }
rm "$tmp/xdg-bin/lerp-start"
rm "$HYPR_MARKER"
FAKE_RELOAD_STATUS=0
export FAKE_RELOAD_STATUS
if ./bin/lerp-reload >"$tmp/out" 2>&1; then
    echo "reload reported success without a launcher" >&2; exit 1
fi
grep -q 'shell launcher not found' "$tmp/out"
rm "$HYPR_MARKER"
export FAKE_STUCK_SHELL=1
if ./bin/lerp-reload >"$tmp/out" 2>&1; then
    echo "reload proceeded with a shell still running" >&2; exit 1
fi
grep -q 'shell is still running; reload cancelled' "$tmp/out"
[ ! -e "$HYPR_MARKER" ] || { echo "hyprctl ran with a shell still running" >&2; exit 1; }
echo "reload-failure: ok"
