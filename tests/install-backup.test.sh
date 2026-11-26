#!/bin/sh
# Install and restore with XDG roots outside HOME and colliding timestamps.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-install-backup.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/home" "$tmp/config" "$tmp/data" "$tmp/state" "$tmp/bin" "$tmp/shims"
cat > "$tmp/shims/date" <<'EOF'
#!/bin/sh
printf '%s\n' 20260101-020202
EOF
chmod +x "$tmp/shims/date"
cat > "$tmp/manifest.toml" <<'EOF'
manifest_version = 1
[rice]
version = "test"
[[components]]
id = "fixture"
type = "files"
[[components.entries]]
source = "README.md"
destination = "@config@/test.conf"
[[components.entries]]
source = "README.md"
destination = "@data@/test.data"
[[components.entries]]
source = "README.md"
destination = "@bin@/test-bin"
[[components.entries]]
source = "README.md"
destination = "@state@/test.state"
EOF
export HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config" XDG_DATA_HOME="$tmp/data"
export XDG_STATE_HOME="$tmp/state" XDG_BIN_HOME="$tmp/bin" LERP_MANIFEST="$tmp/manifest.toml"
PATH="$tmp/shims:$PATH"; export PATH
printf 'config one\n' > "$tmp/config/test.conf"
printf 'data one\n' > "$tmp/data/test.data"
printf 'bin one\n' > "$tmp/bin/test-bin"
printf 'state one\n' > "$tmp/state/test.state"
bash "$root/install.sh" --skip-deps --skip-build --no-start >/dev/null
printf 'config two\n' > "$tmp/config/test.conf"
printf 'data two\n' > "$tmp/data/test.data"
printf 'bin two\n' > "$tmp/bin/test-bin"
printf 'state two\n' > "$tmp/state/test.state"
bash "$root/install.sh" --skip-deps --skip-build --no-start >/dev/null
backups="$tmp/state/lerp/backups"
[ -f "$backups/20260101-020202-2/.config/test.conf" ] || { echo "second backup is missing" >&2; exit 1; }
touch -t 203001010101 "$backups/20260101-020202-2"
sh "$root/bin/lerp-restore" --latest --yes >/dev/null
[ "$(cat "$tmp/config/test.conf")" = 'config two' ] || { echo "config backup restored to the wrong path" >&2; exit 1; }
[ "$(cat "$tmp/data/test.data")" = 'data two' ] || { echo "data backup restored to the wrong path" >&2; exit 1; }
[ "$(cat "$tmp/bin/test-bin")" = 'bin two' ] || { echo "bin backup restored to the wrong path" >&2; exit 1; }
[ "$(cat "$tmp/state/test.state")" = 'state two' ] || { echo "state backup restored to the wrong path" >&2; exit 1; }
sh "$root/bin/lerp-restore" 20260101-020202 --yes >/dev/null
[ "$(cat "$tmp/config/test.conf")" = 'config one' ] || { echo "first backup was overwritten" >&2; exit 1; }

# A user may edit an earlier .new proposal; preserve it on another install.
cat > "$tmp/merge.toml" <<'EOF'
manifest_version = 1
[rice]
version = "test"
[[components]]
id = "merge-fixture"
type = "files"
[[components.entries]]
source = "config/hypr/hyprland.lua"
destination = "@config@/user.lua"
merge = "user-block"
EOF
printf 'user configuration\n' > "$tmp/config/user.lua"
printf 'edited proposal\n' > "$tmp/config/user.lua.new"
export LERP_MANIFEST="$tmp/merge.toml"
bash "$root/install.sh" --skip-deps --skip-build --no-start >/dev/null
[ "$(cat "$tmp/config/user.lua.new")" = 'edited proposal' ] || { echo "existing proposal was overwritten" >&2; exit 1; }
[ -f "$tmp/config/user.lua.new.2" ] || { echo "new proposal was not written" >&2; exit 1; }
bash "$root/install.sh" --skip-deps --skip-build --no-start >/dev/null
[ ! -e "$tmp/config/user.lua.new.3" ] || { echo "identical proposals were duplicated" >&2; exit 1; }

# A symlink may point outside all XDG roots. Its backup must still be recorded
# under the configured destination so restore writes through the same link.
cat > "$tmp/link.toml" <<'EOF'
manifest_version = 1
[rice]
version = "test"
[[components]]
id = "link-fixture"
type = "files"
[[components.entries]]
source = "README.md"
destination = "@config@/linked.conf"
EOF
printf 'linked original\n' > "$tmp/external-file"
ln -s "$tmp/external-file" "$tmp/config/linked.conf"
export LERP_MANIFEST="$tmp/link.toml"
bash "$root/install.sh" --skip-deps --skip-build --no-start >/dev/null
[ -L "$tmp/config/linked.conf" ] || { echo "install replaced the user symlink" >&2; exit 1; }
[ -f "$backups/20260101-020202-3/.config/linked.conf" ] || { echo "symlink target was backed up under the wrong name" >&2; exit 1; }
sh "$root/bin/lerp-restore" 20260101-020202-3 --yes >/dev/null
[ -L "$tmp/config/linked.conf" ] && [ "$(cat "$tmp/external-file")" = 'linked original' ] \
    || { echo "restore did not restore through the user symlink" >&2; exit 1; }
echo "install-backup: ok"
