#!/bin/sh
# Verify conf.d lexical load ordering, removal of dead options, and alignment
# of Hyprland/keybind docs with the code.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-hypr-conf-order.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

fail() {
    printf 'hypr-conf-order: %s\n' "$1" >&2
    exit 1
}

confd="$root/config/hypr/conf.d"
[ ! -e "$confd/nvim-help.lua" ] || fail "unprefixed conf.d/nvim-help.lua still exists"
[ -f "$confd/85-nvim-help.lua" ] || fail "conf.d/85-nvim-help.lua is missing"

mkdir -p "$tmp/conf.d"
cp "$confd"/*.lua "$tmp/conf.d/"
cp "$root/config/hypr/user/99-local.lua" "$tmp/conf.d/99-local.lua"

last=$(for f in "$tmp/conf.d"/*.lua; do basename "$f"; done | LC_ALL=C sort | tail -n 1)
[ "$last" = "99-local.lua" ] || fail "expected 99-local.lua last in lexical order, got $last"

# Dropped dead/redundant options must stay absent.
look="$confd/50-look-and-feel.lua"
mon="$confd/00-monitors.lua"
for opt in easeInOutCubic allow_tearing active_opacity inactive_opacity force_default_wallpaper disable_hyprland_logo; do
    if grep -Fq "$opt" "$look"; then
        fail "50-look-and-feel.lua still contains dropped option: $opt"
    fi
done
if grep -Fq 'cm = "srgb"' "$mon"; then
    fail '00-monitors.lua still contains meaningless cm = "srgb"'
fi

# Doc drift guards.
hypr_readme="$root/config/hypr/README.md"
keybinds_doc="$root/docs/keybinds.md"

if grep -Fqi 'maximize suppression' "$hypr_readme"; then
    fail "config/hypr/README.md still claims maximize suppression"
fi
if grep -Fq 'conf.d/nvim-help.lua' "$hypr_readme"; then
    fail "config/hypr/README.md still references conf.d/nvim-help.lua"
fi
grep -Fq 'conf.d/85-nvim-help.lua' "$hypr_readme" || fail "config/hypr/README.md missing conf.d/85-nvim-help.lua"
grep -Fq 'Lerp user block' "$hypr_readme" || fail "config/hypr/README.md missing Lerp user block"

[ -f "$keybinds_doc" ] || fail "docs/keybinds.md is missing"
for bad_phrase in 'App-requested (Hex)' 'Alt + Space' 'Ctrl + Alt + V' '`F9`' 'mute does not'; do
    if grep -Fqi "$bad_phrase" "$keybinds_doc"; then
        fail "docs/keybinds.md still contains false claim: $bad_phrase"
    fi
done
grep -Fq 'locked = true' "$keybinds_doc" || fail "docs/keybinds.md missing locked = true note"
grep -Fq 'Lerp user block' "$keybinds_doc" || fail "docs/keybinds.md missing Lerp user block note"

echo "hypr-conf-order: ok"
