#!/bin/sh
# Motion-literal gate: literals need a token or a reviewed baseline entry.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
DEV="${LERP_DEV:-$ROOT/build/tools/lerp-dev}"
if [ ! -x "$DEV" ]; then
    "$ROOT/tools/build-dev.sh" >/dev/null || { echo "motion-test: lerp-dev build failed" >&2; exit 1; }
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-motion.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
SHELL_PATH=config/quickshell/Lerp
mkdir -p "$TMP/$SHELL_PATH/tests"
fail() { printf 'motion-test: %s\n' "$1" >&2; exit 1; }
run() { "$DEV" motion-literal-check --root "$TMP" --path "$SHELL_PATH" "$@"; }
write() { printf '%s' "$2" >"$TMP/$SHELL_PATH/$1"; }

write bad.qml 'Item { NumberAnimation { duration: 250 } }'
if run >"$TMP/out" 2>"$TMP/err"; then fail 'an unlisted literal passed'; fi
grep -q 'bad.qml:1' "$TMP/err" || fail 'the literal line was not named'
grep -q 'duration: 250' "$TMP/err" || fail 'the literal value was not named'

write ok.qml 'Item { NumberAnimation { duration: 250 } }'
run --update --reason 'test fixture' >/dev/null || fail 'update failed'
run >/dev/null 2>"$TMP/err" || { cat "$TMP/err" >&2; fail 'check after update failed'; }

write ok.qml 'Item { NumberAnimation { duration: 250 } }
Item { NumberAnimation { duration: 300 } }'
if run >/dev/null 2>"$TMP/err"; then fail 'a new literal after update passed'; fi
grep -q 'duration: 300' "$TMP/err" || fail 'the new literal was not named'

write ok.qml 'Item { NumberAnimation { duration: 250 } }
Item { NumberAnimation { duration: 250 } }'
if run >/dev/null 2>"$TMP/err"; then fail 'a second copy of an allowed value passed'; fi
grep -q 'ok.qml:2' "$TMP/err" || fail 'the second copy was not named'

write ok.qml 'Item { }'
if run >/dev/null 2>"$TMP/err"; then fail 'a stale baseline passed'; fi
grep -q 'stale' "$TMP/err" || fail 'the stale entry was not reported'

write ok.qml 'Item { NumberAnimation { duration: 250 } }'
rm -f "$TMP/$SHELL_PATH/tests/motion-literals.json"
run --update >/dev/null || fail 'update without a reason failed'
if run >/dev/null 2>"$TMP/err"; then fail 'an unreviewed reason passed'; fi
grep -q 'unreviewed' "$TMP/err" || fail 'the unreviewed reason was not reported'

rm -f "$TMP/$SHELL_PATH/tests/motion-literals.json"
run --update --reason 'curated reason' >/dev/null
run --update --reason 'ignored' >/dev/null
[ "$(jq -r --arg k "$SHELL_PATH/ok.qml" '.allow[$k].reason' "$TMP/$SHELL_PATH/tests/motion-literals.json")" = 'curated reason' ] ||
    fail 'update did not preserve the curated reason'

write eof.qml 'Item { NumberAnimation { duration: 250 }'
if run >/dev/null 2>"$TMP/err"; then fail 'a literal at end of file was missed'; fi
grep -q 'duration: 250' "$TMP/err" || fail 'the EOF literal was not named'

rm -f "$TMP/$SHELL_PATH"/*.qml "$TMP/$SHELL_PATH/tests/motion-literals.json"
write fine.qml '
Item {
    NumberAnimation { duration: Theme.fast }
    NumberAnimation { duration: Theme.base }
    NumberAnimation { duration: someMs }
    NumberAnimation { duration: 0 }
    NumberAnimation { duration: -1 }
    NumberAnimation { duration: 500 + Math.max(0, extra) }
    // NumberAnimation { duration: 999 }
    /* NumberAnimation { duration: 888 } */
    Component { property string s: "duration: 777" }
}
'
run >/dev/null 2>"$TMP/err" || { cat "$TMP/err" >&2; fail 'tokens/variables/zero/expressions were flagged'; }

rm -f "$TMP/$SHELL_PATH"/*.qml
write ok.qml 'Item { NumberAnimation { duration: 120 } }
Item { NumberAnimation { duration: 120.0 } }'
run --update --reason 'floats' >/dev/null || fail 'float update failed'
[ "$(jq -c --arg k "$SHELL_PATH/ok.qml" '.allow[$k].durations' "$TMP/$SHELL_PATH/tests/motion-literals.json")" = '{"120":2}' ] ||
    fail '120 and 120.0 did not share a key'

rm -f "$TMP/$SHELL_PATH"/*.qml "$TMP/$SHELL_PATH/tests/motion-literals.json"
write fine.qml 'Item { NumberAnimation { duration: Theme.slow } }'
run >/dev/null 2>"$TMP/err" || { cat "$TMP/err" >&2; fail 'a missing baseline with only tokens failed'; }

echo "motion-literal-check: ok"
