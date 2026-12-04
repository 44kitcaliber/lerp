#!/bin/sh
# End-to-end headless verification script executed inside each target distro container.
# Expects staged release files in /dist (or $1):
#   install.sh, lerp-up-x86_64-linux-musl[.sha256],
#   lerp-runtime-x86_64.tar.zst[.sha256],
#   lerp-desktop-*.tar.zst[.sha256],
#   lerp-assets-*.tar.zst[.sha256],
#   and optionally release-manifest.json (with local filenames).
set -eu

DIST_DIR="${1:-/dist}"
LERP_UP="$DIST_DIR/lerp-up-x86_64-linux-musl"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"

echo "=== [verify-distro] Host OS ==="
if [ -r /etc/os-release ]; then
    grep -E '^(PRETTY_NAME|ID|VERSION_ID)=' /etc/os-release || true
fi

echo "=== [verify-distro] 1. Bootstrap install via install.sh ==="
if [ -f "$DIST_DIR/release-manifest.json" ]; then
    sh "$DIST_DIR/install.sh" --local-dir "$DIST_DIR" -- \
        --profile core --config-mode isolated --yes
else
    desktop=$(ls "$DIST_DIR"/lerp-desktop-*.tar.zst | head -n 1)
    assets=$(ls "$DIST_DIR"/lerp-assets-*.tar.zst | head -n 1)
    sh "$DIST_DIR/install.sh" --local-dir "$DIST_DIR" -- \
        --local-runtime "$DIST_DIR/lerp-runtime-x86_64.tar.zst" \
        --local-desktop "$desktop" \
        --local-assets "$assets" \
        --profile core --config-mode isolated --yes
fi

echo "=== [verify-distro] 2. Run lerp-up doctor ==="
"$LERP_UP" doctor

echo "=== [verify-distro] 3. Verify bundled binaries (LD_LIBRARY_PATH unset) ==="
unset LD_LIBRARY_PATH || true
RT="/opt/lerp/current"
[ -d "$RT/bin" ] || RT="/opt/lerp/current/runtime"

"$RT/bin/Hyprland" --version
"$RT/bin/qs" --version
"$RT/bin/lerp-dev" sounds --help >/dev/null
"$RT/qml/LerpFiles/lerp-icon-cache" --help >/dev/null

echo "=== [verify-distro] 4. Verify deployed desktop & icon assets ==="
for req in \
    "$RT/qml/LerpFiles/qt.conf" \
    "$RT/plugins/platforms/libqoffscreen.so" \
    "$RT/plugins/imageformats/libqsvg.so" \
    "$CONFIG_HOME/quickshell/Lerp/icontint.frag.qsb" \
    "$CONFIG_HOME/quickshell/Lerp/components/DockGlassWindow.qml" \
    "$DATA_HOME/lerp/qml/LerpCore/AppearanceService.qml" \
    "$DATA_HOME/icons/MacOS-Like-Light/index.theme" \
    "$DATA_HOME/icons/MacOS-Like-Dark/index.theme"; do
    if [ ! -e "$req" ]; then
        echo "ERROR: missing expected deployed file: $req" >&2
        exit 1
    fi
done

echo "=== [verify-distro] 5. Verify native Qt6/QtSvg Clear icon generation ==="
"$RT/qml/LerpFiles/lerp-icon-cache" --ensure-clear
for variant in Light Dark; do
    out_dir="$DATA_HOME/icons/MacOS-Like-Clear-$variant"
    [ -f "$out_dir/index.theme" ] || { echo "ERROR: missing $out_dir/index.theme" >&2; exit 1; }
    png_count=$(find "$out_dir/apps/192" -type f -name '*.png' 2>/dev/null | wc -l)
    echo "  MacOS-Like-Clear-$variant: $png_count app PNGs"
    [ "$png_count" -ge 100 ] || { echo "ERROR: too few generated PNGs in $out_dir ($png_count)" >&2; exit 1; }
    if [ -e "$out_dir/places" ]; then
        echo "ERROR: Clear theme unexpectedly generated places/ in $out_dir" >&2
        exit 1
    fi
done
# Second run exercises the fast fingerprint noop path.
"$RT/qml/LerpFiles/lerp-icon-cache" --ensure-clear

echo "=== [verify-distro] 6. Verify clean uninstall ==="
"$LERP_UP" uninstall --yes
if [ -e /opt/lerp/current ]; then
    echo "ERROR: /opt/lerp/current still exists after uninstall" >&2
    exit 1
fi
if [ -L "$CONFIG_HOME/quickshell/Lerp" ]; then
    echo "ERROR: $CONFIG_HOME/quickshell/Lerp still exists after uninstall" >&2
    exit 1
fi

echo "=== [verify-distro] ALL CHECKS PASSED ==="
