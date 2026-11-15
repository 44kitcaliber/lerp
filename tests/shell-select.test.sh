#!/bin/sh
# Offline test for bin/lerp-shell-select: symlink management, safe migration
# of a pre-split Lerp directory, refusal on conflict, and --status/--list.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-shell-select.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail() { printf 'shell-select-test: %s\n' "$1" >&2; exit 1; }

mkdir -p "$TMP/home" "$TMP/config/quickshell" "$TMP/data" "$TMP/bin"
# Shim pgrep/pkill so tests never touch a real session.
cat >"$TMP/bin/pgrep" <<'SH'
#!/bin/sh
[ "${FAKE_QS_RUNNING:-0}" = 1 ]
SH
cat >"$TMP/bin/pkill" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >"${PKILL_LOG:?}"
SH
chmod +x "$TMP/bin/pgrep" "$TMP/bin/pkill"

export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_DATA_HOME="$TMP/data"
export PATH="$TMP/bin:$PATH"
export PKILL_LOG="$TMP/pkill.log"

CLI="$ROOT/bin/lerp-shell-select"
QS="$XDG_CONFIG_HOME/quickshell"

# 1. Empty state.
"$CLI" --status | grep -q 'active: none' || fail 'empty status mismatch'
"$CLI" --list | grep -q 'no shells installed' || fail 'empty list mismatch'

# 2. Install Mac + a second shell LerpNext + non-shell LerpLock.
mkdir -p "$QS/Mac/ui" "$QS/LerpNext/ui" "$QS/LerpLock" "$QS/LerpSettings"
: >"$QS/Mac/shell.qml"
: >"$QS/Mac/ui/qmldir"
: >"$QS/LerpNext/shell.qml"
: >"$QS/LerpNext/ui/qmldir"
: >"$QS/LerpLock/shell.qml"
: >"$QS/LerpSettings/shell.qml"

# Select mac without a running shell.
"$CLI" mac >/dev/null
[ -L "$QS/Lerp" ] || fail 'Lerp is not a symlink'
[ "$(readlink "$QS/Lerp")" = "Mac" ] || fail 'Lerp did not point to Mac'
[ -L "$XDG_DATA_HOME/lerp/qml/UI" ] || fail 'UI symlink not created'
[ "$(readlink "$XDG_DATA_HOME/lerp/qml/UI")" = "$QS/Lerp/ui" ] || fail 'UI symlink target wrong'
[ ! -e "$PKILL_LOG" ] || fail 'pkill ran when qs was not running'

"$CLI" --status | grep -q 'active: mac' || fail 'status did not report mac'
list_out=$("$CLI" --list)
printf '%s\n' "$list_out" | grep -q '^\* mac' || fail 'list did not mark mac active'
printf '%s\n' "$list_out" | grep -q '^  next' || fail 'list did not include next'
if printf '%s\n' "$list_out" | grep -q 'LerpLock\|LerpSettings'; then
    fail 'list included LerpLock or LerpSettings'
fi

# Switch to next with fake running qs -> restarts only qs -c Lerp.
FAKE_QS_RUNNING=1 "$CLI" next >/dev/null
[ "$(readlink "$QS/Lerp")" = "LerpNext" ] || fail 'Lerp did not switch to LerpNext'
grep -q 'qs -c Lerp\$' "$PKILL_LOG" || fail 'running qs was not restarted'

# 3. Conflict refusal: real Lerp dir -> refuse without deleting.
rm -rf "$QS/Lerp" "$PKILL_LOG"
mkdir -p "$QS/Lerp"
printf 'keep-me\n' >"$QS/Lerp/user-note.txt"
if "$CLI" classic >"$TMP/conflict.out" 2>"$TMP/conflict.err"; then
    fail 'conflict did not refuse'
fi
grep -q 'real directory' "$TMP/conflict.err" || fail 'conflict message unclear'
[ -d "$QS/Lerp" ] && [ ! -L "$QS/Lerp" ] || fail 'conflict modified Lerp directory'
grep -q 'keep-me' "$QS/Lerp/user-note.txt" || fail 'conflict deleted user file'

# 4. shell.toml discovery (id, display name, custom ui path) and --no-restart.
rm -rf "$QS/Lerp" "$QS/Mac" "$QS/LerpNext" "$PKILL_LOG"
mkdir -p "$QS/Mac/ui" "$QS/LerpShell/custom-ui"
: >"$QS/Mac/shell.qml"
: >"$QS/Mac/ui/qmldir"
cat >"$QS/Mac/shell.toml" <<'TOML'
id = "mac"
name = "Mac"
ui = "ui"
TOML
: >"$QS/LerpShell/shell.qml"
: >"$QS/LerpShell/custom-ui/qmldir"
cat >"$QS/LerpShell/shell.toml" <<'TOML'
id = "shell"
name = "Lerp Shell"
ui = "custom-ui"
TOML

"$CLI" mac >/dev/null
[ "$(readlink "$QS/Lerp")" = "Mac" ] || fail 'shell.toml id=mac did not select Mac'
[ "$(readlink "$XDG_DATA_HOME/lerp/qml/UI")" = "$QS/Lerp/ui" ] || fail 'shell.toml ui=ui wrong'
"$CLI" --status | grep -q 'active: mac' || fail 'status did not report shell.toml id'
"$CLI" --list | grep -q '^\* mac .*Mac$' || fail 'list did not display shell.toml name'

FAKE_QS_RUNNING=1 "$CLI" --no-restart shell >/dev/null
[ "$(readlink "$QS/Lerp")" = "LerpShell" ] || fail 'shell.toml id=shell did not select LerpShell'
[ "$(readlink "$XDG_DATA_HOME/lerp/qml/UI")" = "$QS/Lerp/custom-ui" ] || fail 'shell.toml custom ui link wrong'
[ ! -e "$PKILL_LOG" ] || fail '--no-restart still ran pkill'

echo "shell-select: ok"
