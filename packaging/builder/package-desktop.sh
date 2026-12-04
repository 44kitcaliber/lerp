#!/usr/bin/env bash
# Packages Lerp's desktop layer (QML, Lua configs, helpers, themes, fontconfig/GTK/cursor defaults)
# into lerp-desktop-<ver>.tar.zst.
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

VERSION="${1:-dev}"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE"/{config/quickshell,config/fontconfig/conf.d,config/hypr/conf.d,share/lerp/qml,share/lerp/themes,share/lerp/lib,share/applications,share/icons/default,bin}

# Core QML + helpers
cp -a "$ROOT/core/qml/LerpCore" "$STAGE/share/lerp/qml/"
cp -a "$ROOT/core/bin/." "$STAGE/bin/"

# Opt-in greetd greeter backend + installer
if [ -d "$ROOT/greeter/qml/LerpGreeterBackend" ]; then
    mkdir -p "$STAGE/share/lerp/greeter"
    for sub in qml config bin scripts; do
        [ -d "$ROOT/greeter/$sub" ] && cp -a "$ROOT/greeter/$sub" "$STAGE/share/lerp/greeter/"
    done
fi

# Mac shell (Mac, LerpSettings, LerpLock, LerpGreeter)
for shell in Mac LerpSettings LerpLock LerpGreeter; do
    [ -d "$ROOT/mac/config/quickshell/$shell" ] && cp -a "$ROOT/mac/config/quickshell/$shell" "$STAGE/config/quickshell/"
done

# Hyprland Lua configs + helpers
cp -a "$LERP_REPO/config/hypr/." "$STAGE/config/hypr/"
[ -d "$LERP_REPO/config/hypr-lerp" ] && cp -a "$LERP_REPO/config/hypr-lerp" "$STAGE/config/hypr-lerp"
[ -d "$LERP_REPO/config/themes" ] && cp -a "$LERP_REPO/config/themes/." "$STAGE/share/lerp/themes/"
cp -a "$LERP_REPO/bin/." "$STAGE/bin/"
cp -a "$LERP_REPO/lib/lerp-common.sh" "$STAGE/share/lerp/lib/"
cp -a "$LERP_REPO/applications/org.lerp.Settings.desktop" "$STAGE/share/applications/"

# Fontconfig: Inter (sans) + JetBrainsMono Nerd Font (mono) + Apple Color Emoji (emoji fallback)
cat > "$STAGE/config/fontconfig/conf.d/55-lerp-fonts.conf" <<'EOF'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <match target="pattern">
    <test name="family" compare="eq"><string>sans-serif</string></test>
    <edit name="family" mode="prepend" binding="strong"><string>Inter</string></edit>
  </match>
  <match target="pattern">
    <test name="family" compare="eq"><string>system-ui</string></test>
    <edit name="family" mode="prepend" binding="strong"><string>Inter</string></edit>
  </match>
  <match target="pattern">
    <test name="family" compare="eq"><string>ui-sans-serif</string></test>
    <edit name="family" mode="prepend" binding="strong"><string>Inter</string></edit>
  </match>
  <match target="pattern">
    <test name="family" compare="eq"><string>ui-rounded</string></test>
    <edit name="family" mode="prepend" binding="strong"><string>Inter</string></edit>
  </match>
  <match target="pattern">
    <test name="family" compare="eq"><string>monospace</string></test>
    <edit name="family" mode="prepend" binding="strong"><string>JetBrainsMonoNL Nerd Font</string></edit>
  </match>
  <match target="pattern">
    <test name="family" compare="eq"><string>ui-monospace</string></test>
    <edit name="family" mode="prepend" binding="strong"><string>JetBrainsMonoNL Nerd Font</string></edit>
  </match>
</fontconfig>
EOF

cat > "$STAGE/config/fontconfig/conf.d/75-apple-emoji.conf" <<'EOF'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <alias binding="strong"><family>emoji</family><prefer><family>Apple Color Emoji</family></prefer></alias>
  <alias><family>sans-serif</family><prefer><family>Inter</family><family>Apple Color Emoji</family></prefer></alias>
  <alias><family>serif</family><prefer><family>Apple Color Emoji</family></prefer></alias>
  <alias><family>monospace</family><prefer><family>JetBrainsMonoNL Nerd Font</family><family>Apple Color Emoji</family></prefer></alias>
  <match target="pattern">
    <test name="family"><string>Noto Color Emoji</string></test>
    <edit name="family" mode="prepend" binding="strong"><string>Apple Color Emoji</string></edit>
  </match>
</fontconfig>
EOF

# GTK 3 & GTK 4 defaults
for gtkdir in gtk-3.0 gtk-4.0; do
    mkdir -p "$STAGE/config/$gtkdir"
    cat > "$STAGE/config/$gtkdir/settings.ini" <<'EOF'
[Settings]
gtk-font-name=Inter 10
gtk-icon-theme-name=MacOS-Like-Dark
gtk-cursor-theme-name=MacOS-Like-Dark
gtk-cursor-theme-size=24
gtk-decoration-layout=:minimize,maximize,close
gtk-application-prefer-dark-theme=1
EOF
done

# Default XCursor fallback
cat > "$STAGE/share/icons/default/index.theme" <<'EOF'
[Icon Theme]
Name=Default
Comment=Lerp Default Cursor Theme
Inherits=MacOS-Like-Dark,Adwaita
EOF

# Hyprland cursor, icon theme, and default terminal env
cat > "$STAGE/config/hypr/conf.d/31-lerp-appearance.lua" <<'EOF'
hl.env("XCURSOR_THEME", "MacOS-Like-Dark")
hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_THEME", "MacOS-Like-Dark")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("QS_ICON_THEME", "MacOS-Like-Dark")
hl.env("LERP_TERMINAL", "ghostty")
EOF

find "$STAGE" \( -name '.git' -o -name '__pycache__' \) -prune -exec rm -rf {} + 2>/dev/null || true
find "$STAGE" -name '*.pyc' -delete 2>/dev/null || true

pack_tar_zst "$STAGE" "$OUT_DIR/lerp-desktop-${VERSION}.tar.zst"
