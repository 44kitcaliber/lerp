#!/bin/sh
# lerp-release: build a local source tarball and optionally tag it.
#
# This script has no upload step and no release server. It verifies the tree,
# writes dist/lerp-<version>.tar.gz from git archive, writes
# dist/SHA256SUMS, and creates an annotated tag when --tag is passed. A tag is
# GPG-signed when `git tag -s` works, otherwise it falls back to an annotated
# tag and says so.
#
#   scripts/release.sh --dry-run
#   scripts/release.sh --tag v1.0.0
#   scripts/release.sh --checksums
#
# See docs/release.md and SECURITY.md.
set -eu

PROG=lerp-release

DRY_RUN=0
TAG=""
CHECKSUMS_ONLY=0

usage() {
    cat <<'EOF'
Usage: scripts/release.sh [options]

Build a source tarball from HEAD with git archive, write dist/SHA256SUMS, and
optionally create an annotated tag. Nothing is uploaded and the network is not
used.

Options:
  --dry-run        Print the plan; change nothing.
  --tag VERSION    Create tag VERSION (annotated; GPG-signed when available)
                   and archive that tag. Fails if the tag already exists.
  --checksums      Only rewrite dist/SHA256SUMS for existing dist tarballs.
  -h, --help       This help.

The tarball is dist/lerp-<version>.tar.gz. Without --tag the version
comes from manifest.toml [rice]. version. The working tree must be clean for a
build or tag; a dirty tree is reported and rejected.

There is no package, signing key or release channel in this repository. Verify
tags with git tag -v; unsigned annotated tags are possible by design. See
SECURITY.md.
EOF
}

say() { printf '%s\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}
have() { command -v "$1" >/dev/null 2>&1; }

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --tag)
            if [ "$#" -lt 2 ] || [ -z "$2" ]; then
                die "--tag needs a value"
            fi
            TAG=$2
            shift
            ;;
        --checksums) CHECKSUMS_ONLY=1 ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            printf '%s: unknown option: %s\n\n' "$PROG" "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

[ -z "$TAG" ] || [ "$CHECKSUMS_ONLY" = 0 ] ||
    die "--tag and --checksums are mutually exclusive"

SELF=$0
case "$SELF" in
    */*) ;;
    *) SELF=$(command -v "$SELF" 2>/dev/null || printf '%s' "$0") ;;
esac
SELF_DIR=$(CDPATH='' cd -- "$(dirname -- "$SELF")" && pwd)
ROOT=${LERP_RICE_ROOT:-$(CDPATH='' cd -- "$SELF_DIR/.." && pwd)}

command -v git >/dev/null 2>&1 || die "git is required"
git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 || die "not a git checkout: $ROOT"
[ -f "$ROOT/manifest.toml" ] || die "manifest.toml not found in $ROOT"

gitc() { git -C "$ROOT" "$@"; }

manifest_version() {
    sed -n 's/^version *= *"\([^"]*\)".*/\1/p' "$ROOT/manifest.toml" 2>/dev/null | head -n 1
}

write_checksums() {
    if [ ! -d "$ROOT/dist" ]; then
        die "no dist/ directory; build a tarball first"
    fi
    found=0
    for candidate in "$ROOT"/dist/*.tar.gz; do
        [ -f "$candidate" ] && found=1
    done
    if [ "$found" = 0 ]; then
        die "no dist/*.tar.gz to checksum; run without --checksums first"
    fi
    if ! have sha256sum && ! have shasum; then
        die "sha256sum or shasum is required"
    fi
    if [ "$DRY_RUN" = 1 ]; then
        say "would write $ROOT/dist/SHA256SUMS for dist/*.tar.gz"
        return 0
    fi
    if ! (
        cd "$ROOT/dist" || exit 1
        : > SHA256SUMS
        for f in *.tar.gz; do
            [ -f "$f" ] || continue
            if have sha256sum; then
                sha256sum "$f" >> SHA256SUMS || exit 1
            else
                shasum -a 256 "$f" >> SHA256SUMS || exit 1
            fi
        done
    ); then
        die "could not write dist/SHA256SUMS"
    fi
    info "wrote $ROOT/dist/SHA256SUMS"
}

if [ "$CHECKSUMS_ONLY" = 1 ]; then
    say "Lerp checksums"
    say "  repo: $ROOT"
    write_checksums
    if [ "$DRY_RUN" = 0 ]; then
        say ""
        say "Checksums are local. There is no upload step."
    fi
    exit 0
fi

# verify the tree

if [ -n "$(gitc status --porcelain 2>/dev/null || true)" ]; then
    warn "working tree is dirty:"
    gitc status --short >&2 || true
    die "commit or stash before a release build"
fi

if [ -n "$TAG" ]; then
    case "$TAG" in
        */*|*..*|*[[:space:]]*|.) die "invalid tag: $TAG" ;;
    esac
    printf '%s\n' "$TAG" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._+-]*$' ||
        die "invalid tag: $TAG (use letters, digits, dot, underscore, plus or dash)"
    gitc check-ref-format "refs/tags/$TAG" >/dev/null 2>&1 ||
        die "git rejects the tag name: $TAG"
    if gitc rev-parse --verify --quiet "refs/tags/$TAG" >/dev/null 2>&1; then
        die "tag already exists: $TAG"
    fi
    version=$TAG
else
    version=$(manifest_version)
    [ -n "$version" ] || die "cannot read [rice].version from manifest.toml; pass --tag"
fi
file_version=${version#v}

tarball_name="lerp-$file_version.tar.gz"
tarball="$ROOT/dist/$tarball_name"
head_short=$(gitc rev-parse --short HEAD)

say "Lerp release"
say "  repo:    $ROOT"
say "  HEAD:    $head_short"
say "  version: $version"
say "  tarball: dist/$tarball_name"
if [ -n "$TAG" ]; then
    say "  tag:     $TAG (annotated; signed when the GPG key works)"
else
    say "  tag:     none (pass --tag to create one)"
fi
say ""

if [ "$DRY_RUN" = 1 ]; then
    say "Release plan"
    say "would run: git -C $ROOT archive --format=tar.gz --prefix=lerp-$file_version/ -o dist/$tarball_name HEAD"
    if [ -n "$TAG" ]; then
        say "would run: git -C $ROOT tag -s $TAG -m 'Lerp $TAG' (annotated fallback)"
    fi
    say "would write: dist/SHA256SUMS"
    say ""
    say "Dry run complete; no tag, tarball or checksum was written."
    exit 0
fi

mkdir -p "$ROOT/dist" || die "cannot create $ROOT/dist"
say "Archiving HEAD"
gitc archive --format=tar.gz --prefix="lerp-$version/" -o "$tarball" HEAD ||
    die "git archive failed"

if [ -n "$TAG" ]; then
    say "Tagging $TAG"
    if gitc tag -s "$TAG" -m "Lerp $TAG" 2>/dev/null; then
        info "signed tag created: $TAG"
    elif gitc tag -a "$TAG" -m "Lerp $TAG" 2>/dev/null; then
        warn "GPG signing unavailable; created an annotated but unsigned tag"
        info "verify it with: git -C $ROOT tag -v $TAG"
    else
        die "could not create tag $TAG"
    fi
fi

write_checksums

say ""
say "Release artifacts"
say "  $tarball"
say "  $ROOT/dist/SHA256SUMS"
say ""
say "No upload was attempted. To publish, attach the tarball and SHA256SUMS to"
say "your own hosting page and verify with: sha256sum -c SHA256SUMS"
[ -z "$TAG" ] || say "Verify the tag with: git -C $ROOT tag -v $TAG"
