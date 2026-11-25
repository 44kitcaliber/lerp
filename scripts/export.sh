#!/usr/bin/env bash
# Export the live machine state into this repository.
#
# Live trees are copied with rsync using an exclude list for VCS internals,
# caches, logs, build output and private material. Settings and env files are
# sanitized before being written.
#
# This script never writes to ~/.config or ~/.local; it only reads the live
# machine and writes inside this checkout.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=../lib/lerp-common.sh
. "$ROOT/lib/lerp-common.sh"

HOME_DIR="${HOME:?HOME is not set}"
LIVE_CONFIG="${LERP_LIVE_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME_DIR/.config}}"
LIVE_BIN="${LERP_LIVE_BIN:-${XDG_BIN_HOME:-$HOME_DIR/.local/bin}}"
LIVE_PLUGIN="${LERP_LIVE_PLUGIN_DIR:-${XDG_DATA_HOME:-$HOME_DIR/.local/share}/lerp/hyprdecor}"
if [ ! -d "$LIVE_PLUGIN" ] && [ -d "$HOME_DIR/hyprdecor" ]; then
    LIVE_PLUGIN="$HOME_DIR/hyprdecor"
fi
LIVE_SHELL="$LIVE_CONFIG/quickshell/Lerp"
LIVE_LOCK="$LIVE_CONFIG/quickshell/LerpLock"
LIVE_HYPR="$LIVE_CONFIG/hypr"
LIVE_HYPR_LERP="$LIVE_CONFIG/hypr-lerp"
LIVE_SETTINGS="$LIVE_CONFIG/lerp/config.json"
LIVE_ENV="$LIVE_CONFIG/lerp/env"
LIVE_APPS="${LERP_LIVE_APPS:-${XDG_DATA_HOME:-$HOME_DIR/.local/share}/applications}"
LIVE_WAYLAND="${LERP_LIVE_WAYLAND:-${XDG_DATA_HOME:-$HOME_DIR/.local/share}/wayland-sessions}"

DRY_RUN=0
CHECK=0

usage() {
    cat <<'EOF'
Usage: scripts/export.sh [options]

Sync the live machine into this checkout. The checkout is the only thing
written; live configs are read-only.

Options:
  --dry-run       Show what would be copied.
  --check         Only scan the checkout for secrets and absolute home paths.
  -h, --help      This help.

Environment:
  LERP_LIVE_CONFIG_HOME   default $XDG_CONFIG_HOME
  LERP_LIVE_BIN           default ~/.local/bin
  LERP_LIVE_PLUGIN_DIR    default $XDG_DATA_HOME/lerp/hyprdecor
  LERP_LIVE_APPS          default $XDG_DATA_HOME/applications
EOF
}

say() { printf '%s\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

while (($#)); do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --check) CHECK=1 ;;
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

[ -f "$ROOT/manifest.toml" ] || die "manifest.toml missing from $ROOT"

CORE_REPO="${LERP_CORE_DIR:-$ROOT/../core}"
SHELL_REPO="${LERP_MAC_DIR:-$ROOT/../mac}"
PLUGIN_REPO="${HYPRDECOR_DIR:-$ROOT/../hyprdecor}"

DEV=$(lerp_find_dev "$ROOT" 1 1) ||
    die "could not locate or build tools/lerp-dev (needs cmake, ninja and Qt 6 Core)"

# repository scan
# This is a gate, not a warning. It covers every shipped text root across lerp
# and any present sibling repos (core, mac, hyprdecor).
scan_repo() {
    local failed=0
    local label repo
    for pair in \
        "lerp:$ROOT" \
        "core:$CORE_REPO" \
        "mac:$SHELL_REPO" \
        "hyprdecor:$PLUGIN_REPO"; do
        label=${pair%%:*}
        repo=${pair#*:}
        if [ "$label" != "lerp" ] && [ ! -d "$repo" ]; then
            info "scan ($label): sibling not present at $repo (skipped)"
            continue
        fi
        if "$DEV" export-scan --root "$repo"; then
            info "scan ($label): no secret material or absolute home paths"
        else
            warn "repository scan failed for $label ($repo)"
            failed=1
        fi
    done
    if [ "$failed" -ne 0 ]; then
        warn "repository scan failed (fix the paths/secrets above; this blocks the export)"
        return 1
    fi
    return 0
}

if ((CHECK)); then
    say "Lerp repository check"
    say "  repo: $ROOT"
    say ""
    scan_repo
    exit $?
fi

[ -d "$ROOT/.git" ] || die "not a git checkout: $ROOT"

[ -d "$LIVE_CONFIG" ] || die "live config home not found: $LIVE_CONFIG"
if (( ! DRY_RUN )); then
    command -v rsync >/dev/null 2>&1 || die "rsync is required to export trees"
fi

say "Lerp export"
say "  live config: $LIVE_CONFIG"
say "  live bin:    $LIVE_BIN"
say "  repo:        $ROOT"
if ((DRY_RUN)); then
    say "  mode:        dry run"
fi
say ""

sync_tree() {
    local label="$1" src="$2" dst="$3"
    shift 3
    local -a excludes=("$@")
    if [ ! -d "$src" ]; then
        warn "$label: source missing: $src"
        return 0
    fi
    if ((DRY_RUN)); then
        say "would rsync $label: $src -> $dst"
        return 0
    fi
    mkdir -p "$dst"
    rsync -a --delete "${excludes[@]}" "$src/" "$dst/"
    info "synced $label"
}

if [ -d "$SHELL_REPO" ]; then
    if [ -d "$LIVE_SHELL" ]; then
        sync_tree "shell" "$LIVE_SHELL" "$SHELL_REPO/config/quickshell/Mac" \
            --exclude=.git --exclude='*.qsb' --exclude=__pycache__ \
            --exclude='*.pyc' --exclude='*.log' --exclude='*.bak'
    else
        warn "shell: live tree missing: $LIVE_SHELL"
    fi

    if [ -d "$LIVE_LOCK" ]; then
        sync_tree "LerpLock" "$LIVE_LOCK" "$SHELL_REPO/config/quickshell/LerpLock" \
            --exclude=.git --exclude=__pycache__ --exclude='*.pyc' \
            --exclude='*.log' --exclude='*.bak' --exclude='*.tmp'
    else
        warn "LerpLock: live tree missing: $LIVE_LOCK"
    fi
else
    warn "shell/lock: mac checkout not found at $SHELL_REPO (set LERP_MAC_DIR); skipping"
fi

# Hyprland

if [ -d "$LIVE_HYPR" ]; then
    if [ -f "$LIVE_HYPR/hyprland.lua" ]; then
        if ((DRY_RUN)); then
            say "would copy hyprland.lua (user block stripped)"
        else
            "$DEV" strip-user-block \
                "$LIVE_HYPR/hyprland.lua" "$ROOT/config/hypr/hyprland.lua"
            info "copied hyprland.lua (user block stripped)"
        fi
    fi
    if [ -f "$LIVE_HYPR/lerp.lua" ]; then
        if ((DRY_RUN)); then
            say "would copy lerp.lua"
        else
            cp -f "$LIVE_HYPR/lerp.lua" "$ROOT/config/hypr/lerp.lua"
            info "copied lerp.lua"
        fi
    fi
    if [ -f "$LIVE_HYPR/lerp-paths.lua" ]; then
        if ((DRY_RUN)); then
            say "would copy lerp-paths.lua"
        else
            cp -f "$LIVE_HYPR/lerp-paths.lua" "$ROOT/config/hypr/lerp-paths.lua"
            info "copied lerp-paths.lua"
        fi
    fi
    sync_tree "Hyprland conf.d" "$LIVE_HYPR/conf.d" "$ROOT/config/hypr/conf.d" \
        --exclude='*.bak' --exclude='*.log' --exclude='*.tmp' \
        --exclude='99-local.lua'
    # hypridle.conf is generated by LerpLock's enable-sleep-lock.sh and contains
    # an absolute path; the repo keeps a sanitized example instead.
    info "skipped hypridle.conf (generated; repo keeps a sanitized example)"
else
    warn "Hyprland: live config missing: $LIVE_HYPR"
fi

if [ -d "$LIVE_HYPR_LERP" ]; then
    sync_tree "hypr-lerp" "$LIVE_HYPR_LERP" "$ROOT/config/hypr-lerp" \
        --exclude='*.zip' --exclude='*.bak' --exclude='*.log' \
        --exclude=__pycache__ --exclude='*.pyc'
    if [ -f "$LIVE_HYPR_LERP/75-apple-emoji.conf" ] && ! ((DRY_RUN)); then
        cp -f "$LIVE_HYPR_LERP/75-apple-emoji.conf" \
            "$ROOT/config/fontconfig/conf.d/75-apple-emoji.conf"
        info "copied fontconfig rule"
    fi
else
    warn "hypr-lerp: live tree missing: $LIVE_HYPR_LERP"
fi

# window plugin source

if [ -d "$PLUGIN_REPO" ]; then
    if [ -d "$LIVE_PLUGIN" ]; then
        sync_tree "window plugin" "$LIVE_PLUGIN" "$PLUGIN_REPO" \
            --exclude=.git --exclude='*.so' --exclude='*.o' --exclude=build \
            --exclude=dist --exclude='*.log' --exclude='*.tmp'
    else
        warn "window plugin: live source missing: $LIVE_PLUGIN"
    fi
else
    warn "window plugin: hyprdecor checkout not found at $PLUGIN_REPO (set HYPRDECOR_DIR); skipping"
fi

# helpers

# Intentionally not copied: build-hyprdecor and lerp-profile carry
# machine-specific paths in the live tree; the repo versions are sanitized.
HELPERS=(
    lerp-start
    lerp-scale-fix
    lerp-window-doctor
    dock-app-click
    hypr-titlebars
    lerp-reload
    hyprdecor-apply
    nvim-help
    lerp-setup
    lerp-bootstrap
    lerp-update
    lerp-session
    lerp-theme
    lerp-ime
    lerp-a11y
    lerp-brightness-keyboard
    lerp-sensors
    lerp-battery
    lerp-portal-globalshortcuts
    lerp-portal-setup
    lerp-shell-select
)
for helper in "${HELPERS[@]}"; do
    if [ -f "$LIVE_BIN/$helper" ]; then
        if ((DRY_RUN)); then
            say "would copy helper: $helper"
        else
            cp -f "$LIVE_BIN/$helper" "$ROOT/bin/$helper"
            chmod 755 "$ROOT/bin/$helper"
            info "copied helper: $helper"
        fi
    fi
done

# settings and environment

if [ -f "$LIVE_SETTINGS" ]; then
    if ((DRY_RUN)); then
        say "would sanitize $LIVE_SETTINGS -> config/lerp/config.example.json"
    else
        "$DEV" sanitize-config \
            "$LIVE_SETTINGS" "$ROOT/config/lerp/config.example.json"
        info "sanitized settings"
    fi
else
    warn "settings: missing $LIVE_SETTINGS"
fi

if [ -f "$LIVE_ENV" ]; then
    if ((DRY_RUN)); then
        say "would sanitize env -> config/lerp/env.example"
    else
        "$DEV" sanitize-env \
            "$LIVE_ENV" "$ROOT/config/lerp/env.example"
        info "sanitized environment example"
    fi
fi

# app launchers

if [ -d "$LIVE_APPS" ]; then
    if ((DRY_RUN)); then
        say "would sync Lerp app launchers: $LIVE_APPS -> $ROOT/applications"
    else
        mkdir -p "$ROOT/applications"
        # lerp-session.desktop lives in wayland-sessions, not applications;
        # exclude it from --delete so an export cannot remove the repo copy.
        rsync -a --delete --exclude='lerp-session.desktop' \
            --include='lerp-*.desktop' \
            --include='org.lerp.Settings.desktop' --exclude='*' \
            "$LIVE_APPS/" "$ROOT/applications/"
        if [ -f "$LIVE_WAYLAND/lerp-session.desktop" ]; then
            cp -f "$LIVE_WAYLAND/lerp-session.desktop" \
                "$ROOT/applications/lerp-session.desktop"
            info "synced session entry"
        fi
        info "synced app launchers"
    fi
else
    warn "launchers: live applications dir missing: $LIVE_APPS"
fi

# private-material scan

if ! ((DRY_RUN)); then
    say ""
    scan_repo || die "repository scan found material that must not be committed"
fi

say ""
if ((DRY_RUN)); then
    say "dry run complete; nothing was written"
    exit 0
fi

say "export complete. Review with:"
say "  git -C $ROOT status --short"
say "  git -C $ROOT diff --stat"
say "Then commit. Apply to the machine with: $ROOT/install.sh"
