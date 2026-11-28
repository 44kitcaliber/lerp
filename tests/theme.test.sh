#!/bin/sh
# lerp-theme: listing, validation, allowlisted apply, backups and state.
# Everything lives in temporary XDG roots; the real config is never read.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
THEME="$ROOT/bin/lerp-theme"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-theme-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
fail() { printf 'theme: %s\n' "$1" >&2; exit 1; }
export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_DATA_HOME="$TMP/data"
export XDG_STATE_HOME="$TMP/state"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME"

run() { "$THEME" "$@"; }

run list >"$TMP/list" || fail 'list failed'
grep -q '^nord ' "$TMP/list" || fail 'list does not show nord'
run show nord >"$TMP/show" || fail 'show failed'
grep -q '#88c0d0' "$TMP/show" || fail 'show does not print the accent'
run show nord --json >"$TMP/show.json" || fail 'show --json failed'
[ "$(jq -r '.id' "$TMP/show.json")" = nord ] || fail 'show --json id changed'
[ "$(jq -r '.accent' "$TMP/show.json")" = '#88c0d0' ] || fail 'show --json accent changed'
[ "$(jq -r '.dark' "$TMP/show.json")" = true ] || fail 'show --json dark changed'

run validate >"$TMP/validate" || fail 'validate rejected the shipped themes'
[ "$(grep -c '^OK' "$TMP/validate")" -eq 4 ] || fail 'validate did not report four themes'
if run show missing >/dev/null 2>"$TMP/err"; then fail 'a missing theme passed'; fi
grep -q 'not found' "$TMP/err" || fail 'missing theme error text changed'
if run show ../nord >/dev/null 2>"$TMP/err"; then fail 'a traversal name passed'; fi
grep -q 'invalid theme name' "$TMP/err" || fail 'traversal error text changed'

if run current >/dev/null 2>"$TMP/err"; then fail 'current passed without state'; fi
grep -q 'no theme applied' "$TMP/err" || fail 'current missing-state text changed'

# Dry run writes nothing.
mkdir -p "$TMP/config/gtk-3.0" "$TMP/config/gtk-4.0"
printf '/* original */\n' >"$TMP/config/gtk-3.0/gtk.css"
printf 'gtk-theme-name=Original\n' >"$TMP/config/gtk-3.0/settings.ini"
printf 'gtk-theme-name=Original\n' >"$TMP/config/gtk-4.0/settings.ini"
run apply nord --dry-run --no-shell >"$TMP/dry" || fail 'dry run failed'
grep -q "changed.*$TMP/config/gtk-3.0/gtk.css" "$TMP/dry" || fail 'dry run did not list gtk.css'
grep -q "$TMP/state/lerp/theme.json" "$TMP/dry" || fail 'dry run did not list the state file'
grep -q 'dry-run: no files written' "$TMP/dry" || fail 'dry run did not promise no writes'
[ "$(cat "$TMP/config/gtk-3.0/gtk.css")" = '/* original */' ] || fail 'dry run changed gtk.css'
[ ! -e "$TMP/state/lerp/theme.json" ] || fail 'dry run wrote the state file'

run apply nord --no-shell >"$TMP/apply" || fail 'apply failed'
grep -q '#2e3440' "$TMP/config/gtk-3.0/gtk.css" || fail 'gtk.css does not carry the theme background'
[ "$(cat "$TMP/config/gtk-3.0/gtk.css.lerp-backup")" = '/* original */' ] ||
    fail 'gtk.css was not backed up'
[ "$(cat "$TMP/config/gtk-3.0/settings.ini")" = 'gtk-theme-name=Original' ] ||
    fail 'a file outside the allowlist was changed'
[ "$(jq -r '.name' "$TMP/config/lerp/theme/colors.json")" = Nord ] || fail 'colors.json name changed'
[ "$(jq -r '.accent' "$TMP/config/lerp/theme/colors.json")" = '#88c0d0' ] || fail 'colors.json accent changed'
[ "$(jq -r '.dark' "$TMP/state/lerp/theme.json")" = true ] || fail 'state dark changed'
qt=$(sed -n 's/^active_colors=//p' "$TMP/config/qt6ct/colors/lerp.conf")
[ "$(printf '%s' "$qt" | awk -F ', ' '{print NF}')" -eq 22 ] || fail 'qt6ct palette does not have 22 roles'
[ "$(printf '%s' "$qt" | awk -F ', ' '{print $1}')" = '#ffeceff4' ] || fail 'qt6ct WindowText changed'
[ "$(printf '%s' "$qt" | awk -F ', ' '{print $13}')" = '#ff88c0d0' ] || fail 'qt6ct Highlight changed'
[ "$(printf '%s' "$qt" | awk -F ', ' '{print $14}')" = '#ff000000' ] || fail 'qt6ct HighlightedText changed'
[ "$(printf '%s' "$qt" | awk -F ', ' '{print $22}')" = '#ff88c0d0' ] || fail 'qt6ct Accent changed'

# Applying again changes nothing and keeps the first backup.
mkdir -p "$TMP/backups-before"
cp -a "$TMP/config/." "$TMP/backups-before/"
run apply nord --no-shell >"$TMP/again" || fail 'second apply failed'
grep -q '0 file(s) changed' "$TMP/again" || fail 'second apply changed files'
[ "$(cat "$TMP/config/gtk-3.0/gtk.css.lerp-backup")" = '/* original */' ] ||
    fail 'the backup was overwritten'

# A light theme writes the light state and its own ansi roles.
run apply solarized --no-shell >/dev/null || fail 'solarized apply failed'
[ "$(jq -r '.dark' "$TMP/state/lerp/theme.json")" = false ] || fail 'light state is not false'
run current >"$TMP/current" || fail 'current failed after apply'
grep -q 'name: Solarized Light' "$TMP/current" || fail 'current name changed'
[ "$(jq -r '.palette.background' "$TMP/state/lerp/theme.json")" = '#fdf6e3' ] ||
    fail 'light background changed'

echo "theme: ok"
