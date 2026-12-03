#!/usr/bin/env bash
# Shared helpers for Lerp release builder scripts.

PKG_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
LERP_REPO="${LERP_REPO_DIR:-$(dirname -- "$PKG_DIR")}"
ROOT="${ROOT:-$(dirname -- "$LERP_REPO")}"
OUT_DIR="${OUT_DIR:-$LERP_REPO/out}"

step() {
    printf '\n=== [%s] %s ===\n' "$(date +%H:%M:%S)" "$*"
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

# Pack directory $1 into zstd tarball $2 and emit a .sha256 sidecar alongside it.
pack_tar_zst() {
    local stage_dir=$1
    local out_file=$2
    local out_parent out_name
    out_parent="$(dirname -- "$out_file")"
    out_name="$(basename -- "$out_file")"

    mkdir -p "$out_parent"
    tar -C "$stage_dir" -cf - . | zstd -T0 -12 -f -o "$out_file"
    (cd "$out_parent" && sha256sum "$out_name" > "${out_name}.sha256")
    ls -lh "$out_file" "${out_file}.sha256"
}
