#!/usr/bin/env bash
# Lerp uninstaller. Removes what install.sh installed, by an explicit list.
# Settings, Hyprland configuration and backups stay unless a purge flag is given.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
MANIFEST="$ROOT/manifest.toml"

HOME_DIR="${HOME:?HOME is not set}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME_DIR/.config}"
DATA_HOME="${XDG_DATA_HOME:-$HOME_DIR/.local/share}"
STATE_HOME="${XDG_STATE_HOME:-$HOME_DIR/.local/state}"
BIN_DIR="${XDG_BIN_HOME:-$HOME_DIR/.local/bin}"

DRY_RUN=0
PURGE=0
PURGE_HYPR=0
KEEP_HELPERS=0

usage() {
    cat <<'EOF'
Usage: ./uninstall.sh [options]

Remove the Lerp rice installed by install.sh. Settings, your Hyprland
configuration and backups are kept unless a purge option is given.
Nothing is backed up before removal. Lerp processes are not stopped.

Options:
  --dry-run        Print what would be removed; change nothing.
  --purge          Also remove ~/.config/lerp (settings, env, user themes),
                   the emoji fontconfig rule and the state folder contents
                   (not backups).
  --purge-hypr     Also remove the shipped Hyprland files (hyprland.lua,
                   lerp.lua, lerp-paths.lua and the shipped conf.d modules).
  --keep-helpers   Keep the lerp-* helpers in BIN.
  -h, --help       This help.

Environment:
  XDG_CONFIG_HOME, XDG_DATA_HOME, XDG_STATE_HOME, XDG_BIN_HOME are honoured.
  LERP_DEV selects the lerp-dev binary (default: build/tools/lerp-dev).
EOF
}

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

manifest() {
    LERP_ROOT="$ROOT" LERP_MANIFEST="$MANIFEST" "$DEV_BIN" manifest "$@"
}

# Remove paths without following a final symlink. Absent paths are silent.
remove_path() {
    local path
    for path in "$@"; do
        [ -e "$path" ] || [ -L "$path" ] || continue
        if ((DRY_RUN)); then
            printf 'would remove %s\n' "$path"
            continue
        fi
        rm -rf -- "$path"
        printf '  removed %s\n' "$path"
    done
}

# Remove manifest "file" rows in one group under a prefix.
remove_manifest_files() {
    local wanted_group="$1" prefix="$2"
    local cid action src dst mode only_if_missing optional group merge
    while IFS=$'\t' read -r cid action src dst mode only_if_missing optional group merge; do
        if [ "$action" = file ] && [ "$group" = "$wanted_group" ]; then
            case "$dst" in
                "$prefix"/*) remove_path "$dst" ;;
            esac
        fi
    done < <(manifest actions)
}

remove_trees() {
    local paths=(
        "$CONFIG_HOME/quickshell/Lerp"
        "$CONFIG_HOME/quickshell/Mac"
        "$CONFIG_HOME/quickshell/LerpSettings"
        "$CONFIG_HOME/quickshell/LerpLock"
        "$CONFIG_HOME/hypr-lerp"
        "$DATA_HOME/hyprdecor"
        "$DATA_HOME/lerp/qml/LerpCore"
        "$DATA_HOME/lerp/qml/SettingsCore"
        "$DATA_HOME/lerp/qml/LerpFiles"
        "$DATA_HOME/lerp/qml/LerpPlugins"
        "$DATA_HOME/lerp/qml/LerpSystem"
        "$DATA_HOME/lerp/qml/UI"
        "$DATA_HOME/lerp/hyprdecor"
        "$DATA_HOME/lerp/themes"
        "$DATA_HOME/lerp/licenses"
    )
    remove_path "${paths[@]}"
}

remove_hypridle_hook() {
    local conf="$CONFIG_HOME/hypr/hypridle.conf"
    [ -f "$conf" ] || return 0
    if ((DRY_RUN)); then
        printf 'would remove hypridle hook from %s\n' "$conf"
        return 0
    fi
    "$DEV_BIN" remove-hypridle-hook "$conf" "sh $CONFIG_HOME/quickshell/LerpLock/lock-via-ipc.sh"
}

purge_hypr() {
    local src
    remove_path \
        "$CONFIG_HOME/hypr/hyprland.lua" \
        "$CONFIG_HOME/hypr/lerp.lua" \
        "$CONFIG_HOME/hypr/lerp-paths.lua"
    for src in "$ROOT"/config/hypr/conf.d/*.lua; do
        [ -f "$src" ] || continue
        remove_path "$CONFIG_HOME/hypr/conf.d/${src##*/}"
    done
}

purge_settings() {
    local entry
    remove_path "$CONFIG_HOME/lerp" "$CONFIG_HOME/fontconfig/conf.d/75-apple-emoji.conf"
    for entry in "$STATE_HOME/lerp"/* "$STATE_HOME/lerp"/.[!.]*; do
        [ "${entry##*/}" = backups ] && continue
        remove_path "$entry"
    done
}

print_header() {
    say "Lerp uninstall"
    say "  config:  $CONFIG_HOME"
    say "  data:    $DATA_HOME"
    say "  helpers: $BIN_DIR"
    ((DRY_RUN)) && say "  mode:    dry run"
    say ""
}

print_footer() {
    cat <<EOF

Uninstall complete.
Kept:
  $CONFIG_HOME/lerp (unless --purge)
  $CONFIG_HOME/hypr (unless --purge-hypr)
  $STATE_HOME/lerp/backups

Log out/in. If Lerp is still running, stop it first; then reload with lerp-reload.
EOF
}

parse_args() {
    while (($#)); do
        case "$1" in
            --dry-run) DRY_RUN=1 ;;
            --purge) PURGE=1 ;;
            --purge-hypr) PURGE_HYPR=1 ;;
            --keep-helpers) KEEP_HELPERS=1 ;;
            -h | --help)
                usage
                exit 0
                ;;
            *)
                printf 'error: unknown option: %s\n\n' "$1" >&2
                usage >&2
                exit 2
                ;;
        esac
        shift
    done
}

locate_dev() {
    DEV_BIN="${LERP_DEV:-$ROOT/build/tools/lerp-dev}"
    [ -x "$DEV_BIN" ] && return 0
    [ -x "$ROOT/tools/build-dev.sh" ] || die "tools/lerp-dev is missing and cannot be built"
    "$ROOT/tools/build-dev.sh" >/dev/null 2>&1 && [ -x "$DEV_BIN" ] ||
        die "could not build tools/lerp-dev (needs cmake, ninja and Qt 6 Core)"
}

main() {
    parse_args "$@"
    [ -f "$MANIFEST" ] || die "manifest.toml not found in $ROOT"
    locate_dev
    print_header

    remove_trees

    if ((!KEEP_HELPERS)); then
        remove_manifest_files helpers "$BIN_DIR"
    fi
    remove_manifest_files completions "$DATA_HOME"
    remove_manifest_files launchers "$DATA_HOME/applications"
    remove_manifest_files session "$DATA_HOME/wayland-sessions"
    remove_hypridle_hook

    if ((PURGE_HYPR)); then
        purge_hypr
    fi
    if ((PURGE)); then
        purge_settings
    fi

    print_footer
}

main "$@"
