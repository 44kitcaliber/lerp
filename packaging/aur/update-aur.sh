#!/usr/bin/env bash
# Update packaging/aur/lerp-bin/{PKGBUILD,.SRCINFO} from a tagged GitHub Release.
#
# Usage:
#   ./update-aur.sh v0.1.0             # updates PKGBUILD + .SRCINFO locally
#   ./update-aur.sh v0.1.0 --push      # also commits and pushes to aur.archlinux.org/lerp-bin.git
set -euo pipefail

TAG="${1:-}"
[ -n "$TAG" ] || { printf 'Usage: %s <vX.Y.Z> [--push]\n' "$0" >&2; exit 2; }
PUSH=0
[ "${2:-}" = "--push" ] && PUSH=1

VER="${TAG#v}"
case "$VER" in
    *[!0-9.]*|""|*..*|.*|*.)
        printf 'error: AUR lerp-bin requires a versioned release tag like v0.1.0 (got: %s)\n' "$TAG" >&2
        exit 1
        ;;
esac

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
PKG_DIR="$SCRIPT_DIR/lerp-bin"
REPO="${LERP_REPO:-thelerp/lerp}"
BASE_URL="https://github.com/${REPO}/releases/download/${TAG}"

command -v makepkg >/dev/null 2>&1 || { printf 'error: makepkg is required\n' >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { printf 'error: curl is required\n' >&2; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-aur.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

echo "==> Fetching SHA256SUMS from ${BASE_URL}/SHA256SUMS..."
curl -fsSL "${BASE_URL}/SHA256SUMS" -o "$tmp/SHA256SUMS"

sha_for() {
    local name="$1" h
    h=$(awk -v f="$name" '$2 == f {print $1; exit}' "$tmp/SHA256SUMS")
    [ -n "$h" ] || { printf 'error: %s not found in SHA256SUMS\n' "$name" >&2; exit 1; }
    printf '%s' "$h"
}

local_sha() {
    sha256sum "$PKG_DIR/$1" | awk '{print $1}'
}

RT_SHA=$(sha_for "lerp-runtime-x86_64.tar.zst")
DT_SHA=$(sha_for "lerp-desktop-${VER}.tar.zst")
AS_SHA=$(sha_for "lerp-assets-${VER}.tar.zst")
UP_SHA=$(sha_for "lerp-up-x86_64-linux-musl")
S1_SHA=$(local_sha "lerp-user-setup")
S2_SHA=$(local_sha "hyprlerp-session")
S3_SHA=$(local_sha "lerp.desktop")
S4_SHA=$(local_sha "lerp-lock.pam")
S5_SHA=$(local_sha "THIRD_PARTY_NOTICES.md")

python3 - "$PKG_DIR/PKGBUILD" "$VER" \
    "$RT_SHA" "$DT_SHA" "$AS_SHA" "$UP_SHA" \
    "$S1_SHA" "$S2_SHA" "$S3_SHA" "$S4_SHA" "$S5_SHA" <<'PY'
import re, sys
path, ver, *sums = sys.argv[1:]
text = open(path).read()
text = re.sub(r'^pkgver=.*$', f'pkgver={ver}', text, flags=re.M)
text = re.sub(r'^pkgrel=.*$', 'pkgrel=1', text, flags=re.M)
block = "sha256sums=(\n" + "\n".join(f"    '{s}'" for s in sums) + "\n)"
text = re.sub(r'sha256sums=\([^)]*\)', block, text, count=1, flags=re.S)
open(path, "w").write(text)
PY

bash -n "$PKG_DIR/PKGBUILD"
(cd "$PKG_DIR" && makepkg --printsrcinfo > .SRCINFO)
echo "==> Updated $PKG_DIR/PKGBUILD and .SRCINFO for v${VER}"

if [ "$PUSH" = "1" ]; then
    AUR_CLONE="$tmp/aur-repo"
    git clone "ssh://aur@aur.archlinux.org/lerp-bin.git" "$AUR_CLONE"
    cp "$PKG_DIR/PKGBUILD" "$PKG_DIR/.SRCINFO" "$PKG_DIR/lerp-bin.install" \
       "$PKG_DIR/lerp-user-setup" "$PKG_DIR/hyprlerp-session" \
       "$PKG_DIR/lerp.desktop" "$PKG_DIR/lerp-lock.pam" \
       "$PKG_DIR/THIRD_PARTY_NOTICES.md" "$AUR_CLONE/"
    cd "$AUR_CLONE"
    git add PKGBUILD .SRCINFO lerp-bin.install lerp-user-setup hyprlerp-session lerp.desktop lerp-lock.pam THIRD_PARTY_NOTICES.md
    if git diff --cached --quiet; then
        echo "==> AUR repo already up to date for v${VER}"
    else
        git commit -m "Update lerp-bin to ${VER}-1"
        git push origin master
        echo "==> Published lerp-bin ${VER}-1 to AUR"
    fi
fi
