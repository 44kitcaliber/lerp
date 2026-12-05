#!/bin/sh
# Lerp universal bootstrap installer (POSIX sh).
# Downloads the static x86_64-musl `lerp-up` binary, verifies its SHA-256, and hands off.
#
# Usage:
#   curl -fsSL https://github.com/thelerp/lerp/releases/latest/download/install.sh | sh
#   sh install.sh --local-dir /path/to/local/release/dir -- --skip-packages --yes
set -eu

REPO="${LERP_REPO:-thelerp/lerp}"
if [ -n "${LERP_RELEASE_BASE:-}" ]; then
    RELEASE_BASE="$LERP_RELEASE_BASE"
elif [ -n "${LERP_TAG:-}" ]; then
    RELEASE_BASE="https://github.com/${REPO}/releases/download/${LERP_TAG}"
else
    RELEASE_BASE="https://github.com/${REPO}/releases/latest/download"
fi
LOCAL_DIR=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --local-dir)
            LOCAL_DIR="${2:?--local-dir requires a path}"
            shift 2
            ;;
        --)
            shift
            break
            ;;
        -h|--help)
            cat <<'EOF'
Usage: install.sh [--local-dir <dir>] [-- <lerp-up install args...>]

Downloads and verifies the static `lerp-up` binary for this architecture,
then runs `lerp-up install` (forwarding any extra arguments).
EOF
            exit 0
            ;;
        *)
            break
            ;;
    esac
done

arch="$(uname -m)"
case "$arch" in
    x86_64|amd64) bin_name="lerp-up-x86_64-linux-musl" ;;
    *)
        printf 'error: unsupported architecture %s (currently x86_64 only)\n' "$arch" >&2
        exit 1
        ;;
esac

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/lerp-bootstrap.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

fetch() {
    url="$1"
    out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$url" -o "$out"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "$out" "$url"
    else
        printf 'error: neither curl nor wget is installed\n' >&2
        exit 1
    fi
}

verify_sha256() {
    file="$1"
    sha_file="$2"
    read -r expected _ < "$sha_file" || expected=""
    [ -n "$expected" ] || { printf 'error: empty sha256 file %s\n' "$sha_file" >&2; exit 1; }
    if command -v sha256sum >/dev/null 2>&1; then
        actual="$(sha256sum "$file" | { read -r h _; printf '%s' "$h"; })"
    elif command -v shasum >/dev/null 2>&1; then
        actual="$(shasum -a 256 "$file" | { read -r h _; printf '%s' "$h"; })"
    else
        printf 'error: neither sha256sum nor shasum found to verify download\n' >&2
        exit 1
    fi
    if [ "$actual" != "$expected" ]; then
        printf 'error: sha256 mismatch for %s\n  expected: %s\n  actual:   %s\n' "$file" "$expected" "$actual" >&2
        exit 1
    fi
}

bin_path="$tmp_dir/lerp-up"
sha_path="$tmp_dir/lerp-up.sha256"

if [ -n "$LOCAL_DIR" ]; then
    src_bin="$LOCAL_DIR/$bin_name"
    [ -f "$src_bin" ] || src_bin="$LOCAL_DIR/lerp-up"
    [ -f "$src_bin" ] || { printf 'error: lerp-up binary not found in %s\n' "$LOCAL_DIR" >&2; exit 1; }
    cp "$src_bin" "$bin_path"
    if [ -f "${src_bin}.sha256" ]; then
        cp "${src_bin}.sha256" "$sha_path"
        verify_sha256 "$bin_path" "$sha_path"
    fi
else
    printf 'Fetching %s from %s...\n' "$bin_name" "$RELEASE_BASE"
    fetch "$RELEASE_BASE/$bin_name" "$bin_path"
    fetch "$RELEASE_BASE/${bin_name}.sha256" "$sha_path"
    verify_sha256 "$bin_path" "$sha_path"
fi

chmod 755 "$bin_path"

# Default to the remote release manifest when invoked as a bare one-liner.
has_source=0
for arg in "$@"; do
    case "$arg" in
        --manifest|--manifest=*|--local-runtime|--local-runtime=*|--local-desktop|--local-desktop=*)
            has_source=1
            break
            ;;
    esac
done

run_installer() {
    if [ ! -t 0 ] && ( : < /dev/tty ) 2>/dev/null; then
        "$bin_path" install "$@" < /dev/tty
    else
        "$bin_path" install "$@"
    fi
}

if [ "$has_source" -eq 0 ]; then
    if [ -z "$LOCAL_DIR" ]; then
        run_installer --manifest "$RELEASE_BASE/release-manifest.json" "$@"
    elif [ -f "$LOCAL_DIR/release-manifest.json" ]; then
        run_installer --manifest "$LOCAL_DIR/release-manifest.json" "$@"
    else
        run_installer "$@"
    fi
else
    run_installer "$@"
fi
