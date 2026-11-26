#!/bin/sh
# Fixture tests for the export sanitizers (config, env, user block).
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
DEV="${LERP_DEV:-$ROOT/build/tools/lerp-dev}"
if [ ! -x "$DEV" ]; then
    "$ROOT/tools/build-dev.sh" >/dev/null || { echo "export-sanitize: lerp-dev build failed" >&2; exit 1; }
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-export-sanitize.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
fail() { printf 'export-sanitize: %s\n' "$1" >&2; exit 1; }
home=${HOME:?HOME is not set}

cat >"$TMP/config.json" <<EOF
{
  "bar": {
    "appUsage": {"kitty": 9},
    "emojiRecent": ["x"],
    "wallpaperPath": "$home/Pictures/wall.png",
    "fontFamily": "Inter"
  },
  "list": ["$home/notes"]
}
EOF
"$DEV" sanitize-config "$TMP/config.json" "$TMP/clean.json" >/dev/null || fail 'sanitize-config failed'
[ "$(jq -c '.bar.appUsage' "$TMP/clean.json")" = '{}' ] || fail 'appUsage was not cleared'
[ "$(jq -c '.bar.emojiRecent' "$TMP/clean.json")" = '[]' ] || fail 'emojiRecent was not cleared'
[ "$(jq -r '.bar.wallpaperPath' "$TMP/clean.json")" = '' ] || fail 'wallpaperPath was not cleared'
[ "$(jq -r '.bar.fontFamily' "$TMP/clean.json")" = 'Inter' ] || fail 'a normal preference was changed'
[ "$(jq -r '.list[0]' "$TMP/clean.json")" = '$HOME/notes' ] || fail 'home path was not scrubbed'
[ "$(jq -c '.plugins.enabled' "$TMP/clean.json")" = '[]' ] || fail 'plugins.enabled was not added'

cat >"$TMP/in.env" <<EOF
# home $home/project
export EDITOR=nvim
export PROJECT_DIR=$home/git/project
export API_TOKEN=secret-value
export HTTPS_PROXY=http://proxy:8080
EOF
"$DEV" sanitize-env "$TMP/in.env" "$TMP/out.env" || fail 'sanitize-env failed'
grep -q 'export API_TOKEN=""' "$TMP/out.env" || fail 'secret env was not blanked'
grep -q 'export HTTPS_PROXY=""' "$TMP/out.env" || fail 'proxy env was not blanked'
grep -q 'export EDITOR=nvim' "$TMP/out.env" || fail 'normal env was changed'
if grep -q "$home" "$TMP/out.env"; then fail 'home path survived env sanitizing'; fi

printf 'managed\n-- >>> Lerp user block >>>\nsecret monitor\n-- <<< Lerp user block <<<\nrest\n' >"$TMP/in.lua"
"$DEV" strip-user-block "$TMP/in.lua" "$TMP/out.lua" || fail 'strip-user-block failed'
if grep -q 'secret monitor' "$TMP/out.lua"; then fail 'user block content leaked'; fi
grep -q -- '-- >>> Lerp user block >>>' "$TMP/out.lua" || fail 'the start marker was removed'
grep -q -- '-- <<< Lerp user block <<<' "$TMP/out.lua" || fail 'the end marker was removed'
grep -q 'managed' "$TMP/out.lua" || fail 'managed config was removed'
grep -q 'rest' "$TMP/out.lua" || fail 'content after the block was removed'

echo "export-sanitize: ok"
