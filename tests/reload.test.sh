#!/bin/sh
# The reload wrapper must be a dry-run no-op outside a live Hyprland session.
set -eu
cd "$(dirname "$0")/.."

tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-reload-dry.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
for tool in hyprctl pgrep; do
    cat > "$tmp/$tool" <<'EOF'
#!/bin/sh
printf '%s\n' "$0" >> "$RELOAD_CALLS"
exit 1
EOF
    chmod +x "$tmp/$tool"
done
export PATH="$tmp:$PATH" XDG_STATE_HOME="$tmp/state" RELOAD_CALLS="$tmp/calls" LERP_NAME=Lerp
export XDG_RUNTIME_DIR="$tmp/runtime" XDG_BIN_HOME="$tmp/bin"

out=$(./bin/lerp-reload --dry-run 2>&1)
printf '%s\n' "$out" | grep -q 'would stop the Lerp shell, run hyprctl reload config-only'
[ ! -e "$RELOAD_CALLS" ] || { echo "reload: dry-run called a session tool" >&2; exit 1; }
echo "reload: ok"
