#!/bin/sh
# The QML timer gate: fast repeating timers need running:, one-shots and slow
# timers do not, and nested braces/strings must not fool the scanner.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
DEV="${LERP_DEV:-$ROOT/build/tools/lerp-dev}"
if [ ! -x "$DEV" ]; then
    "$ROOT/tools/build-dev.sh" >/dev/null || { echo "timer-check: lerp-dev build failed" >&2; exit 1; }
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-timer.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
QML="$TMP/config/quickshell"
mkdir -p "$QML"
fail() { printf 'timer-check: %s\n' "$1" >&2; exit 1; }

run() { "$DEV" timer-check --root "$TMP" --path config/quickshell; }

printf 'Timer { interval: 60; repeat: true; onTriggered: {} }' >"$QML/bad.qml"
if run >"$TMP/out" 2>"$TMP/err"; then fail 'a repeating fast timer without running: passed'; fi
grep -q 'bad.qml' "$TMP/err" || fail 'the failure did not name bad.qml'

rm -f "$QML/bad.qml"
printf 'Timer { interval: 60; repeat: true; running: visible; onTriggered: {} }' >"$QML/good.qml"
run >"$TMP/out" 2>"$TMP/err" || { cat "$TMP/err" >&2; fail 'a gated fast timer failed'; }

rm -f "$QML/good.qml"
printf 'Timer { interval: 60; onTriggered: {} }' >"$QML/once.qml"
run >/dev/null 2>&1 || fail 'a fast one-shot timer failed'

rm -f "$QML/once.qml"
printf 'Timer { interval: 1000; repeat: true; onTriggered: {} }' >"$QML/slow.qml"
run >/dev/null 2>&1 || fail 'a slow repeating timer failed'

rm -f "$QML/slow.qml"
cat >"$QML/nested.qml" <<'EOF'
Item {
    Timer {
        interval: 60
        repeat: true
        property string s: "}"
        onTriggered: { if (true) { console.log("x"); } }
    }
}
EOF
if run >"$TMP/out" 2>"$TMP/err"; then fail 'a nested ungated timer passed'; fi
grep -q 'nested.qml' "$TMP/err" || fail 'the nested failure did not name the file'

rm -f "$QML/nested.qml"
printf 'Timer { interval: 20 * 5; repeat: true; onTriggered: {} }' >"$QML/expr.qml"
if run >"$TMP/out" 2>"$TMP/err"; then fail 'an expression interval was not evaluated'; fi
grep -q 'expr.qml' "$TMP/err" || fail 'the expression failure did not name the file'

echo "timer-check: ok"
