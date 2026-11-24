#!/usr/bin/env bash
# Interactive installer for Lerp (https://github.com/thelerp/lerp).
# Run from a checkout (./setup.sh) or standalone via curl.
set -euo pipefail

ORG=${LERP_ORG_URL:-https://github.com/thelerp}
HOME_DIR=${HOME:?HOME is not set}
DATA_ROOT=${XDG_DATA_HOME:-$HOME_DIR/.local/share}
BIN_ROOT=${XDG_BIN_HOME:-$HOME_DIR/.local/bin}

DRY_RUN=0
ASSUME_YES=0
COMPOSITOR=""       # hyprlerp | stock
PKG_MODE=""         # full | core | skip
DO_SERVICES=""      # yes | no
INSTALL_SESSION=""  # yes | no
WORKSPACE=""
LOCAL_LERP=""

if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    _here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
    [ -f "$_here/install.sh" ] && [ -f "$_here/manifest.toml" ] && LOCAL_LERP=$_here
fi

# Minimal ANSI styling (respects NO_COLOR and non-TTY).
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    B=$'\033[1m' D=$'\033[2m' A=$'\033[38;5;75m' G=$'\033[38;5;114m'
    Y=$'\033[38;5;221m' R=$'\033[38;5;203m' Z=$'\033[0m'
else
    B="" D="" A="" G="" Y="" R="" Z=""
fi

die()  { printf '%serror:%s %s\n' "$R" "$Z" "$*" >&2; exit 1; }
note() { printf '  %s%s%s\n' "$D" "$*" "$Z"; }
warn() { printf '  %s!%s %s\n' "$Y" "$Z" "$*" >&2; }
done_line() { printf '  %s✓%s %s\n' "$G" "$Z" "$*"; }

usage() {
    cat <<'EOF'
usage: ./setup.sh [options]

  --workspace <dir>   where to keep the lerp repos (default: ../ or ~/lerp)
  --hyprlerp          build the pinned hyprlerp fork into ~/.local/share/lerp/hyprlerp
  --stock             use system Hyprland 0.57+
  --packages <mode>   full | core | skip  (Arch only)
  --no-packages       same as --packages skip
  --no-services       skip systemd services and daemon cleanup
  --yes, -y           accept defaults without prompting
  --dry-run           print planned commands without changing anything
  -h, --help          show this help
EOF
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case $1 in
            --workspace) [ "$#" -ge 2 ] || die "--workspace needs a path"; WORKSPACE=$2; shift ;;
            --hyprlerp) COMPOSITOR=hyprlerp ;;
            --stock) COMPOSITOR=stock ;;
            --packages)
                [ "$#" -ge 2 ] || die "--packages needs full, core, or skip"
                case $2 in full | core | skip) PKG_MODE=$2 ;; *) die "bad --packages: $2" ;; esac
                shift
                ;;
            --no-packages) PKG_MODE=skip ;;
            --no-services) DO_SERVICES=no ;;
            --yes | -y) ASSUME_YES=1 ;;
            --dry-run) DRY_RUN=1 ;;
            -h | --help) usage; exit 0 ;;
            *) printf 'unknown option: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
        esac
        shift
    done
}

run() {
    if [ "$DRY_RUN" = 1 ]; then
        printf '  %s$%s' "$D" "$Z"
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

# Clean arrow-key selector (falls back cleanly when non-interactive or --yes).
# Usage: pick_one RESULT_VAR "Title" "val|label|hint" ...
pick_one() {
    local out_var=$1 title=$2
    shift 2
    local items=("$@") n=${#items[@]} cur=0 i val label hint

    if [ "$ASSUME_YES" = 1 ] || [ ! -t 1 ] || [ ! -r /dev/tty ]; then
        val=${items[0]%%|*}
        printf -v "$out_var" '%s' "$val"
        return 0
    fi

    printf '\n%s%s%s\n' "$B" "$title" "$Z" >/dev/tty
    tput civis >/dev/tty 2>/dev/null || true
    trap 'tput cnorm >/dev/tty 2>/dev/null || true' RETURN

    while true; do
        for ((i = 0; i < n; i++)); do
            IFS='|' read -r val label hint <<< "${items[$i]}"
            if [ "$i" -eq "$cur" ]; then
                printf '  %s❯%s %s%s%s  %s%s%s\033[K\n' "$A" "$Z" "$B" "$label" "$Z" "$D" "$hint" "$Z" >/dev/tty
            else
                printf '    %s  %s%s%s\033[K\n' "$label" "$D" "$hint" "$Z" >/dev/tty
            fi
        done

        local k="" k2=""
        IFS= read -rsn1 k </dev/tty || break
        if [ "$k" = $'\x1b' ]; then
            IFS= read -rsn2 -t 0.05 k2 </dev/tty || true
            case "$k2" in
                '[A') cur=$(( (cur - 1 + n) % n )) ;;
                '[B') cur=$(( (cur + 1) % n )) ;;
            esac
        elif [ "$k" = "k" ]; then
            cur=$(( (cur - 1 + n) % n ))
        elif [ "$k" = "j" ]; then
            cur=$(( (cur + 1) % n ))
        elif [ "$k" = "" ]; then
            break
        fi
        printf '\033[%dA' "$n" >/dev/tty
    done

    val=${items[$cur]%%|*}
    printf -v "$out_var" '%s' "$val"
}

ask_text() {
    local out_var=$1 prompt=$2 default=$3 ans=""
    if [ "$ASSUME_YES" = 1 ] || [ ! -t 1 ] || [ ! -r /dev/tty ]; then
        printf -v "$out_var" '%s' "$default"
        return 0
    fi
    printf '\n%s%s%s %s[%s]%s\n  %s❯%s ' "$B" "$prompt" "$Z" "$D" "$default" "$Z" "$A" "$Z" >/dev/tty
    IFS= read -r ans </dev/tty || ans=""
    printf -v "$out_var" '%s' "${ans:-$default}"
}

ask_yn() {
    local prompt=$1 default=$2 hint ans=""
    [ "$default" = yes ] && hint="Y/n" || hint="y/N"
    if [ "$ASSUME_YES" = 1 ] || [ ! -t 1 ] || [ ! -r /dev/tty ]; then
        [ "$default" = yes ]
        return
    fi
    printf '\n%s %s[%s]%s ' "$prompt" "$D" "$hint" "$Z" >/dev/tty
    IFS= read -r ans </dev/tty || ans=""
    case "${ans,,}" in
        "") [ "$default" = yes ]; return ;;
        y | yes) return 0 ;;
        *) return 1 ;;
    esac
}

CORE_PKGS=(
    base-devel cmake ninja git rsync pkgconf lua54
    pixman libdrm libinput systemd-libs wayland libxkbcommon
    qt6-base qt6-declarative qt6-wayland qt6-svg qt6-shadertools
    qt6-multimedia qt6-imageformats jq glib2 fontconfig xdg-user-dirs
    gtk4 adw-gtk-theme
)

HYPRLERP_BUILD_PKGS=(
    lua wayland-protocols aquamarine hyprlang hyprcursor hyprutils hyprgraphics
    hyprwayland-scanner hyprland-protocols glslang glaze re2 muparser lcms2
    libcanberra libei cairo pango libxcursor util-linux-libs libxcb
    xcb-util-errors xcb-util-wm xcb-util-renderutil xorg-xwayland
)

OPTIONAL_PKGS=(
    grim slurp wl-clipboard cliphist libnotify brightnessctl ddcutil
    networkmanager bluez bluez-utils pipewire wireplumber upower
    power-profiles-daemon inter-font ttf-jetbrains-mono-nerd inotify-tools
    hyprpicker hyprsunset hypridle xdg-desktop-portal-hyprland
    xdg-desktop-portal-gtk flatpak imagemagick openbsd-netcat wtype
    kitty nautilus gnome-keyring cups cups-pk-helper system-config-printer
    fcitx5 fcitx5-gtk fcitx5-qt fcitx5-configtool lm_sensors orca
)

detect_env() {
    HAS_PACMAN=0
    AUR=""
    if [ "${LERP_SETUP_FORCE_NON_ARCH:-0}" != 1 ] && command -v pacman >/dev/null 2>&1; then
        HAS_PACMAN=1
        if command -v paru >/dev/null 2>&1; then
            AUR=paru
        elif command -v yay >/dev/null 2>&1; then
            AUR=yay
        fi
    fi
}

gather_choices() {
    if [ -z "$WORKSPACE" ]; then
        local def_ws="$HOME_DIR/lerp"
        [ -n "$LOCAL_LERP" ] && def_ws=$(dirname -- "$LOCAL_LERP")
        ask_text WORKSPACE "Repo directory" "$def_ws"
    fi
    WORKSPACE=${WORKSPACE/#\~/$HOME_DIR}

    COMPOSITOR=${COMPOSITOR:-hyprlerp}

    if [ "$COMPOSITOR" = hyprlerp ] && [ -z "$INSTALL_SESSION" ]; then
        if ask_yn "Add \"Lerp\" to /usr/share/wayland-sessions (uses sudo)?" yes; then
            INSTALL_SESSION=yes
        else
            INSTALL_SESSION=no
        fi
    else
        INSTALL_SESSION=${INSTALL_SESSION:-no}
    fi

    if [ -z "$PKG_MODE" ]; then
        if [ "$HAS_PACMAN" = 1 ]; then
            pick_one PKG_MODE "Arch packages" \
                "full|full desktop|qt6, build deps, kitty, nautilus, adw-gtk-theme, portals, awww" \
                "core|core only|qt6, build deps, quickshell" \
                "skip|skip|already installed"
        else
            warn "no pacman found — skipping package install (see docs/install.md)"
            PKG_MODE=skip
        fi
    fi

    if [ -z "$DO_SERVICES" ]; then
        if ask_yn "Enable desktop services and disable dunst/mako/swaync?" yes; then
            DO_SERVICES=yes
        else
            DO_SERVICES=no
        fi
    fi
}

install_packages() {
    [ "$PKG_MODE" = skip ] && return 0
    [ "$HAS_PACMAN" = 1 ] || return 0

    printf '\n%s· packages%s\n' "$B" "$Z"
    local pkgs=("${CORE_PKGS[@]}") missing=() pkg
    if [ "$COMPOSITOR" = hyprlerp ]; then
        pkgs+=("${HYPRLERP_BUILD_PKGS[@]}")
    else
        pkgs+=(hyprland)
    fi
    [ "$PKG_MODE" = full ] && pkgs+=("${OPTIONAL_PKGS[@]}")

    for pkg in "${pkgs[@]}"; do
        pacman -Q "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        run sudo pacman -S --needed --noconfirm "${missing[@]}"
    else
        done_line "official packages already installed"
    fi

    local aur_missing=()
    command -v qs >/dev/null 2>&1 || aur_missing+=(quickshell-git)
    if [ "$PKG_MODE" = full ] && ! pacman -Q awww >/dev/null 2>&1; then
        aur_missing+=(awww)
    fi
    if [ "${#aur_missing[@]}" -gt 0 ]; then
        if [ -n "$AUR" ]; then
            run "$AUR" -S --needed --noconfirm "${aur_missing[@]}"
        else
            warn "install AUR packages manually: ${aur_missing[*]}"
        fi
    fi
}

clone_one() {
    local name=$1 dest="$WORKSPACE/$1"
    if [ -d "$dest/.git" ]; then
        done_line "$name"
        return 0
    fi
    run git clone "${ORG}/${name}.git" "$dest"
}

clone_repos() {
    printf '\n%s· repos%s\n' "$B" "$Z"
    command -v git >/dev/null 2>&1 || die "git is required"
    [ -d "$WORKSPACE" ] || run mkdir -p "$WORKSPACE"
    if [ -n "$LOCAL_LERP" ] && [ "$(dirname -- "$LOCAL_LERP")" = "$WORKSPACE" ]; then
        done_line "lerp"
    else
        clone_one lerp
    fi
    clone_one core
    clone_one mac
    clone_one hyprdecor
    if [ "$COMPOSITOR" = hyprlerp ]; then
        clone_one hyprlerp
    fi
}

build_compositor() {
    [ "$COMPOSITOR" = hyprlerp ] || return 0
    printf '\n%s· hyprlerp%s\n' "$B" "$Z"
    run env HYPRLERP_DIR="$WORKSPACE/hyprlerp" sh "$WORKSPACE/lerp/compositor/build.sh"
    if [ "$INSTALL_SESSION" = yes ]; then
        run sh "$WORKSPACE/lerp/compositor/install-session.sh"
    fi
}

apply_desktop() {
    printf '\n%s· install%s\n' "$B" "$Z"
    local pkg_path="${PKG_CONFIG_PATH:-}"
    if [ "$COMPOSITOR" = hyprlerp ]; then
        local pref="${HYPRLERP_PREFIX:-$DATA_ROOT/lerp/hyprlerp}"
        pkg_path="$pref/share/pkgconfig:$pref/lib/pkgconfig${pkg_path:+:$pkg_path}"
    fi
    local flags=(--no-start)
    [ "$DRY_RUN" = 1 ] && flags+=(--dry-run --skip-deps)

    run env \
        LERP_CORE_DIR="$WORKSPACE/core" \
        LERP_MAC_DIR="$WORKSPACE/mac" \
        HYPRDECOR_DIR="$WORKSPACE/hyprdecor" \
        HYPRLERP_DIR="$WORKSPACE/hyprlerp" \
        PKG_CONFIG_PATH="$pkg_path" \
        bash "$WORKSPACE/lerp/install.sh" "${flags[@]}"
}

setup_services() {
    [ "$DO_SERVICES" = yes ] || return 0
    printf '\n%s· services%s\n' "$B" "$Z"
    if command -v systemctl >/dev/null 2>&1; then
        for unit in dunst.service mako.service swaync.service; do
            if systemctl --user is-enabled "$unit" >/dev/null 2>&1 || systemctl --user is-active "$unit" >/dev/null 2>&1; then
                run systemctl --user disable --now "$unit" || true
            fi
        done
    fi
    local boot="$BIN_ROOT/lerp-bootstrap"
    [ -x "$boot" ] || boot="$WORKSPACE/lerp/bin/lerp-bootstrap"
    if [ -x "$boot" ]; then
        local bflags=(--system --yes)
        [ "$DRY_RUN" = 1 ] && bflags=(--dry-run)
        run "$boot" "${bflags[@]}" || warn "lerp-bootstrap reported warnings"
    fi
}

main() {
    parse_args "$@"
    if [ "$(id -u)" -eq 0 ] && [ "${LERP_SETUP_ALLOW_ROOT:-0}" != 1 ]; then
        die "run as your normal user, not root"
    fi

    detect_env

    printf '\n%s%slerp%s  %swayland desktop for hyprland + quickshell%s\n' "$B" "$A" "$Z" "$D" "$Z"
    [ "$DRY_RUN" = 1 ] && note "dry-run — nothing will be modified"

    gather_choices

    local repos="lerp, core, mac, hyprdecor"
    [ "$COMPOSITOR" = hyprlerp ] && repos="$repos, hyprlerp"
    printf '\n%splan%s\n' "$B" "$Z"
    printf '  %-12s %s\n' "workspace" "$WORKSPACE"
    printf '  %-12s %s\n' "repos" "$repos"
    printf '  %-12s %s%s\n' "compositor" "$COMPOSITOR" "$([ "$INSTALL_SESSION" = yes ] && printf ' (+ login session)')"
    printf '  %-12s %s%s\n' "packages" "$PKG_MODE" "$([ "$PKG_MODE" != skip ] && [ -n "$AUR" ] && printf ' (%s)' "$AUR")"
    printf '  %-12s %s\n' "services" "$DO_SERVICES"

    if [ "$DRY_RUN" = 0 ]; then
        ask_yn "Continue?" yes || { note "cancelled"; exit 0; }
    fi

    install_packages
    clone_repos
    build_compositor
    apply_desktop
    setup_services

    printf '\n%sdone.%s ' "$G$B" "$Z"
    if [ "$COMPOSITOR" = hyprlerp ]; then
        printf 'log out and pick "Lerp" at your login screen.\n'
    else
        printf 'log out and start Hyprland (or run lerp-reload).\n'
    fi
    note "local overrides: ~/.config/hypr/conf.d/99-local.lua  ·  rollback: lerp-restore --latest"
    printf '\n'
}

main "$@"
