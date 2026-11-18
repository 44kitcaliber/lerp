#!/bin/sh
# Offline test for bin/lerp-restore: dry-run is inert, a real restore puts
# the backup back, and the current target is saved first.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-restore.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/home" "$tmp/config/lerp" "$tmp/state/lerp/backups/20260101-010101/.config/lerp"
printf 'old\n' >"$tmp/state/lerp/backups/20260101-010101/.config/lerp/config.json"
printf 'new\n' >"$tmp/config/lerp/config.json"

run() {
    HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config" XDG_STATE_HOME="$tmp/state" \
        sh "$root/bin/lerp-restore" "$@"
}

run --list | grep -q '20260101-010101' || { echo "--list did not show the backup" >&2; exit 1; }

run --latest --dry-run --yes >/dev/null
[ "$(cat "$tmp/config/lerp/config.json")" = "new" ] \
    || { echo "dry run changed the live file" >&2; exit 1; }
[ -z "$(find "$tmp/state/lerp/backups" -maxdepth 1 -type d -name 'restore-*' -print)" ] \
    || { echo "dry run created a safety directory" >&2; exit 1; }
printf 'n\n' | run 20260101-010101 >/dev/null
[ -z "$(find "$tmp/state/lerp/backups" -maxdepth 1 -type d -name 'restore-*' -print)" ] \
    || { echo "cancelled restore created a safety directory" >&2; exit 1; }

mkdir -p "$tmp/bin"
cat > "$tmp/bin/date" <<'EOF'
#!/bin/sh
printf '%s\n' 20260101-020202
EOF
chmod +x "$tmp/bin/date"
PATH="$tmp/bin:$PATH"
export PATH

run --latest --yes >/dev/null
[ "$(cat "$tmp/config/lerp/config.json")" = "old" ] \
    || { echo "restore did not put the backup back" >&2; exit 1; }

safety=$(find "$tmp/state/lerp/backups" -maxdepth 1 -type d -name 'restore-*' | head -n1)
[ -n "$safety" ] || { echo "no safety copy was written" >&2; exit 1; }
[ "$(cat "$safety/.config/lerp/config.json")" = "new" ] \
    || { echo "safety copy does not hold the replaced file" >&2; exit 1; }
printf 'newer\n' > "$tmp/config/lerp/config.json"
run 20260101-010101 --yes >/dev/null
[ "$(cat "$safety/.config/lerp/config.json")" = "new" ] \
    || { echo "a second restore overwrote the first safety copy" >&2; exit 1; }
[ "$(find "$tmp/state/lerp/backups" -maxdepth 1 -type d -name 'restore-*' | wc -l)" -eq 2 ] \
    || { echo "restores in the same second did not get separate safety copies" >&2; exit 1; }

if run ../../etc --yes >/dev/null 2>&1; then
    echo "an invalid backup name was accepted" >&2
    exit 1
fi

# Update backups may carry a directory or a tar under lerp-config.
mkdir -p "$tmp/state/lerp/backups/update-20260102-010101/lerp-config"
printf 'dir-old
' >"$tmp/state/lerp/backups/update-20260102-010101/lerp-config/config.json"
run update-20260102-010101 --yes >/dev/null
[ "$(cat "$tmp/config/lerp/config.json")" = "dir-old" ] \
    || { echo "directory backup was not restored" >&2; exit 1; }

mkdir -p "$tmp/state/lerp/backups/update-20260103-010101" "$tmp/tar-src/lerp-config"
printf 'tar-old
' >"$tmp/tar-src/lerp-config/config.json"
tar -C "$tmp/tar-src" -cf "$tmp/state/lerp/backups/update-20260103-010101/lerp-config.tar" lerp-config
run update-20260103-010101 --yes >/dev/null
[ "$(cat "$tmp/config/lerp/config.json")" = "tar-old" ] \
    || { echo "tar backup was not restored" >&2; exit 1; }

mkdir -p "$tmp/state/lerp/backups/update-20260104-010101"
printf 'not a tar\n' >"$tmp/state/lerp/backups/update-20260104-010101/lerp-config.tar"
if run update-20260104-010101 --yes >/dev/null 2>&1; then
    echo "a corrupt tar was accepted" >&2; exit 1
fi
[ "$(cat "$tmp/config/lerp/config.json")" = "tar-old" ] \
    || { echo "corrupt tar changed the live config" >&2; exit 1; }
if HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/empty-config" XDG_STATE_HOME="$tmp/state" \
    sh "$root/bin/lerp-restore" update-20260104-010101 --yes >/dev/null 2>&1; then
    echo "a corrupt tar was accepted for a missing target" >&2; exit 1
fi
[ ! -e "$tmp/empty-config" ] || { echo "corrupt tar created the target directory" >&2; exit 1; }

mkdir -p "$tmp/state/lerp/backups/update-20260105-010101" "$tmp/traversal-src"
printf 'escape\n' >"$tmp/traversal-src/escape"
tar -C "$tmp/traversal-src" --transform='s,^escape$,../escape,' \
    -cf "$tmp/state/lerp/backups/update-20260105-010101/lerp-config.tar" escape
if run update-20260105-010101 --yes >/dev/null 2>&1; then
    echo "a path-traversal tar was accepted" >&2; exit 1
fi
[ ! -e "$tmp/escape" ] || { echo "path traversal wrote outside the config" >&2; exit 1; }

# lerp-update archives the directory as lerp/, and uses a numeric
# suffix when multiple backups are made in the same second.
mkdir -p "$tmp/state/lerp/backups/update-20260106-010101-2" "$tmp/update-src/lerp"
printf 'updater-format\n' > "$tmp/update-src/lerp/config.json"
tar -C "$tmp/update-src" -cf "$tmp/state/lerp/backups/update-20260106-010101-2/lerp-config.tar" lerp
touch -t 203001010101 "$tmp/state/lerp/backups/update-20260106-010101-2"
run --latest --yes >/dev/null
[ "$(cat "$tmp/config/lerp/config.json")" = "updater-format" ] \
    || { echo "latest numbered updater backup did not restore" >&2; exit 1; }

mkdir -p "$tmp/state/lerp/backups/20260107-010101/folder with spaces"
printf 'restored\n' > "$tmp/state/lerp/backups/20260107-010101/folder with spaces/item"
run 20260107-010101 --yes >/dev/null
test_home="$tmp/home"
[ "$(cat "$test_home/folder with spaces/item")" = restored ] \
    || { echo "backup entry with spaces did not restore" >&2; exit 1; }

# A destination symlink can resolve to an ancestor of the safety directory.
# Following it while making a safety copy would copy the backup into itself.
mkdir -p "$tmp/state/lerp/backups/20260108-010101/state-link"
printf 'old\n' > "$tmp/state/lerp/backups/20260108-010101/state-link/item"
ln -s "$tmp/state" "$test_home/state-link"
if run 20260108-010101 --dry-run --yes > "$tmp/out" 2>&1; then
    echo "restore allowed a recursive safety copy through a symlink" >&2; exit 1
fi
grep -q 'cannot save .* inside itself' "$tmp/out"

mkdir -p "$tmp/custom-backups/20260109-010101/.config"
printf 'custom\n' > "$tmp/custom-backups/20260109-010101/.config/custom.conf"
LERP_RICE_BACKUP_DIR="$tmp/custom-backups" run --latest --yes >/dev/null
[ "$(cat "$tmp/config/custom.conf")" = custom ] \
    || { echo "custom backup root was not restored" >&2; exit 1; }

echo "restore: ok"
