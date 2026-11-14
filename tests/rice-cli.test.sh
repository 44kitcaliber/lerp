#!/bin/sh
# lerp-rice status/doctor without a live session: temporary XDG roots and
# command shims, no hyprctl/qs/systemctl side effects.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-rice-cli.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_DATA_HOME="$TMP/data"
export XDG_STATE_HOME="$TMP/state"
export XDG_BIN_HOME="$TMP/bin"
export PATH="$TMP/bin:$PATH"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_BIN_HOME"

for c in qs hyprctl cmake ninja pgrep; do
    cat >"$XDG_BIN_HOME/$c" <<SH
#!/bin/sh
exit 0
SH
    chmod +x "$XDG_BIN_HOME/$c"
done
cat >"$XDG_BIN_HOME/pgrep" <<'SH'
#!/bin/sh
exit 1
SH
chmod +x "$XDG_BIN_HOME/pgrep"
mkdir -p "$XDG_DATA_HOME/lerp/qml/SettingsCore"
: >"$XDG_DATA_HOME/lerp/qml/SettingsCore/qmldir"
touch -d '2000-01-01' "$XDG_DATA_HOME/lerp/qml/SettingsCore/qmldir"

out="$TMP/status.out"
"$ROOT/bin/lerp-rice" list >/dev/null
"$ROOT/bin/lerp-rice" status >"$out" 2>&1 || { cat "$out" >&2; echo "status failed" >&2; exit 1; }
grep -q '^lerp-rice ' "$out" || { echo "status has no version line" >&2; exit 1; }
grep -q 'shell dir:.*missing' "$out" || { echo "status did not report the missing shell tree" >&2; exit 1; }
grep -q 'plugin so:.*missing' "$out" || { echo "status did not report the missing plugin" >&2; exit 1; }

# Seed an installed schema defaults file newer than the 2000-01-01 qmldir so the
# staleness check triggers deterministically even without a sibling core checkout.
mkdir -p "$XDG_CONFIG_HOME/quickshell/Lerp/settings/schema"
printf '{"defaults":{}}\n' >"$XDG_CONFIG_HOME/quickshell/Lerp/settings/schema/defaults.json"

out="$TMP/doctor.out"
if ! "$ROOT/bin/lerp-rice" doctor >"$out" 2>&1; then
    cat "$out" >&2
    echo "doctor failed with required shims present" >&2
    exit 1
fi
grep -q '^\[ok\]   manifest.toml validates' "$out" || { echo "doctor did not validate the manifest" >&2; exit 1; }
grep -q '^\[ok\]   SettingsCore QML module' "$out" || { echo "doctor did not see SettingsCore" >&2; exit 1; }
grep -q '^\[warn\] SettingsCore module is stale' "$out" || { echo "doctor did not warn about a stale module" >&2; exit 1; }
grep -q '^\[warn\] Lerp is not running' "$out" || { echo "doctor did not warn about the stopped shell" >&2; exit 1; }

echo "rice-cli: ok"
