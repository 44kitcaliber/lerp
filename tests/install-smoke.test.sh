#!/bin/sh
# Install/uninstall smoke test in a throwaway XDG tree. No deps, no builds,
# no session start, no sudo: it checks that the manifest actions land where the
# docs say and that uninstall removes the trees it owns.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# The installer reads manifest.toml with the native tool; build it once here so
# the repeated install/uninstall runs do not.
if [ -z "${LERP_DEV:-}" ]; then
    if [ ! -x "$ROOT/build/tools/lerp-dev" ]; then
        "$ROOT/tools/build-dev.sh" >/dev/null || { echo "install-smoke: lerp-dev build failed" >&2; exit 1; }
    fi
    export LERP_DEV="$ROOT/build/tools/lerp-dev"
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-install.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_DATA_HOME="$TMP/data"
export XDG_STATE_HOME="$TMP/state"
export XDG_BIN_HOME="$TMP/bin"
export XDG_CACHE_HOME="$TMP/cache"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_BIN_HOME" "$XDG_CACHE_HOME"

fail() { printf 'install-smoke: %s\n' "$1" >&2; exit 1; }
need() { [ -e "$1" ] || fail "missing: $1"; }
need_not() { [ ! -e "$1" ] || fail "should be gone: $1"; }

# User-owned files outside the manifest must never be touched.
printf '#!/bin/sh\necho mine\n' >"$XDG_BIN_HOME/user-helper"
mkdir -p "$XDG_DATA_HOME/applications"
printf '[Desktop Entry]\nName=Mine\nExec=my-app\n' >"$XDG_DATA_HOME/applications/user-mine.desktop"

# A hyprland.lua with a user block: install must preserve its content byte-for-byte.
mkdir -p "$XDG_CONFIG_HOME/hypr"
cat >"$XDG_CONFIG_HOME/hypr/hyprland.lua" <<'EOF'
-- managed part from a previous install
-- >>> Lerp user block >>>
hl.monitor({ output = "keep-this-monitor" })
-- <<< Lerp user block <<<
EOF

out="$TMP/install.log"
"$ROOT/install.sh" --skip-deps --skip-build --no-start >"$out" 2>&1 \
    || { cat "$out" >&2; fail 'install failed'; }

grep -q 'keep-this-monitor' "$XDG_CONFIG_HOME/hypr/hyprland.lua" || fail 'user block was lost'
grep -q '^-- >>> Lerp user block >>>' "$XDG_CONFIG_HOME/hypr/hyprland.lua" || fail 'user block markers missing'

need "$XDG_BIN_HOME/user-helper"
need "$XDG_DATA_HOME/applications/org.lerp.Settings.desktop"
need "$XDG_DATA_HOME/applications/user-mine.desktop"

CORE_ROOT="${LERP_CORE_DIR:-$ROOT/../core}"
if [ -d "$CORE_ROOT/qml/LerpCore" ]; then
    need "$XDG_DATA_HOME/lerp/qml/LerpCore/qmldir"
    need "$XDG_BIN_HOME/lerp-plugin"
    need "$XDG_BIN_HOME/lerp-monitor"
else
    printf 'SKIP: install-smoke: core not present, skipping LerpCore assertions (set LERP_CORE_DIR)\n'
fi

SHELL_ROOT="${LERP_MAC_DIR:-${LERP_SHELL_DIR:-$ROOT/../mac}}"
if [ -d "$SHELL_ROOT/config/quickshell/Mac" ]; then
    need "$XDG_CONFIG_HOME/quickshell/Mac/shell.qml"
    [ -L "$XDG_CONFIG_HOME/quickshell/Lerp" ] || fail 'Lerp is not a symlink to the active shell'
    [ "$(readlink "$XDG_CONFIG_HOME/quickshell/Lerp")" = "Mac" ] \
        || fail 'Lerp link does not point at Mac'
    need "$XDG_CONFIG_HOME/quickshell/Lerp/shell.qml"
    need "$XDG_CONFIG_HOME/quickshell/LerpSettings/shell.qml"
    need "$XDG_CONFIG_HOME/quickshell/LerpLock/shell.qml"
    need "$XDG_DATA_HOME/lerp/qml/UI/qmldir"
    [ -L "$XDG_DATA_HOME/lerp/qml/UI" ] || fail 'UI is not a module link'
    [ "$(readlink "$XDG_DATA_HOME/lerp/qml/UI")" = "$XDG_CONFIG_HOME/quickshell/Lerp/ui" ] \
        || fail 'UI link does not point at the shell ui tree'
else
    printf 'SKIP: install-smoke: mac not present, skipping shell/lock/UI assertions (set LERP_MAC_DIR)\n'
fi
need "$XDG_BIN_HOME/lerp"
need "$XDG_BIN_HOME/lerp-settings"
need "$XDG_BIN_HOME/lerp-start"
need "$XDG_BIN_HOME/lerp-shell-select"
need "$XDG_BIN_HOME/lerp-portal-setup"
need "$XDG_BIN_HOME/lerp-portal-globalshortcuts"
need "$XDG_DATA_HOME/zsh/site-functions/_lerp"
need "$XDG_DATA_HOME/bash-completion/completions/lerp"
need "$XDG_DATA_HOME/fish/vendor_completions.d/lerp.fish"
need "$XDG_DATA_HOME/lerp/licenses/LICENSE"
need "$XDG_DATA_HOME/lerp/licenses/THIRD_PARTY_NOTICES.md"

# A user Hypridle file with another before_sleep_cmd: uninstall must remove only
# the LerpLock hook and keep the user's command.
mkdir -p "$XDG_CONFIG_HOME/hypr"
cat >"$XDG_CONFIG_HOME/hypr/hypridle.conf" <<EOF
general {
    before_sleep_cmd = notify-send keep-me; sh $XDG_CONFIG_HOME/quickshell/LerpLock/lock-via-ipc.sh
}
EOF

# User data under the new data root (an installed user plugin) is not the
# installer's to remove.
mkdir -p "$XDG_DATA_HOME/lerp/plugins/org.example.mine"
: >"$XDG_DATA_HOME/lerp/plugins/org.example.mine/manifest.json"

out="$TMP/uninstall.log"
"$ROOT/uninstall.sh" >"$out" 2>&1 \
    || { cat "$out" >&2; fail 'uninstall failed'; }

need_not "$XDG_CONFIG_HOME/quickshell/Lerp"
need_not "$XDG_CONFIG_HOME/quickshell/Mac"
need_not "$XDG_CONFIG_HOME/quickshell/LerpSettings"
need_not "$XDG_CONFIG_HOME/quickshell/LerpLock"
need_not "$XDG_DATA_HOME/lerp/qml/LerpCore"
need_not "$XDG_DATA_HOME/lerp/qml/UI"
need_not "$XDG_DATA_HOME/lerp/qml/SettingsCore"
need_not "$XDG_DATA_HOME/lerp/licenses"
need_not "$XDG_BIN_HOME/lerp"
need_not "$XDG_DATA_HOME/zsh/site-functions/_lerp"
need_not "$XDG_DATA_HOME/bash-completion/completions/lerp"
need_not "$XDG_DATA_HOME/fish/vendor_completions.d/lerp.fish"
need "$XDG_DATA_HOME/lerp/plugins/org.example.mine/manifest.json"
need "$XDG_BIN_HOME/user-helper"

hypridle="$XDG_CONFIG_HOME/hypr/hypridle.conf"
need "$hypridle"
grep -q 'notify-send keep-me' "$hypridle" || fail 'uninstall removed the user before_sleep_cmd'
if grep -q 'lock-via-ipc.sh' "$hypridle"; then fail 'uninstall left the LerpLock hook'; fi

# --- optional components -----------------------------------------------------
# A missing optional source is skipped; the same source on a required
# component fails the install. This exercises the flag end to end through
# `lerp-dev manifest actions` and install.sh.
cat >"$TMP/optional.toml" <<'EOF'
manifest_version = 1

[rice]
name = "optional-test"
version = "0.0.1"

[assumptions]
platform = "test"

[packages]
required = []
build = []
optional = []

[[components]]
id = "optional-missing-component"
type = "files"
optional = true
[[components.entries]]
source = "no/such/optional-component.txt"
destination = "@config@/lerp/optional-component.txt"
mode = "644"

[[components]]
id = "optional-missing-entry"
type = "files"
[[components.entries]]
source = "no/such/optional-entry.txt"
destination = "@config@/lerp/optional-entry.txt"
mode = "644"
optional = true
EOF

out="$TMP/install-optional.log"
LERP_MANIFEST="$TMP/optional.toml" \
    "$ROOT/install.sh" --skip-deps --skip-build --no-start >"$out" 2>&1 \
    || { cat "$out" >&2; fail 'install failed on a missing optional source'; }
grep -q 'skipped optional source (missing): optional-missing-component' "$out" \
    || { cat "$out" >&2; fail 'optional component was not skipped'; }
grep -q 'skipped optional source (missing): optional-missing-entry' "$out" \
    || { cat "$out" >&2; fail 'optional entry was not skipped'; }
need_not "$XDG_CONFIG_HOME/lerp/optional-component.txt"
need_not "$XDG_CONFIG_HOME/lerp/optional-entry.txt"

sed 's/^optional = true$//' "$TMP/optional.toml" >"$TMP/required.toml"
out="$TMP/install-required.log"
if LERP_MANIFEST="$TMP/required.toml" \
    "$ROOT/install.sh" --skip-deps --skip-build --no-start >"$out" 2>&1; then
    cat "$out" >&2
    fail 'install accepted a missing required source'
fi
grep -q 'source missing: no/such/optional-component.txt' "$out" \
    || { cat "$out" >&2; fail 'install did not name the missing required source'; }

# A later invalid entry must be caught before an earlier valid entry is copied.
cat >"$TMP/preflight.toml" <<'EOF'
manifest_version = 1
[rice]
version = "test"
[[components]]
id = "preflight"
type = "files"
[[components.entries]]
source = "README.md"
destination = "@config@/preflight-test"
[[components.entries]]
source = "no/such/required-file"
destination = "@config@/missing-test"
EOF
if LERP_MANIFEST="$TMP/preflight.toml" \
    "$ROOT/install.sh" --skip-deps --skip-build --no-start >"$out" 2>&1; then
    fail 'install accepted an invalid later entry'
fi
need_not "$XDG_CONFIG_HOME/preflight-test"

sed 's@no/such/required-file@config@' "$TMP/preflight.toml" >"$TMP/wrong-source-type.toml"
if LERP_MANIFEST="$TMP/wrong-source-type.toml" \
    "$ROOT/install.sh" --skip-deps --skip-build --no-start >"$out" 2>&1; then
    fail 'install accepted a directory as a file source'
fi
need_not "$XDG_CONFIG_HOME/preflight-test"

# Unknown actions and destination tokens must be rejected instead of skipped.
sed 's/type = "files"/type = "unknown"/' "$TMP/preflight.toml" >"$TMP/bad-type.toml"
if LERP_MANIFEST="$TMP/bad-type.toml" \
    "$ROOT/install.sh" --skip-deps --skip-build --no-start >"$out" 2>&1; then
    fail 'install accepted an unknown component type'
fi
sed -e 's/@config@\//@unknown@\//' -e 's@no/such/required-file@README.md@' "$TMP/preflight.toml" >"$TMP/bad-token.toml"
if LERP_MANIFEST="$TMP/bad-token.toml" \
    "$ROOT/install.sh" --skip-deps --skip-build --no-start >"$out" 2>&1; then
    fail 'install accepted an unknown destination token'
fi

cat >"$TMP/bad-separator.toml" <<'EOF'
manifest_version = 1
[rice]
version = "test"
[[components]]
id = "bad-separator"
type = "files"
[[components.entries]]
source = "README.md"
destination = "@config@/first\tsecond"
EOF
if LERP_MANIFEST="$TMP/bad-separator.toml" \
    "$ROOT/install.sh" --skip-deps --skip-build --no-start >"$out" 2>&1; then
    fail 'install accepted a tab in an action field'
fi
grep -q 'action contains a tab or newline' "$out" || fail 'installer did not explain the invalid separator'

printf 'install-smoke: ok\n'
