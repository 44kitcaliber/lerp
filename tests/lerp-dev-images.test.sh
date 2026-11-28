#!/bin/sh
# Offline tests for lerp-dev image-compare/image-crop, the native replacement
# for the Pillow paths in tools/gallery.sh.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
DEV="${LERP_DEV:-$ROOT/build/tools/lerp-dev}"
if [ ! -x "$DEV" ]; then
    sh "$ROOT/tools/build-dev.sh" >/dev/null
fi
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-images.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
fail() { printf 'images: %s\n' "$1" >&2; exit 1; }

pixels() { printf '\377\000\000\377\000\000\377\000\000\377\000\000\377\000\000\377\000\000\377\000\000\377\000\000'; }
{ printf 'P6\n4 2\n255\n'; pixels; } >"$tmp/a.ppm"
cp "$tmp/a.ppm" "$tmp/b.ppm"
{ printf 'P6\n4 2\n255\n'; printf '\377\000\000\000\377\000\377\000\000\377\000\000\377\000\000\377\000\000\377\000\000\377\000\000'; } >"$tmp/c.ppm"

"$DEV" image-compare --golden "$tmp/a.ppm" --shot "$tmp/b.ppm" --label images >"$tmp/same.out" \
    || fail "identical images failed: $(cat "$tmp/same.out")"
grep -q '0/8 pixels differ' "$tmp/same.out" || fail "identical comparison count changed"

if "$DEV" image-compare --golden "$tmp/a.ppm" --shot "$tmp/c.ppm" --label images >"$tmp/diff.out" 2>&1; then
    fail "a differing image passed"
fi
grep -q '1/8 pixels differ' "$tmp/diff.out" || fail "differing comparison count changed"

printf 'P6\n2 1\n255\n\377\000\000\377\000\000' >"$tmp/small.ppm"
if "$DEV" image-compare --golden "$tmp/a.ppm" --shot "$tmp/small.ppm" --label images >"$tmp/size.out" 2>&1; then
    fail "a size mismatch passed"
fi
grep -q 'FAIL size mismatch' "$tmp/size.out" || fail "size mismatch message changed"

{ printf 'P6\n10 10\n255\n'; dd if=/dev/zero bs=300 count=1 2>/dev/null; } >"$tmp/crop.ppm"
"$DEV" image-crop --shot "$tmp/crop.ppm" --x 2 --y 2 --width 6 --height 6 \
    --monitor-x 0 --monitor-y 0 --scale 1 --inset 1 || fail "crop failed"
set -- $(od -An -tu1 -j16 -N8 "$tmp/crop.ppm")
[ "$1" -eq 0 ] && [ "$2" -eq 0 ] && [ "$3" -eq 0 ] && [ "$4" -eq 4 ] \
    && [ "$5" -eq 0 ] && [ "$6" -eq 0 ] && [ "$7" -eq 0 ] && [ "$8" -eq 4 ] \
    || fail "cropped image is not 4x4"

echo "images: ok"
