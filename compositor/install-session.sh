#!/bin/sh
# Install the "Lerp" login session.
#
#   compositor/install-session.sh
#
# 1. Copies hyprlerp-session to $XDG_BIN_HOME (default ~/.local/bin).
# 2. Writes /usr/share/wayland-sessions/hyprlerp.desktop, pointing at it.
#    That directory is root-owned, so this step runs `sudo install` and asks for
#    your password. Nothing else needs root.
#
# Remove it again with:
#   sudo rm /usr/share/wayland-sessions/hyprlerp.desktop
set -eu

here=$(cd "$(dirname "$0")" && pwd)
bindir=${XDG_BIN_HOME:-$HOME/.local/bin}

install -Dm755 "$here/hyprlerp-session" "$bindir/hyprlerp-session"
echo "installed $bindir/hyprlerp-session"

entry=$(mktemp)
trap 'rm -f "$entry"' EXIT
cat > "$entry" <<EOF
[Desktop Entry]
Name=Lerp
Comment=Lerp desktop session (hyprlerp)
Exec=$bindir/hyprlerp-session
Type=Application
DesktopNames=Hyprland
EOF

echo "writing /usr/share/wayland-sessions/hyprlerp.desktop (needs sudo):"
sed 's/^/    /' "$entry"
sudo install -Dm644 "$entry" /usr/share/wayland-sessions/hyprlerp.desktop
echo "done: pick \"Lerp\" from the gear menu on the login screen"
