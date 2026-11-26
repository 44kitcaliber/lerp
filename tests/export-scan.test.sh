#!/bin/sh
# Fixture tests for the export safety scanner.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
DEV="${LERP_DEV:-$ROOT/build/tools/lerp-dev}"
if [ ! -x "$DEV" ]; then
    "$ROOT/tools/build-dev.sh" >/dev/null || { echo "export-scan: lerp-dev build failed" >&2; exit 1; }
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-export-scan.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
mkdir -p "$TMP/settings-core/src"
printf '// /home/user/example\n' >"$TMP/settings-core/src/ok.cpp"
if ! "$DEV" export-scan --root "$TMP" >/dev/null 2>"$TMP/err"; then
    cat "$TMP/err" >&2
    echo "export-scan: placeholder paths were rejected" >&2
    exit 1
fi
printf 'int main() { auto p = "/home/%s/private"; }\n' "dpe""joh" >"$TMP/settings-core/src/leak.cpp"
if "$DEV" export-scan --root "$TMP" >/dev/null 2>"$TMP/err"; then
    echo "export-scan: settings-core leak was not found" >&2
    exit 1
fi
grep -q 'settings-core/src/leak.cpp' "$TMP/err" || {
    echo "export-scan: the leak path was not named" >&2
    exit 1
}
echo "export-scan: ok"
