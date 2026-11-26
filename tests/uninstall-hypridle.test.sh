#!/bin/sh
# Sandboxed test for uninstall.sh hypridle hook cleanup and --dry-run behavior.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
if [ ! -x "$ROOT/build/tools/lerp-dev" ]; then
    "$ROOT/tools/build-dev.sh" >/dev/null || { echo "uninstall-hypridle: lerp-dev build failed" >&2; exit 1; }
fi
export LERP_DEV="$ROOT/build/tools/lerp-dev"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-uninstall-hypridle.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_DATA_HOME="$TMP/data"
export XDG_STATE_HOME="$TMP/state"
export XDG_BIN_HOME="$TMP/bin"
export XDG_CACHE_HOME="$TMP/cache"
export XDG_RUNTIME_DIR="$TMP/runtime"
mkdir -p "$HOME" "$XDG_CONFIG_HOME/hypr" "$XDG_CONFIG_HOME/quickshell/LerpLock" \
    "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_BIN_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$TMP/fake-bin"

for cmd in hypridle pkill qs hyprctl systemctl; do
    printf '#!/bin/sh\nexit 0\n' >"$TMP/fake-bin/$cmd"
    chmod +x "$TMP/fake-bin/$cmd"
done
export PATH="$TMP/fake-bin:$PATH"

fail() { printf 'uninstall-hypridle: %s\n' "$1" >&2; exit 1; }

conf="$XDG_CONFIG_HOME/hypr/hypridle.conf"
hook_wait="sh $XDG_CONFIG_HOME/quickshell/LerpLock/lock-via-ipc.sh --wait"

: >"$XDG_CONFIG_HOME/quickshell/LerpLock/lock-via-ipc.sh"

# --dry-run must exit 0, report planned actions, and leave hypridle.conf byte-identical.
cat >"$conf" <<EOF
general {
    before_sleep_cmd = loginctl lock-session; $hook_wait
    lock_cmd = pidof hyprlock
}
EOF
before_sum=$(cksum "$conf")
"$ROOT/uninstall.sh" --dry-run >"$TMP/dry.log" 2>&1 \
    || { cat "$TMP/dry.log" >&2; fail 'uninstall.sh --dry-run failed'; }
after_sum=$(cksum "$conf")
[ "$before_sum" = "$after_sum" ] || fail 'uninstall.sh --dry-run modified hypridle.conf'
grep -q "would remove hypridle hook from $conf" "$TMP/dry.log" \
    || { cat "$TMP/dry.log" >&2; fail '--dry-run did not report hypridle hook action'; }
[ -e "$XDG_CONFIG_HOME/quickshell/LerpLock/lock-via-ipc.sh" ] \
    || fail 'uninstall.sh --dry-run removed LerpLock files'

# Single before_sleep_cmd with --wait is removed completely.
cat >"$conf" <<EOF
general {
    before_sleep_cmd = $hook_wait
    lock_cmd = pidof hyprlock
}
EOF
"$ROOT/uninstall.sh" >"$TMP/u1.log" 2>&1 \
    || { cat "$TMP/u1.log" >&2; fail 'uninstall.sh failed on single --wait hook'; }
if grep -q 'before_sleep_cmd' "$conf"; then
    cat "$conf" >&2
    fail 'uninstall.sh left empty or unremoved before_sleep_cmd'
fi
grep -q 'lock_cmd = pidof hyprlock' "$conf" || fail 'uninstall.sh removed unrelated setting'

# Combined before_sleep_cmd keeps unrelated command and removes hook with --wait.
cat >"$conf" <<EOF
general {
    before_sleep_cmd = loginctl lock-session; $hook_wait
    lock_cmd = pidof hyprlock
}
EOF
"$ROOT/uninstall.sh" >"$TMP/u2.log" 2>&1 \
    || { cat "$TMP/u2.log" >&2; fail 'uninstall.sh failed on combined before_sleep_cmd'; }
grep -qx '    before_sleep_cmd = loginctl lock-session' "$conf" \
    || { cat "$conf" >&2; fail 'uninstall.sh did not preserve loginctl lock-session'; }
if grep -q 'lock-via-ipc.sh' "$conf"; then
    cat "$conf" >&2
    fail 'uninstall.sh left lock-via-ipc.sh --wait'
fi

# Tab-separated flags are removed, while non-whitespace suffix extensions are not matched.
cat >"$conf" <<EOF
general {
    before_sleep_cmd = sh $XDG_CONFIG_HOME/quickshell/LerpLock/lock-via-ipc.sh	--wait; sh $XDG_CONFIG_HOME/quickshell/LerpLock/lock-via-ipc.sh-custom
}
EOF
"$ROOT/uninstall.sh" >"$TMP/u3.log" 2>&1 \
    || { cat "$TMP/u3.log" >&2; fail 'uninstall.sh failed on tab hook'; }
grep -qx "    before_sleep_cmd = sh $XDG_CONFIG_HOME/quickshell/LerpLock/lock-via-ipc.sh-custom" "$conf" \
    || { cat "$conf" >&2; fail 'uninstall.sh mishandled tab or non-whitespace suffix'; }

echo "uninstall-hypridle: ok"
