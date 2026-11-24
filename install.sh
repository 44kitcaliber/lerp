#!/usr/bin/env bash
# Applies the Lerp desktop from this checkout to the user's XDG directories.
# Nothing is installed with a package manager, nothing runs as root and no
# service is enabled. What to install comes from manifest.toml.
set -euo pipefail

HOME_DIR=${HOME:?HOME is not set}

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CONFIG_ROOT=${XDG_CONFIG_HOME:-$HOME_DIR/.config}
DATA_ROOT=${XDG_DATA_HOME:-$HOME_DIR/.local/share}
STATE_ROOT=${XDG_STATE_HOME:-$HOME_DIR/.local/state}
BIN_ROOT=${XDG_BIN_HOME:-$HOME_DIR/.local/bin}
CACHE_ROOT=${XDG_CACHE_HOME:-$HOME_DIR/.cache}
TIMESTAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_ROOT=${LERP_RICE_BACKUP_DIR:-$STATE_ROOT/lerp/backups}
SNAPSHOT_DIR=""

MANIFEST=${LERP_MANIFEST:-$ROOT/manifest.toml}
DEV_BIN=""
ACTIONS=""
VERSION=""

# shellcheck source=lib/lerp-common.sh
. "$ROOT/lib/lerp-common.sh"

DRY_RUN=0
NO_BACKUP=0
SKIP_BUILD=0
SKIP_HYPR=0
SKIP_DEPS=0
NO_START=0
FORCE=0
VERBOSE=0

OPTIONAL_TOOLS=(
    grim slurp wl-copy cliphist notify-send brightnessctl ddcutil nmcli bluetoothctl
    wpctl playerctl awww ffmpeg wf-recorder hyprpicker hyprsunset fastfetch hypridle
    flatpak powerprofilesctl gsettings xdg-user-dir fc-match magick kitty nautilus
    zen-browser fcitx5 fcitx5-remote sensors system-config-printer gnome-keyring-daemon
    orca nc wtype
)

fields=()

usage() {
    cat <<'EOF'
Usage: ./install.sh [options]

Applies the Lerp desktop from this checkout to your XDG directories.
Nothing is installed with a package manager and nothing runs as root.

Options:
  --dry-run       Print what would change; write nothing
  --no-backup     Replace files without saving a copy first
  --skip-build    Do not run build steps; skip build-tool checks
  --skip-hypr     Leave the Hyprland config files alone
  --skip-deps     Do not check for dependencies
  --no-start      Do not offer to start Lerp at the end
  --force         Reinstall files and trees even when they are identical
  --verbose       Print each command and trace the script
  -h, --help      Show this help
EOF
}

say() { printf '%s\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
lerp_dev() { LERP_ROOT=$ROOT LERP_MANIFEST=$MANIFEST "$DEV_BIN" "$@"; }
path_exists() { [ -e "$1" ] || [ -L "$1" ]; }
pkg_exists() { pkg-config --exists "$@" 2>/dev/null; }

run() {
    if [ "$VERBOSE" = 1 ]; then
        printf '+ %s\n' "$*"
    fi
    "$@"
}

join_list() {
    local out="" item
    for item in "$@"; do
        out=${out:+$out, }$item
    done
    printf '%s' "$out"
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case $1 in
            --dry-run) DRY_RUN=1 ;;
            --no-backup) NO_BACKUP=1 ;;
            --skip-build) SKIP_BUILD=1 ;;
            --skip-hypr) SKIP_HYPR=1 ;;
            --skip-deps) SKIP_DEPS=1 ;;
            --no-start) NO_START=1 ;;
            --force) FORCE=1 ;;
            --verbose) VERBOSE=1 ;;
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

locate_lerp_dev() {
    DEV_BIN=$(lerp_find_dev "$ROOT" 1 1) ||
        die "could not locate or build tools/lerp-dev (needs cmake, ninja and Qt 6 Core)"
}

validate_manifest() {
    lerp_dev manifest validate >/dev/null || die "manifest validation failed"
    ACTIONS=$(lerp_dev manifest actions) || die "could not read manifest actions"
    VERSION=$(lerp_dev manifest json | jq -r '.rice.version // empty' 2>/dev/null) || VERSION=""
    [ -n "$VERSION" ] || die "manifest has no valid rice version"
}

version_lt() {
    local lowest
    [ "$1" = "$2" ] && return 1
    lowest=$(printf '%s\n%s\n' "$1" "$2" | sort -V)
    lowest=${lowest%%$'\n'*}
    [ "$lowest" = "$1" ]
}

check_hyprland_version() {
    local ver=""
    pkg_exists hyprland || return 0
    ver=$(pkg-config --modversion hyprland 2>/dev/null) || ver=""
    ver=${ver%%[!0-9.]*}
    [ -n "$ver" ] || return 0
    if version_lt "$ver" 0.55; then
        warn "Hyprland $ver is older than 0.55; Lerp's Lua dispatches need 0.55 or newer"
    elif version_lt "$ver" 0.57; then
        warn "Hyprland $ver is older than 0.57; the compositor window plugin will be skipped"
    fi
}

check_dependencies() {
    local missing=() optional=() cmd tool
    for cmd in qs hyprctl jq pkg-config; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if command -v pkg-config >/dev/null 2>&1 && ! pkg_exists hyprland; then
        if [ "$SKIP_BUILD" = 1 ]; then
            warn "Hyprland headers not found; --skip-build is set, so the plugin will not be built"
        else
            missing+=("Hyprland headers (pkg-config --exists hyprland)")
        fi
    fi
    if [ "$SKIP_BUILD" = 0 ]; then
        for cmd in g++ cmake ninja; do
            command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
        done
        pkg_exists lua5.4 || missing+=("lua5.4 pkg-config")
        pkg_exists Qt6Core Qt6Qml || missing+=("Qt 6 Core/Qml development files")
    fi

    for tool in "${OPTIONAL_TOOLS[@]}"; do
        command -v "$tool" >/dev/null 2>&1 || optional+=("$tool")
    done
    if [ "${#optional[@]}" -gt 0 ]; then
        say "optional tools not found (their features stay off): $(join_list "${optional[@]}")"
    fi

    check_hyprland_version

    if [ "${#missing[@]}" -gt 0 ]; then
        warn "missing required dependencies: $(join_list "${missing[@]}")"
        printf '\n'
        say "Install the packages listed in manifest.toml [packages] with your package manager."
        say "Then run ./install.sh again. --skip-deps skips this check."
        die "required dependencies are missing"
    fi
}

print_banner() {
    say "Lerp $VERSION"
    say "  root:     $ROOT"
    say "  config:   $CONFIG_ROOT"
    say "  data:     $DATA_ROOT"
    say "  helpers:  $BIN_ROOT"
    say "  backups:  $BACKUP_ROOT"
    if [ "$DRY_RUN" = 1 ]; then
        say "  mode:     dry run (nothing will be written)"
    fi
    printf '\n'
}

# Splits one tab-separated action row into the global "fields" array. Unlike
# read with IFS=tab, empty fields are kept.
split_row() {
    local rest=$1
    fields=()
    while [[ $rest == *$'\t'* ]]; do
        fields+=("${rest%%$'\t'*}")
        rest=${rest#*$'\t'}
    done
    fields+=("$rest")
}

resolve_src() {
    case $1 in
        /*) printf '%s' "$1" ;;
        *) printf '%s' "$ROOT/$1" ;;
    esac
}

apply_row() {
    local line=$1
    [ -n "$line" ] || return 0
    split_row "$line"
    local id=${fields[0]-} action=${fields[1]-} source=${fields[2]-} dest=${fields[3]-}
    local mode=${fields[4]-} only=${fields[5]-} optional=${fields[6]-}
    local group=${fields[7]-} merge=${fields[8]-} src

    if [ "$group" = hypr ] && [ "$SKIP_HYPR" = 1 ]; then
        say "skipped (--skip-hypr): $id"
        return 0
    fi
    if [ "$optional" = 1 ] && { [ "$action" = tree ] || [ "$action" = file ]; }; then
        src=$(resolve_src "$source")
        if { [ "$action" = tree ] && [ ! -d "$src" ]; } || { [ "$action" = file ] && [ ! -f "$src" ]; }; then
            say "skipped optional source (missing): $id $source"
            return 0
        fi
    fi

    [ -n "$mode" ] && [ "$mode" != "-" ] || mode=644
    case $action in
        tree) sync_tree "$id" "$source" "$dest" ;;
        file) install_file "$source" "$dest" "$mode" "$only" "$merge" ;;
        build) build_step "$id" "$source" "$optional" ;;
        *) warn "$id: unsupported action '$action'" ;;
    esac
}

apply_rows() {
    local line
    while IFS= read -r line; do
        apply_row "$line"
    done <<<"$ACTIONS"
}

# Tree comparisons ignore build leftovers, logs, and compiled shell shaders.
ignored_name() {
    case ${1##*/} in
        *.pyc | *.log | *.bak) return 0 ;;
        *.qsb) [ "$2" = shell ] ;;
        *) return 1 ;;
    esac
}

tree_matches() {
    local src=$1 dest=$2 id=$3 f rel
    while IFS= read -r -d '' f; do
        rel=${f#"$src"/}
        ignored_name "$rel" "$id" && continue
        if [ -L "$f" ]; then
            [ -L "$dest/$rel" ] && [ "$(readlink -- "$f")" = "$(readlink -- "$dest/$rel")" ] || return 1
        elif ! cmp -s -- "$f" "$dest/$rel"; then
            return 1
        fi
    done < <(find "$src" \( -name .git -o -name __pycache__ \) -prune -o \( -type f -o -type l \) -print0)
    return 0
}

sync_tree() {
    local id=$1 rel=$2 dest=$3 src
    src=$(resolve_src "$2")
    [ -d "$src" ] || die "$id: source directory missing: $rel"
    if [ "$FORCE" = 0 ] && [ -d "$dest" ] && tree_matches "$src" "$dest" "$id"; then
        say "unchanged: $dest"
        return 0
    fi
    if [ "$DRY_RUN" = 1 ]; then
        say "would sync $rel -> $dest (existing user files are kept)"
        return 0
    fi
    backup_path "$dest"
    run mkdir -p -- "$dest"
    if [ -e "$src/.git" ]; then
        (cd -- "$src" && tar --exclude=.git --exclude=__pycache__ -cf - .) | (cd -- "$dest" && tar -xf -)
    else
        run cp -a -- "$src/." "$dest/"
    fi
    say "synced: $dest"
}

build_step() {
    local id=$1 command=$2 optional=${3:-0}
    if [ "$SKIP_BUILD" = 1 ]; then
        say "skipped build (--skip-build): $id"
        return 0
    fi
    if [ "$optional" = 1 ]; then
        local script=""
        case $command in
            "sh "*)
                script=${command#sh }
                script=${script%% *}
                ;;
        esac
        if [ -n "$script" ] && [ ! -f "$script" ]; then
            say "skipped optional build (sibling source absent): $id"
            return 0
        fi
    fi
    if [ "$DRY_RUN" = 1 ]; then
        say "would build ($id): $command"
        return 0
    fi
    say "building: $id"
    if ! (cd -- "$ROOT" && run sh -c "$command"); then
        die "$id build failed; fix the toolchain/dependencies above or re-run with --skip-build"
    fi
}

ensure_snapshot() {
    local n=1 candidate
    [ -n "$SNAPSHOT_DIR" ] && return 0
    mkdir -p -- "$BACKUP_ROOT" || die "cannot create $BACKUP_ROOT"
    candidate=$BACKUP_ROOT/$TIMESTAMP
    while ! mkdir -- "$candidate" 2>/dev/null; do
        [ -d "$candidate" ] || die "cannot create backup directory $candidate"
        n=$((n + 1))
        candidate=$BACKUP_ROOT/$TIMESTAMP-$n
    done
    SNAPSHOT_DIR=$candidate
}

relative_backup_name() {
    local p=$1
    case $p in
        "$CONFIG_ROOT"/*) printf '.config/%s' "${p#"$CONFIG_ROOT"/}" ;;
        "$DATA_ROOT"/*) printf '.local/share/%s' "${p#"$DATA_ROOT"/}" ;;
        "$STATE_ROOT"/*) printf '.local/state/%s' "${p#"$STATE_ROOT"/}" ;;
        "$BIN_ROOT"/*) printf '.local/bin/%s' "${p#"$BIN_ROOT"/}" ;;
        "$CACHE_ROOT"/*) printf '.cache/%s' "${p#"$CACHE_ROOT"/}" ;;
        "$HOME_DIR"/*) printf '%s' "${p#"$HOME_DIR"/}" ;;
        *) basename -- "$p" ;;
    esac
}

# Prints a path inside the snapshot that no earlier item has taken.
snapshot_slot() {
    local rel n=2 path
    rel=$(relative_backup_name "$1")
    path=$SNAPSHOT_DIR/$rel
    while path_exists "$path"; do
        path=$SNAPSHOT_DIR/$rel-$n
        n=$((n + 1))
    done
    printf '%s' "$path"
}

# Copies SRC into the run snapshot, dereferencing live links and preserving dangling ones.
backup_path() {
    local src=$1 slot
    [ "$DRY_RUN" = 0 ] && path_exists "$src" || return 0
    if [ "$NO_BACKUP" = 1 ]; then
        info "no-backup: leaving $src in place until replaced"
        return 0
    fi
    ensure_snapshot
    slot=$(snapshot_slot "$src")
    run mkdir -p -- "$(dirname -- "$slot")"
    if [ -e "$src" ]; then
        run cp -RLp -- "$src" "$slot"
    else
        run cp -a -- "$src" "$slot"
    fi
    info "backup: $src -> $slot"
}

# Writes the shipped file next to a destination that has no user-block markers.
# The destination itself is never changed.
keep_without_markers() {
    local rel=$1 dest=$2 mode=$3 src proposal n=1
    src=$(resolve_src "$1")
    proposal=$dest.new
    while path_exists "$proposal"; do
        if cmp -s -- "$src" "$proposal"; then
            say "kept existing proposal: $proposal"
            return 0
        fi
        n=$((n + 1))
        proposal=$dest.new.$n
    done
    if [ "$DRY_RUN" = 1 ]; then
        say "would keep $dest (no user-block markers) and write $proposal"
        return 0
    fi
    run install -D -m "$mode" -- "$src" "$proposal"
    warn "$dest has no Lerp user-block markers; kept it and wrote $proposal"
    warn "move your machine settings into the user block or conf.d/99-local.lua, then re-run install.sh"
}

# Installs a file whose destination is a symlink through the link, so the link
# itself survives. An unresolvable link (a loop) is replaced.
install_file() {
    local rel=$1 dest=$2 mode=$3 only=$4 merge=$5
    local src target merged rc=0
    src=$(resolve_src "$1")

    [ -f "$src" ] || die "source file missing: $rel"

    if [ "$only" = 1 ] && path_exists "$dest"; then
        say "kept existing: $dest"
        return 0
    fi

    target=$dest
    if [ -L "$dest" ]; then
        if target=$(readlink -f -- "$dest" 2>/dev/null) && [ -n "$target" ]; then
            say "writing through symlink: $dest -> $target"
        else
            target=$dest
        fi
    fi

    if [ "$merge" = user-block ] && path_exists "$target"; then
        merged=$(mktemp)
        lerp_dev merge-user-block "$src" "$target" >"$merged" || rc=$?
        case $rc in
            0)
                write_file "$rel" "$dest" "$target" "$mode" "$merged" 1
                rm -f -- "$merged"
                return 0
                ;;
            10) rm -f -- "$merged" ;;
            11)
                rm -f -- "$merged"
                keep_without_markers "$rel" "$dest" "$mode"
                return 0
                ;;
            *)
                rm -f -- "$merged"
                die "could not merge the user block into $dest"
                ;;
        esac
    fi

    write_file "$rel" "$dest" "$target" "$mode" "$src" 0
}

write_file() {
    local rel=$1 dest=$2 target=$3 mode=$4 src_file=$5 preserved=$6
    if [ "$FORCE" = 0 ] && [ -f "$target" ] && cmp -s -- "$src_file" "$target"; then
        say "unchanged: $dest"
        return 0
    fi
    if [ "$DRY_RUN" = 1 ]; then
        if [ "$preserved" = 1 ]; then
            say "would install $rel -> $dest (mode $mode, preserving the user block)"
        else
            say "would install $rel -> $dest (mode $mode)"
        fi
        return 0
    fi
    backup_path "$dest"
    if [ -L "$target" ]; then
        run rm -f -- "$target"
    fi
    run install -D -m "$mode" -- "$src_file" "$target"
    if [ "$preserved" = 1 ]; then
        say "installed: $dest (user block preserved)"
    else
        say "installed: $dest"
    fi
}

link_active_shell() {
    local link=$CONFIG_ROOT/quickshell/Lerp mac_dir=$CONFIG_ROOT/quickshell/Mac
    if path_exists "$link"; then
        return 0
    fi
    if [ "$DRY_RUN" = 1 ]; then
        say "would link $link -> Mac (if $mac_dir is installed)"
        return 0
    fi
    if [ ! -d "$mac_dir" ]; then
        info "Mac shell not installed (mac repo absent): skipping $link"
        return 0
    fi
    run ln -sfn -- Mac "$link"
    say "linked: $link -> Mac"
}

link_ui_module() {
    local link=$DATA_ROOT/lerp/qml/UI target=$CONFIG_ROOT/quickshell/Lerp/ui
    if [ "$DRY_RUN" = 1 ]; then
        say "would link $link -> $target"
        return 0
    fi
    if ! lerp_link_ui "$target" "$DATA_ROOT/lerp/qml" 1; then
        info "UI source not installed (mac absent): skipping $link"
        return 0
    fi
    say "linked: $link -> $target"
}

print_summary() {
    if [ -n "$SNAPSHOT_DIR" ]; then
        say "  backups: $SNAPSHOT_DIR"
    fi
    say "Lerp installed."
    say "  reload the shell:    $BIN_ROOT/lerp-reload"
    say "  log:                 $STATE_ROOT/lerp/Lerp.log"
    say "  window diagnostics:  $BIN_ROOT/lerp-window-doctor"
}

start_lerp() {
    lerp_start_detached sh "$BIN_ROOT/lerp-start"
    say "starting Lerp"
}

offer_start() {
    local answer=""
    [ "$NO_START" = 0 ] && [ -t 0 ] && command -v qs >/dev/null 2>&1 || return 0
    printf 'Start Lerp now? [Y/n] '
    read -r answer || true
    case ${answer,,} in
        '' | y | yes) start_lerp ;;
        *) say "not started" ;;
    esac
}

main() {
    parse_args "$@"
    if [ "$VERBOSE" = 1 ]; then
        set -x
    fi

    [ -f "$MANIFEST" ] || die "manifest.toml not found in $ROOT"
    locate_lerp_dev
    validate_manifest

    if [ "$SKIP_DEPS" = 1 ]; then
        say "dependency checks skipped"
    else
        check_dependencies
    fi

    print_banner
    apply_rows
    link_active_shell
    link_ui_module

    if [ "$DRY_RUN" = 1 ]; then
        printf '\ndry run complete; no files were changed\n'
        exit 0
    fi

    mkdir -p -- "$STATE_ROOT/lerp" 2>/dev/null || true
    printf '%s\n' "$ROOT" >"$STATE_ROOT/lerp/rice-root" 2>/dev/null || true
    print_summary
    offer_start
}

main "$@"
