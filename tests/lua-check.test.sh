#!/bin/sh
# The Lua syntax gate must accept a good file and reject a bad one.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
DEV="${LERP_DEV:-$ROOT/build/tools/lerp-dev}"
if [ ! -x "$DEV" ]; then
    "$ROOT/tools/build-dev.sh" >/dev/null || { echo "lua-check: lerp-dev build failed" >&2; exit 1; }
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-lua.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
mkdir -p "$TMP/config/hypr"

check() { LERP_ROOT="$TMP" "$DEV" lua-check "$@"; }

printf "hl.bind('SUPER + Z', function() end)\n" >"$TMP/config/hypr/good.lua"
if ! check >"$TMP/out" 2>"$TMP/err"; then
    # No interpreter on this host: the old test skipped too.
    if grep -q 'no Lua interpreter' "$TMP/err"; then
        echo "lua-check: skipped (no Lua interpreter)"
        exit 0
    fi
    cat "$TMP/err" >&2
    echo "lua-check: rejected valid Lua" >&2
    exit 1
fi

printf 'if true then\n' >"$TMP/config/hypr/bad.lua"
if check >"$TMP/out" 2>"$TMP/err"; then
    echo "lua-check: accepted invalid Lua" >&2
    exit 1
fi
grep -q 'bad.lua' "$TMP/err" || { echo "lua-check: failure did not name the file" >&2; exit 1; }
echo "lua-check: ok"
