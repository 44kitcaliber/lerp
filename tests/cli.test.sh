#!/bin/sh
# Offline test suite for the unified bin/lerp CLI, shell.toml discovery,
# declarative config export/apply, wallpaper pair listing, and completions.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-cli.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail() { printf 'cli-test: %s\n' "$1" >&2; exit 1; }

CLI="$ROOT/bin/lerp"

# 1. Syntax checks for CLI, shell-select, and shell completions.
sh -n "$ROOT/bin/lerp" || fail 'sh -n bin/lerp failed'
sh -n "$ROOT/bin/lerp-shell-select" || fail 'sh -n bin/lerp-shell-select failed'
bash -n "$ROOT/completions/lerp.bash" || fail 'bash -n completions/lerp.bash failed'
if command -v zsh >/dev/null 2>&1; then
    zsh -n "$ROOT/completions/_lerp" || fail 'zsh -n completions/_lerp failed'
fi
if command -v fish >/dev/null 2>&1; then
    fish -n "$ROOT/completions/lerp.fish" || fail 'fish -n completions/lerp.fish failed'
fi

# Isolated XDG + stub PATH (never touches real HOME or live session).
mkdir -p "$TMP/home" "$TMP/config/lerp" "$TMP/config/quickshell" "$TMP/data" "$TMP/bin"

cat >"$TMP/bin/pgrep" <<'SH'
#!/bin/sh
[ "${FAKE_QS_RUNNING:-0}" = 1 ]
SH
cat >"$TMP/bin/pkill" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >>"${PKILL_LOG:?}"
SH
cat >"$TMP/bin/lerp-config" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >>"${CONFIG_LOG:?}"
SH
cat >"$TMP/bin/qs" <<'SH'
#!/bin/sh
if [ "${FAKE_QS_IPC:-0}" != 1 ]; then
    exit 1
fi
if [ "$1" = "-c" ] && [ "$3" = "ipc" ] && [ "$4" = "show" ]; then
    printf 'target config\ntarget appearance\ntarget wallpapers\ntarget screenshot\ntarget bar\n'
    exit 0
fi
printf '%s\n' "$*" >>"${QS_LOG:?}"
SH
cat >"$TMP/bin/lerp-settings" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >>"${SETTINGS_LOG:?}"
SH
chmod +x "$TMP/bin/pgrep" "$TMP/bin/pkill" "$TMP/bin/lerp-config" "$TMP/bin/qs" "$TMP/bin/lerp-settings"

export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_DATA_HOME="$TMP/data"
export PATH="$TMP/bin:$ROOT/bin:/usr/local/bin:/usr/bin:/bin"
unset HYPRLAND_INSTANCE_SIGNATURE WAYLAND_DISPLAY || true
export PKILL_LOG="$TMP/pkill.log"
export CONFIG_LOG="$TMP/config.log"
export QS_LOG="$TMP/qs.log"
export SETTINGS_LOG="$TMP/settings.log"

# 2. --help, version, unknown command exit code 2.
"$CLI" --help | grep -q 'Unified CLI for the Lerp desktop' || fail '--help output mismatch'
"$CLI" help | grep -q 'config' || fail 'help output mismatch'
"$CLI" version | grep -Eq '^lerp [0-9]+\.[0-9]+\.[0-9]+' || fail 'version output mismatch'

rc=0
"$CLI" no-such-command >"$TMP/unk.out" 2>"$TMP/unk.err" || rc=$?
[ "$rc" -eq 2 ] || fail "unknown command exited $rc instead of 2"
grep -q 'unknown command: no-such-command' "$TMP/unk.err" || fail 'unknown command error text mismatch'

# 3. config export (stdout and file) + config apply (--dry-run and real apply).
cat >"$XDG_CONFIG_HOME/lerp/config.json" <<'JSON'
{
  "_version": 4,
  "bar": {
    "accent": "#0a84ff",
    "barHeight": 28,
    "darkMode": true
  },
  "dock": {
    "iconSize": 57
  }
}
JSON

export_out=$("$CLI" config export)
printf '%s\n' "$export_out" | grep -q '"accent": "#0a84ff"' || fail 'config export stdout missing accent'
"$CLI" config export "$TMP/exported.json"
[ -s "$TMP/exported.json" ] || fail 'config export to file did not write'
grep -q '"iconSize": 57' "$TMP/exported.json" || fail 'config export file missing iconSize'

# Dry-run apply must not invoke lerp-config or modify config.json.
rm -f "$CONFIG_LOG" "$QS_LOG"
dry_out=$("$CLI" config apply "$TMP/exported.json" --dry-run)
printf '%s\n' "$dry_out" | grep -q 'dry-run: set bar.accent = #0a84ff' || fail 'dry-run missing bar.accent'
printf '%s\n' "$dry_out" | grep -q 'dry-run: set bar.darkMode = true' || fail 'dry-run missing bar.darkMode'
printf '%s\n' "$dry_out" | grep -q 'dry-run: set dock.iconSize = 57' || fail 'dry-run missing dock.iconSize'
if printf '%s\n' "$dry_out" | grep -q '_version'; then
    fail 'dry-run attempted to apply _version metadata key'
fi
[ ! -e "$CONFIG_LOG" ] || fail 'dry-run called lerp-config'

# Real apply calls lerp-config set for each key and flushes once when qs is live.
before_hash=$(cksum "$XDG_CONFIG_HOME/lerp/config.json")
FAKE_QS_IPC=1 "$CLI" config apply "$TMP/exported.json" >"$TMP/apply.out"
after_hash=$(cksum "$XDG_CONFIG_HOME/lerp/config.json")
[ "$before_hash" = "$after_hash" ] || fail 'config apply modified config.json directly'
grep -q '^set bar accent #0a84ff$' "$CONFIG_LOG" || fail 'apply did not set bar.accent'
grep -q '^set bar barHeight 28$' "$CONFIG_LOG" || fail 'apply did not set bar.barHeight'
grep -q '^set bar darkMode true$' "$CONFIG_LOG" || fail 'apply did not set bar.darkMode'
grep -q '^set dock iconSize 57$' "$CONFIG_LOG" || fail 'apply did not set dock.iconSize'
grep -q 'ipc call config flush' "$QS_LOG" || fail 'apply did not flush live store'
[ "$(grep -c 'ipc call config flush' "$QS_LOG")" -eq 1 ] || fail 'apply flushed more than once'

# 4. shell list / status / use with shell.toml discovery.
QS="$XDG_CONFIG_HOME/quickshell"
mkdir -p "$QS/Mac/ui" "$QS/LerpShell/kit"
: >"$QS/Mac/shell.qml"
: >"$QS/Mac/ui/qmldir"
cat >"$QS/Mac/shell.toml" <<'TOML'
id = "mac"
name = "Mac"
ui = "ui"
TOML

: >"$QS/LerpShell/shell.qml"
: >"$QS/LerpShell/kit/qmldir"
cat >"$QS/LerpShell/shell.toml" <<'TOML'
id = "shell"
name = "Lerp Shell"
ui = "kit"
TOML

"$CLI" shell use mac >/dev/null
[ "$(readlink "$QS/Lerp")" = "Mac" ] || fail 'shell use mac did not link Mac'
[ "$(readlink "$XDG_DATA_HOME/lerp/qml/UI")" = "$QS/Lerp/ui" ] || fail 'shell use mac UI link wrong'
"$CLI" shell status | grep -q 'active: mac' || fail 'shell status did not report mac'

list_out=$("$CLI" shell list)
printf '%s\n' "$list_out" | grep -q '^\* mac .*Mac' || fail 'shell list missing active mac'
printf '%s\n' "$list_out" | grep -q '^  shell .*Lerp Shell' || fail 'shell list missing shell'

# Switch to LerpShell with custom ui path and --no-restart.
rm -f "$PKILL_LOG"
FAKE_QS_RUNNING=1 "$CLI" shell use shell --no-restart >/dev/null
[ "$(readlink "$QS/Lerp")" = "LerpShell" ] || fail 'shell use shell did not link LerpShell'
[ "$(readlink "$XDG_DATA_HOME/lerp/qml/UI")" = "$QS/Lerp/kit" ] || fail 'shell use shell custom UI link wrong'
[ ! -e "$PKILL_LOG" ] || fail '--no-restart still ran pkill'

# Legacy classic alias still works even when shell.toml sets id = "mac".
"$CLI" shell use classic >/dev/null
[ "$(readlink "$QS/Lerp")" = "Mac" ] || fail 'classic fallback alias broken'

# 5. theme accent validation & appearance modes.
rm -f "$CONFIG_LOG" "$QS_LOG"
for bad in red '#123' '#1234567' '0a84ff' '#zzzzzz'; do
    rc=0
    "$CLI" theme accent "$bad" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 2 ] || fail "theme accent accepted invalid hex '$bad' (rc=$rc)"
done
[ ! -e "$CONFIG_LOG" ] || fail 'invalid accent still invoked lerp-config'

"$CLI" theme accent '#0a84ff' >/dev/null
grep -q '^set bar accent #0a84ff$' "$CONFIG_LOG" || fail 'theme accent did not call lerp-config'

rm -f "$CONFIG_LOG" "$QS_LOG"
FAKE_QS_IPC=1 "$CLI" theme dark >/dev/null
grep -q '^set bar appearanceMode dark$' "$CONFIG_LOG" || fail 'theme dark did not set appearanceMode'
grep -q '^set bar darkMode true$' "$CONFIG_LOG" || fail 'theme dark did not set darkMode'
grep -q 'ipc call appearance set dark' "$QS_LOG" || fail 'theme dark did not notify appearance IPC'

# 6. wallpaper list: detects Light/Dark pair, Day/Night pair, and single files.
WP="$HOME/Pictures/Wallpapers"
mkdir -p "$WP"
: >"$WP/Alpine-Light.jpg"
: >"$WP/Alpine-Dark.jpg"
: >"$WP/Coast_day.png"
: >"$WP/Coast_night.png"
: >"$WP/Forest.webp"

wp_out=$("$CLI" wallpaper list)
printf '%s\n' "$wp_out" | grep -q '^pair .*Alpine .*light=.*Alpine-Light\.jpg .*dark=.*Alpine-Dark\.jpg$' \
    || fail 'wallpaper list did not detect Light/Dark pair'
printf '%s\n' "$wp_out" | grep -q '^pair .*Coast .*light=.*Coast_day\.png .*dark=.*Coast_night\.png$' \
    || fail 'wallpaper list did not detect Day/Night pair'
printf '%s\n' "$wp_out" | grep -q '^file .*Forest .*Forest\.webp$' \
    || fail 'wallpaper list did not list single file'
[ "$(printf '%s\n' "$wp_out" | wc -l)" -eq 3 ] || fail 'wallpaper list duplicated pair entries'

# 7. screenshot, record, settings delegation.
rm -f "$QS_LOG" "$SETTINGS_LOG"
FAKE_QS_IPC=1 "$CLI" screenshot >/dev/null
grep -q 'ipc call screenshot region$' "$QS_LOG" || fail 'screenshot default mode was not region'
FAKE_QS_IPC=1 "$CLI" screenshot window >/dev/null
grep -q 'ipc call screenshot window$' "$QS_LOG" || fail 'screenshot window failed'
FAKE_QS_IPC=1 "$CLI" record >/dev/null
grep -q 'ipc call bar record$' "$QS_LOG" || fail 'record toggle IPC call mismatch'
"$CLI" settings wallpaper >/dev/null
grep -q '^--pane wallpaper$' "$SETTINGS_LOG" || fail 'settings <page> did not map to --pane'

# 8. theme pack list / apply (--dry-run and live stub apply).
"$CLI" theme --help | grep -q 'pack list' || fail 'theme --help missing pack list'
"$CLI" theme pack --help | grep -q 'apply <name-or-dir>' || fail 'theme pack --help mismatch'

empty_pack_out=$("$CLI" theme pack list)
printf '%s\n' "$empty_pack_out" | grep -q 'no theme packs found' || fail 'empty theme pack list mismatch'

# Seed user + data packs (with collision to verify user precedence) and an unrelated dir.
USER_PACK="$XDG_CONFIG_HOME/lerp/themes/nord-dusk"
DATA_PACK_DUP="$XDG_DATA_HOME/lerp/themes/nord-dusk"
DATA_PACK="$XDG_DATA_HOME/lerp/themes/solar-day"
mkdir -p "$USER_PACK/wallpapers" "$DATA_PACK_DUP" "$DATA_PACK/wallpapers" \
    "$XDG_CONFIG_HOME/lerp/themes/not-a-pack" "$XDG_CONFIG_HOME/lerp/themes/.hidden"
cat >"$USER_PACK/theme.toml" <<'TOML'
name = "Nord Dusk"
description = "Arctic dark pack"
appearance = "dark"
accent = "#88c0d0"
TOML
cat >"$USER_PACK/config.json" <<'JSON'
{
  "bar": {
    "barHeight": 30
  },
  "dock": {
    "iconSize": 52
  }
}
JSON
: >"$USER_PACK/wallpapers/fjord-light.png"
: >"$USER_PACK/wallpapers/fjord-dark.png"

cat >"$DATA_PACK_DUP/theme.toml" <<'TOML'
name = "Data Duplicate"
description = "Should be shadowed by user pack"
TOML

cat >"$DATA_PACK/theme.toml" <<'TOML'
[theme]
name = "Solar Day"
description = "Warm light pack"
appearance = "light"
accent = "#268bd2"
TOML
: >"$DATA_PACK/wallpapers/dune.jpg"

pack_list=$("$CLI" theme pack list)
printf '%s\n' "$pack_list" | grep -q '^nord-dusk .*Nord Dusk .*user .*\[theme,config,wallpapers\] .*Arctic dark pack$' \
    || fail "theme pack list missing user nord-dusk: $pack_list"
printf '%s\n' "$pack_list" | grep -q '^solar-day .*Solar Day .*data .*\[theme,wallpapers\] .*Warm light pack$' \
    || fail "theme pack list missing data solar-day: $pack_list"
if printf '%s\n' "$pack_list" | grep -q 'Data Duplicate'; then
    fail 'theme pack list did not prefer user pack over data pack'
fi
if printf '%s\n' "$pack_list" | grep -q 'not-a-pack\|\.hidden'; then
    fail 'theme pack list included invalid or hidden directories'
fi

# Dry-run apply by name (no qs running, must not touch lerp-config or qs).
rm -f "$CONFIG_LOG" "$QS_LOG"
dry_pack=$("$CLI" theme pack apply nord-dusk --dry-run)
printf '%s\n' "$dry_pack" | grep -q "dry-run: theme pack 'Nord Dusk'" || fail 'dry-run pack header missing'
printf '%s\n' "$dry_pack" | grep -q '^dry-run: theme dark$' || fail 'dry-run pack missing appearance'
printf '%s\n' "$dry_pack" | grep -q '^dry-run: theme accent #88c0d0$' || fail 'dry-run pack missing accent'
printf '%s\n' "$dry_pack" | grep -q '^dry-run: set bar.barHeight = 30$' || fail 'dry-run pack missing bar.barHeight'
printf '%s\n' "$dry_pack" | grep -q '^dry-run: set dock.iconSize = 52$' || fail 'dry-run pack missing dock.iconSize'
printf '%s\n' "$dry_pack" | grep -q '^dry-run: wallpaper pair .*fjord-light\.png .*fjord-dark\.png$' \
    || fail 'dry-run pack missing wallpaper pair'
printf '%s\n' "$dry_pack" | grep -q '^dry-run: no changes applied$' || fail 'dry-run pack missing footer'
[ ! -e "$CONFIG_LOG" ] || fail 'theme pack --dry-run invoked lerp-config'
[ ! -e "$QS_LOG" ] || fail 'theme pack --dry-run invoked qs'

# Dry-run apply by explicit directory path with single wallpaper.
EXT_PACK="$TMP/custom-pack"
mkdir -p "$EXT_PACK/wallpapers"
: >"$EXT_PACK/wallpapers/solo.webp"
dry_ext=$("$CLI" theme pack apply --dry-run "$EXT_PACK")
printf '%s\n' "$dry_ext" | grep -q '^dry-run: wallpaper set .*solo\.webp$' \
    || fail 'dry-run explicit dir pack missing single wallpaper set'

# Live stub apply (with pair wallpaper + config.json + theme.toml).
rm -f "$CONFIG_LOG" "$QS_LOG"
FAKE_QS_IPC=1 "$CLI" theme pack apply nord-dusk >"$TMP/pack-apply.out"
grep -q '^set bar appearanceMode dark$' "$CONFIG_LOG" || fail 'pack apply did not set appearanceMode'
grep -q '^set bar darkMode true$' "$CONFIG_LOG" || fail 'pack apply did not set darkMode'
grep -q '^set bar accent #88c0d0$' "$CONFIG_LOG" || fail 'pack apply did not set accent'
grep -q '^set bar barHeight 30$' "$CONFIG_LOG" || fail 'pack apply did not set config.json barHeight'
grep -q '^set dock iconSize 52$' "$CONFIG_LOG" || fail 'pack apply did not set config.json iconSize'
grep -q 'ipc call appearance set dark$' "$QS_LOG" || fail 'pack apply did not call appearance IPC'
grep -q 'ipc call config flush$' "$QS_LOG" || fail 'pack apply did not flush config IPC'
grep -q 'ipc call wallpapers setPair .*fjord-light\.png .*fjord-dark\.png$' "$QS_LOG" \
    || fail 'pack apply did not call wallpapers setPair'
grep -q "theme pack: applied 'Nord Dusk'" "$TMP/pack-apply.out" || fail 'pack apply summary missing'

# Live stub apply for data pack with single wallpaper.
rm -f "$CONFIG_LOG" "$QS_LOG"
FAKE_QS_IPC=1 "$CLI" theme pack apply solar-day >/dev/null
grep -q '^set bar appearanceMode light$' "$CONFIG_LOG" || fail 'solar-day apply did not set light mode'
grep -q '^set bar darkMode false$' "$CONFIG_LOG" || fail 'solar-day apply did not set darkMode false'
grep -q '^set bar accent #268bd2$' "$CONFIG_LOG" || fail 'solar-day apply did not set accent'
grep -q 'ipc call wallpapers set .*dune\.jpg$' "$QS_LOG" || fail 'solar-day apply did not set single wallpaper'

# Error handling: missing pack, empty dir, invalid theme.toml values.
rc=0
"$CLI" theme pack apply no-such-pack >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 1 ] || fail "missing theme pack exited $rc instead of 1"

rc=0
"$CLI" theme pack apply "$XDG_CONFIG_HOME/lerp/themes/not-a-pack" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 1 ] || fail "empty theme pack dir exited $rc instead of 1"

BAD_PACK="$TMP/bad-pack"
mkdir -p "$BAD_PACK"
cat >"$BAD_PACK/theme.toml" <<'TOML'
appearance = "midnight"
TOML
rm -f "$CONFIG_LOG" "$QS_LOG"
rc=0
"$CLI" theme pack apply "$BAD_PACK" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "invalid appearance in theme.toml exited $rc instead of 2"
[ ! -e "$CONFIG_LOG" ] || fail 'invalid theme.toml still called lerp-config'

cat >"$BAD_PACK/theme.toml" <<'TOML'
appearance = "dark"
accent = "not-a-hex"
TOML
rc=0
"$CLI" theme pack apply "$BAD_PACK" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "invalid accent in theme.toml exited $rc instead of 2"
[ ! -e "$CONFIG_LOG" ] || fail 'invalid accent in theme.toml still called lerp-config'

# 9. doctor: healthy vs broken symlink detection.
"$CLI" doctor | grep -q 'doctor: ok' || fail 'doctor failed on healthy sandbox'
ln -sfn "$QS/MissingShell" "$QS/Lerp"
if "$CLI" doctor >"$TMP/doc.out" 2>"$TMP/doc.err"; then
    fail 'doctor did not flag broken shell symlink'
fi
grep -q 'broken:' "$TMP/doc.out" || fail 'doctor output did not report broken symlink'

echo "cli-test: ok"
