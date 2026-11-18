#!/bin/sh
# Sandboxed test for .local/state/lerp entry expansion, backups skip, and preflight.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-restore-state.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

mkdir -p \
    "$tmp/userhome" \
    "$tmp/config/lerp" \
    "$tmp/data" \
    "$tmp/cache" \
    "$tmp/bin-xdg" \
    "$tmp/runtime" \
    "$tmp/state/lerp/backups/existing-keep" \
    "$tmp/state/lerp/backups/20260101-010101/.local/state/lerp/backups/nested"

printf '{"step":1}\n' >"$tmp/state/lerp/backups/20260101-010101/.local/state/lerp/app-state.json"
printf 'backup-other\n' >"$tmp/state/lerp/backups/20260101-010101/.local/state/lerp/other"
printf 'nested\n' >"$tmp/state/lerp/backups/20260101-010101/.local/state/lerp/backups/nested/should-not-copy"

printf '{"step":2}\n' >"$tmp/state/lerp/app-state.json"
printf 'live-other\n' >"$tmp/state/lerp/other"
printf 'keep-me\n' >"$tmp/state/lerp/untouched"
printf 'keep-backup\n' >"$tmp/state/lerp/backups/existing-keep/marker"

run() {
    HOME="$tmp/userhome" \
    XDG_CONFIG_HOME="$tmp/config" \
    XDG_DATA_HOME="$tmp/data" \
    XDG_STATE_HOME="$tmp/state" \
    XDG_CACHE_HOME="$tmp/cache" \
    XDG_BIN_HOME="$tmp/bin-xdg" \
    XDG_RUNTIME_DIR="$tmp/runtime" \
        sh "$root/bin/lerp-restore" "$@"
}

# Dry run leaves state untouched and creates no safety directory.
run 20260101-010101 --dry-run --yes >/dev/null
[ "$(cat "$tmp/state/lerp/app-state.json")" = '{"step":2}' ] \
    || { echo "dry run modified app-state.json" >&2; exit 1; }
[ "$(cat "$tmp/state/lerp/other")" = "live-other" ] \
    || { echo "dry run modified other" >&2; exit 1; }
[ -z "$(find "$tmp/state/lerp/backups" -maxdepth 1 -type d -name 'restore-*' -print)" ] \
    || { echo "dry run created a safety directory" >&2; exit 1; }

# Real restore puts individual .local/state/lerp entries back, saves replaced ones,
# leaves unrelated entries alone, and skips .local/state/lerp/backups.
run 20260101-010101 --yes >/dev/null
[ "$(cat "$tmp/state/lerp/app-state.json")" = '{"step":1}' ] \
    || { echo "app-state.json was not restored" >&2; exit 1; }
[ "$(cat "$tmp/state/lerp/other")" = "backup-other" ] \
    || { echo "other was not restored" >&2; exit 1; }
[ "$(cat "$tmp/state/lerp/untouched")" = "keep-me" ] \
    || { echo "unrelated state file was modified" >&2; exit 1; }
[ "$(cat "$tmp/state/lerp/backups/existing-keep/marker")" = "keep-backup" ] \
    || { echo "existing backup directory was modified" >&2; exit 1; }
[ ! -e "$tmp/state/lerp/backups/nested" ] \
    || { echo "backup's .local/state/lerp/backups entry was not skipped" >&2; exit 1; }

safety=$(find "$tmp/state/lerp/backups" -maxdepth 1 -type d -name 'restore-*' | head -n1)
[ -n "$safety" ] || { echo "no safety copy was created" >&2; exit 1; }
[ "$(cat "$safety/.local/state/lerp/app-state.json")" = '{"step":2}' ] \
    || { echo "safety copy missing previous app-state.json" >&2; exit 1; }
[ "$(cat "$safety/.local/state/lerp/other")" = "live-other" ] \
    || { echo "safety copy missing previous other" >&2; exit 1; }
[ ! -e "$safety/.local/state/lerp/backups" ] \
    || { echo "safety copy unexpectedly included backups" >&2; exit 1; }
[ ! -e "$safety/.local/state/lerp/untouched" ] \
    || { echo "safety copy unexpectedly included untouched sibling" >&2; exit 1; }

# Default XDG_STATE_HOME ($HOME/.local/state) works the same way.
mkdir -p \
    "$tmp/userhome-default/.config" \
    "$tmp/userhome-default/.local/share" \
    "$tmp/userhome-default/.local/state/lerp/backups/20260101-020202/.local/state/lerp" \
    "$tmp/userhome-default/.cache" \
    "$tmp/userhome-default/.local/bin"
printf 'default-old\n' >"$tmp/userhome-default/.local/state/lerp/backups/20260101-020202/.local/state/lerp/app-state.json"
printf 'default-new\n' >"$tmp/userhome-default/.local/state/lerp/app-state.json"
env -u XDG_STATE_HOME -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_CACHE_HOME -u XDG_BIN_HOME \
    HOME="$tmp/userhome-default" XDG_RUNTIME_DIR="$tmp/runtime" \
    sh "$root/bin/lerp-restore" 20260101-020202 --yes >/dev/null
[ "$(cat "$tmp/userhome-default/.local/state/lerp/app-state.json")" = "default-old" ] \
    || { echo "default HOME/.local/state/lerp restore failed" >&2; exit 1; }
default_safety=$(find "$tmp/userhome-default/.local/state/lerp/backups" -maxdepth 1 -type d -name 'restore-*' | head -n1)
[ -n "$default_safety" ] || { echo "default HOME safety copy missing" >&2; exit 1; }
[ "$(cat "$default_safety/.local/state/lerp/app-state.json")" = "default-new" ] \
    || { echo "default HOME safety copy missing overwritten file" >&2; exit 1; }

# Preflight check_not_inside aborts before modifying earlier entries or creating a safety dir.
mkdir -p \
    "$tmp/state/lerp/backups/20260102-010101/.config/lerp" \
    "$tmp/state/lerp/backups/20260102-010101/.local/state/lerp" \
    "$tmp/state/lerp/backups/20260102-010101/state-link"
printf 'restored-config\n' >"$tmp/state/lerp/backups/20260102-010101/.config/lerp/config.json"
printf 'restored-state\n' >"$tmp/state/lerp/backups/20260102-010101/.local/state/lerp/app-state.json"
printf 'link-item\n' >"$tmp/state/lerp/backups/20260102-010101/state-link/item"

printf 'live-config\n' >"$tmp/config/lerp/config.json"
printf 'live-state\n' >"$tmp/state/lerp/app-state.json"
ln -s "$tmp/state" "$tmp/userhome/state-link"

before_safety_count=$(find "$tmp/state/lerp/backups" -maxdepth 1 -type d -name 'restore-*' | wc -l)

if run 20260102-010101 --dry-run --yes >"$tmp/out-dry" 2>&1; then
    echo "dry-run allowed state-link backup" >&2; exit 1
fi
grep -q 'cannot save .* inside itself' "$tmp/out-dry" \
    || { echo "missing check_not_inside message on dry-run" >&2; exit 1; }

if run 20260102-010101 --yes >"$tmp/out-real" 2>&1; then
    echo "real restore allowed state-link backup" >&2; exit 1
fi
grep -q 'cannot save .* inside itself' "$tmp/out-real" \
    || { echo "missing check_not_inside message on real restore" >&2; exit 1; }

[ "$(cat "$tmp/config/lerp/config.json")" = "live-config" ] \
    || { echo "failed restore mutated earlier config entry" >&2; exit 1; }
[ "$(cat "$tmp/state/lerp/app-state.json")" = "live-state" ] \
    || { echo "failed restore mutated earlier state entry" >&2; exit 1; }
after_safety_count=$(find "$tmp/state/lerp/backups" -maxdepth 1 -type d -name 'restore-*' | wc -l)
[ "$after_safety_count" -eq "$before_safety_count" ] \
    || { echo "failed restore created a safety directory" >&2; exit 1; }

echo "restore-state-entry: ok"
