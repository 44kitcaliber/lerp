#!/bin/sh
# Offline tests for the interactive setup.sh installer.
set -eu

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
SETUP="$REPO/setup.sh"

pass=0
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
ok() {
    pass=$((pass + 1))
}

[ -x "$SETUP" ] || fail "setup.sh is not executable"
bash -n "$SETUP" || fail "setup.sh syntax check failed"
ok

# --help exits 0 and mentions key flags
out=$(bash "$SETUP" --help)
case "$out" in
    *"--workspace"*"--hyprlerp"*"--stock"*"--dry-run"*) ok ;;
    *) fail "--help output missing expected flags: $out" ;;
esac

# unknown flag exits 2
rc=0
bash "$SETUP" --not-a-real-flag >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "unknown flag exited $rc, expected 2"
ok

# --dry-run --yes with hyprlerp default prints clone/build/install/service plan without mutating disk
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

out=$(NO_COLOR=1 LERP_SETUP_FORCE_NON_ARCH=1 bash "$SETUP" --dry-run --yes --workspace "$tmp/ws")
case "$out" in
    *"compositor"*"hyprlerp"*) ok ;;
    *) fail "dry-run did not default to hyprlerp: $out" ;;
esac
case "$out" in
    *"git clone https://github.com/thelerp/core.git"*) ok ;;
    *) fail "dry-run missing core clone: $out" ;;
esac
case "$out" in
    *"git clone https://github.com/thelerp/mac.git"*) ok ;;
    *) fail "dry-run missing mac clone: $out" ;;
esac
case "$out" in
    *"git clone https://github.com/thelerp/hyprdecor.git"*) ok ;;
    *) fail "dry-run missing hyprdecor clone: $out" ;;
esac
case "$out" in
    *"git clone https://github.com/thelerp/hyprlerp.git"*) ok ;;
    *) fail "dry-run missing hyprlerp clone: $out" ;;
esac
case "$out" in
    *"compositor/build.sh"*"install.sh"*) ok ;;
    *) fail "dry-run missing hyprlerp build or install.sh step: $out" ;;
esac
[ ! -e "$tmp/ws" ] || fail "dry-run created workspace directory"
ok

# --stock skips hyprlerp clone and build
out=$(NO_COLOR=1 LERP_SETUP_FORCE_NON_ARCH=1 bash "$SETUP" --dry-run --yes --stock --no-services --workspace "$tmp/ws")
case "$out" in
    *"compositor"*"stock"*) ok ;;
    *) fail "--stock did not select stock compositor: $out" ;;
esac
case "$out" in
    *"hyprlerp.git"*) fail "--stock should not clone hyprlerp: $out" ;;
    *) ok ;;
esac
case "$out" in
    *"compositor/build.sh"*) fail "--stock should not build hyprlerp: $out" ;;
    *) ok ;;
esac

printf 'setup: ok (%d checks)\n' "$pass"
