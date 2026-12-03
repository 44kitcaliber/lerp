#!/usr/bin/env bash
# Packages Lerp's open-licensed visual assets into lerp-assets-<ver>.tar.zst:
# - Inter (OFL-1.1), JetBrainsMono Nerd Font (OFL-1.1)
# - MacOS-Like-Dark & MacOS-Like-Light icons + macOS cursors (GPL-3.0)
# - Adwaita & hicolor fallback icons/cursors
# AppleColorEmoji.ttf is intentionally excluded (proprietary; fetched separately by installer).
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

VERSION="${1:-dev}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
INTER_DIR="${INTER_FONT_DIR:-/usr/share/fonts/inter}"
MONO_DIR="${JETBRAINS_FONT_DIR:-/usr/share/fonts/TTF}"
ICONS_USER_DIR="${ICONS_USER_DIR:-$DATA_HOME/icons}"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/share/fonts/inter" "$STAGE/share/fonts/jetbrains-mono" "$STAGE/share/icons"

# Inter.ttc registers the exact "Inter" family name required by Lerp QML & fontconfig.
[ -f "$INTER_DIR/Inter.ttc" ] || die "Inter.ttc not found in $INTER_DIR (override with INTER_FONT_DIR)"
cp -a "$INTER_DIR/Inter.ttc" "$STAGE/share/fonts/inter/"
for f in "$INTER_DIR"/InterVariable*.ttf; do
    [ -f "$f" ] && cp -a "$f" "$STAGE/share/fonts/inter/"
done

mono_copied=0
for weight in Regular Medium SemiBold Bold Italic BoldItalic; do
    for prefix in JetBrainsMonoNLNerdFont JetBrainsMonoNLNerdFontMono; do
        f="$MONO_DIR/${prefix}-${weight}.ttf"
        if [ -f "$f" ]; then
            cp -a "$f" "$STAGE/share/fonts/jetbrains-mono/"
            mono_copied=$((mono_copied + 1))
        fi
    done
done
[ "$mono_copied" -gt 0 ] || die "JetBrainsMono Nerd Font TTFs not found in $MONO_DIR (override with JETBRAINS_FONT_DIR)"

for theme in MacOS-Like-Dark MacOS-Like-Light; do
    [ -d "$ICONS_USER_DIR/$theme" ] || die "$theme not found in $ICONS_USER_DIR (override with ICONS_USER_DIR)"
    cp -a "$ICONS_USER_DIR/$theme" "$STAGE/share/icons/"
done

for fallback in Adwaita hicolor; do
    [ -d "/usr/share/icons/$fallback" ] && cp -a "/usr/share/icons/$fallback" "$STAGE/share/icons/"
done

pack_tar_zst "$STAGE" "$OUT_DIR/lerp-assets-${VERSION}.tar.zst"
